import 'dart:async';

import 'package:flutter/material.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/services/crash_ask.service.dart';
import 'package:immich_mobile/services/immich_logger.service.dart';
import 'package:immich_mobile/services/report_sender.dart';
import 'package:immich_mobile/utils/log_text.dart';
import 'package:immich_mobile/utils/report_rules.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens the problem report over any page, also over the start-up error page. With [crash] it asks about that crash.
Future<void> showReportPage(BuildContext context, {String? crash, String? startupError}) =>
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => ReportProblemPage(crash: crash, startupError: startupError),
      ),
    );

/// A problem report to the developer: a few words if somebody likes, what else goes along, and Send. Nothing leaves
/// before that. Opened from About and from the log, and offered after a crash ([CrashAsk]).
class ReportProblemPage extends StatefulWidget {
  const ReportProblemPage({super.key, this.crash, this.startupError, this.send = sendReport, this.write});

  /// How the run that crashed ended; null for a problem somebody reports on their own
  final String? crash;

  /// What kept the app from starting, if it did
  final String? startupError;

  /// Delivers the report
  final Future<void> Function(ReportRequest report) send;

  /// What goes along with the words, instead of [ImmichLogger.report]
  final Future<String> Function()? write;

  @override
  State<ReportProblemPage> createState() => _ReportProblemPageState();
}

class _ReportProblemPageState extends State<ReportProblemPage> {
  final _note = TextEditingController();
  final _reply = TextEditingController();

  String? _report;
  bool _sending = false;
  bool _sent = false;
  ReportFailure? _failure;

  bool get _isCrash => widget.crash != null;

  /// A report of a crash or of a failed start says enough without words
  bool get _ready =>
      _report != null && (_isCrash || widget.startupError != null || _note.text.trim().isNotEmpty) && !_sending;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_writeReport()));
  }

  Future<void> _writeReport() async {
    if (!mounted) {
      return;
    }
    final write =
        widget.write ??
        () => ImmichLogger.report(
          ImmichLogger.appOf(context),
          startupError: widget.startupError,
          maxLength: ReportRules.longestReport,
        );
    String report;
    try {
      report = await write();
    } catch (error, stack) {
      // what is broken can be the very thing to report: the person's words still get through
      Logger('Report').warning('the report could not be written', error, stack);
      report = [
        'The log could not be read (${error.runtimeType}).',
        if (widget.startupError case final failed?) LogText.message(failed),
      ].join('\n');
    }
    if (mounted) {
      setState(() => _report = report);
    }
  }

  @override
  void dispose() {
    _note.dispose();
    _reply.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final report = _report;
    if (report == null) {
      return;
    }
    setState(() {
      _sending = true;
      _failure = null;
    });
    ReportFailure? failure;
    try {
      final app = await PackageInfo.fromPlatform();
      await widget.send(
        ReportRequest(
          kind: _isCrash ? ReportKind.crash : ReportKind.problem,
          app: '${app.version} (${app.buildNumber})',
          title: widget.crash ?? ReportRules.titleOf(_note.text),
          note: _note.text,
          reply: _reply.text,
          report: report,
        ),
      );
      Logger('Report').info('sent');
    } on ReportFailure catch (error) {
      failure = error;
      Logger('Report').warning('not sent: ${error.name}');
    } catch (error, stack) {
      failure = ReportFailure.unavailable;
      Logger('Report').warning('not sent', error, stack);
    }
    if (mounted) {
      setState(() {
        _sending = false;
        _failure = failure;
        _sent = failure == null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // not while it is on its way
      canPop: !_sending,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_isCrash ? context.t.report_crash_title : context.t.about_report),
          leading: CloseButton(onPressed: _sending ? () {} : null),
          actions: [
            if (_sending)
              const Padding(
                padding: EdgeInsets.only(right: 20),
                child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else if (!_sent)
              TextButton(onPressed: _ready ? () => unawaited(_send()) : null, child: Text(context.t.report_send)),
          ],
        ),
        body: SafeArea(child: _sent ? _thanks(context) : _form(context)),
      ),
    );
  }

  Widget _thanks(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          Icon(Icons.check_circle_outline, size: 56, color: context.primaryColor),
          Text(context.t.report_sent, style: context.textTheme.titleLarge),
          Text(context.t.report_thanks, textAlign: TextAlign.center),
          FilledButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.t.done)),
        ],
      ),
    ),
  );

  Widget _form(BuildContext context) {
    final muted = context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant);
    final report = _report;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_failure case final failure?) _failed(context, failure),
        if (_isCrash) Padding(padding: const EdgeInsets.only(bottom: 16), child: Text(context.t.report_crash_explain)),
        TextField(
          controller: _note,
          enabled: !_sending,
          minLines: 4,
          maxLines: 10,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            alignLabelWithHint: true,
            labelText: _isCrash ? context.t.report_crash_hint : context.t.report_problem_hint,
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _reply,
          enabled: !_sending,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          autofillHints: const [AutofillHints.email],
          decoration: InputDecoration(border: const OutlineInputBorder(), labelText: context.t.report_email_hint),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.description_outlined),
          title: Text(context.t.report_see_sent),
          enabled: report != null,
          trailing: report == null
              ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.chevron_right),
          onTap: report == null
              ? null
              : () => unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _SentText(report)))),
        ),
        Text(context.t.report_explain, style: muted),
        const SizedBox(height: 16),
        ..._others(context),
      ],
    );
  }

  Widget _failed(BuildContext context, ReportFailure failure) => Card(
    color: context.colorScheme.errorContainer,
    margin: const EdgeInsets.only(bottom: 16),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(switch (failure) {
            ReportFailure.offline => context.t.report_offline,
            ReportFailure.busy => context.t.report_busy,
            ReportFailure.unavailable => context.t.report_unavailable,
          }, style: TextStyle(color: context.colorScheme.onErrorContainer)),
          Builder(
            builder: (button) => TextButton(
              onPressed: () => unawaited(ImmichLogger.share(button, _report!)),
              child: Text(context.t.report_share_instead),
            ),
          ),
        ],
      ),
    ),
  );

  /// Below the report: whether to be asked after a crash, and the other way to get help
  List<Widget> _others(BuildContext context) {
    // the start-up error page has no settings to keep
    if (widget.startupError != null) {
      return const [];
    }
    return [
      if (_isCrash)
        TextButton(
          onPressed: () {
            unawaited(Store.put(StoreKey.reportAfterCrash, false));
            Navigator.of(context).pop();
          },
          child: Text(context.t.report_dont_ask),
        )
      else ...[
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(context.t.report_ask_after_crash),
          value: CrashAsk.enabled,
          onChanged: (ask) async {
            await Store.put(StoreKey.reportAfterCrash, ask);
            if (mounted) {
              setState(() {});
            }
          },
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.open_in_new),
          title: Text(isFromPlay ? context.t.about_support : context.t.report_known_problems),
          onTap: () => unawaited(launchUrl(Uri.parse(fotosReportPage), mode: LaunchMode.externalApplication)),
        ),
      ],
    ];
  }
}

/// The text that goes along, line by line: as one text a long log takes seconds to lay out
class _SentText extends StatelessWidget {
  const _SentText(this.report);

  final String report;

  @override
  Widget build(BuildContext context) {
    final lines = report.split('\n');
    return Scaffold(
      appBar: AppBar(title: Text(context.t.report_whats_sent)),
      body: SafeArea(
        child: SelectionArea(
          child: ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: lines.length,
            itemBuilder: (_, index) =>
                Text(lines[index], style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
          ),
        ),
      ),
    );
  }
}
