import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/shared_hidden.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:logging/logging.dart';
import 'package:url_launcher/url_launcher.dart';

/// Where the albums are kept: whoever is there can also take something down.
const drimeContact = 'https://drime.cloud/contact-us';

/// Mail to the developer of Fotos
const fotosMail = 'hello@saurabhbansal.dev';

final _log = Logger('SharedReport');

/// Something of other people in a shared album that somebody reports, and whose it is (`AlbumReport.swift`). Without a
/// photo it is about the person.
typedef ReportSubject = ({int folder, String album, int? photo, SharedWho? person});

/// A comment somebody reports
typedef ReportedComment = ({int id, String text});

extension ReportText on ReportSubject {
  /// What the developer has to know. The person sees it before they send it.
  String mail(String reason, {ReportedComment? comment}) => [
    'Reason: $reason',
    'Album: $album ($folder)',
    if (photo != null) 'Photo: $photo',
    if (comment != null) 'Comment ${comment.id}: ${comment.text.characters.take(500)}',
    if (person case final person?)
      'Person: ${person.name ?? person.email}${person.id == null ? '' : ' (${person.id})'}',
    '',
    'What happened:',
    '',
  ].join('\n');

  /// Somebody Drime did not name can't be blocked: then the album goes.
  List<HiddenThing> hides({required bool isBlocked, ReportedComment? comment}) => [
    if (comment != null)
      (kind: HiddenKind.comment, id: comment.id, name: '${comment.text.characters.take(80)}')
    else if (photo case final photo?)
      (kind: HiddenKind.photo, id: photo, name: album),
    if (person?.id case final id?)
      if (isBlocked) (kind: HiddenKind.person, id: id, name: person?.name ?? person?.email),
    if (photo == null && person?.id == null) (kind: HiddenKind.album, id: folder, name: album),
  ];
}

void _tell(BuildContext context, Object error, StackTrace stack) {
  _log.warning('Hiding in shared albums did not work', error, stack);
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(error is DrimeException ? error.message : context.t.scaffold_body_error_occurred)),
    );
  }
}

/// Hides them or shows them again. false: it did not work, and that was said
Future<bool> hideShared(BuildContext context, List<HiddenThing> things, {required bool isHidden}) async {
  try {
    await DrimeService.instance.hideShared(things, isHidden: isHidden);
    return true;
  } on Exception catch (error, stack) {
    if (context.mounted) {
      _tell(context, error, stack);
    }
    return false;
  }
}

/// Asks first. true: the person is blocked now
Future<bool> blockPerson(BuildContext context, int id, String name) async {
  final isSure = await showDialog<bool>(
    context: context,
    builder: (context) => ConfirmDialog(
      title: context.t.shared_block_title(name: name),
      content: context.t.shared_block_about,
      ok: context.t.shared_block,
    ),
  );
  return isSure == true &&
      context.mounted &&
      await hideShared(context, [(kind: HiddenKind.person, id: id, name: name)], isHidden: true);
}

/// Why, and whether the person is blocked as well. It is hidden at once; then a mail opens that the person sends
/// themselves. Gives back true once it was reported.
class SharedReportPage extends StatefulWidget {
  final ReportSubject subject;
  final ReportedComment? comment;

  const SharedReportPage({super.key, required this.subject, this.comment});

  /// About a photo that is open, or a comment on it; says so if it is the person's own
  static Future<bool> ofPhoto(BuildContext context, String album, String asset, {ReportedComment? comment}) async {
    try {
      final about = await DrimeService.instance.aboutShared(album, asset, comment?.id);
      if (!context.mounted) {
        return false;
      }
      if (about.isOwn) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.t.shared_report_own)));
        return false;
      }
      return await open(context, (
        folder: about.folder,
        album: about.album,
        photo: about.photo,
        person: about.person,
      ), comment: comment);
    } on Exception catch (error, stack) {
      if (context.mounted) {
        _tell(context, error, stack);
      }
      return false;
    }
  }

  static Future<bool> open(BuildContext context, ReportSubject subject, {ReportedComment? comment}) async =>
      await Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<bool>(
          fullscreenDialog: true,
          builder: (_) => SharedReportPage(subject: subject, comment: comment),
        ),
      ) ??
      false;

  @override
  State<SharedReportPage> createState() => _SharedReportPageState();
}

class _SharedReportPageState extends State<SharedReportPage> {
  String? _reason;
  late bool _isBlocked = widget.subject.photo == null;
  bool _isBusy = false;

  Future<void> _send(String reason) async {
    setState(() => _isBusy = true);
    final isDone = await hideShared(
      context,
      widget.subject.hides(isBlocked: _isBlocked, comment: widget.comment),
      isHidden: true,
    );
    if (!mounted) {
      return;
    }
    if (!isDone) {
      setState(() => _isBusy = false);
      return;
    }
    // (the mail is in English, for the developer)
    final text = widget.subject.mail(reason, comment: widget.comment);
    final mail = Uri(
      scheme: 'mailto',
      path: fotosMail,
      query: 'subject=${Uri.encodeComponent('Report: $reason')}&body=${Uri.encodeComponent(text)}',
    );
    var isOpen = false;
    try {
      isOpen = await launchUrl(mail, mode: LaunchMode.externalApplication);
    } on PlatformException catch (error, stack) {
      _log.info('There is no app for mail', error, stack);
    }
    if (!isOpen) {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(context.t.shared_report_no_mail(mail: fotosMail)),
            content: Text(context.t.shared_report_no_mail_about),
            actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.t.ok))],
          ),
        );
      }
    }
    if (mounted) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final reasons = {
      'Nudity or sexual content': t.shared_report_nudity,
      'Child endangerment': t.shared_report_children,
      'Violence or threats': t.shared_report_violence,
      'Harassment or hate': t.shared_report_hate,
      'Spam or fraud': t.shared_report_spam,
      'Something else': t.shared_report_other,
    };
    final person = widget.subject.person;
    final reason = _reason;
    final quiet = context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.comment != null
              ? t.shared_report_comment
              : widget.subject.photo == null
              ? t.shared_report_person
              : t.shared_report_photo,
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RadioGroup<String>(
                groupValue: reason,
                onChanged: (reason) => setState(() => _reason = reason),
                child: Column(
                  children: [
                    for (final MapEntry(:key, :value) in reasons.entries)
                      RadioListTile(value: key, enabled: !_isBusy, title: Text(value)),
                  ],
                ),
              ),
              if (person?.id != null) ...[
                const Divider(),
                SwitchListTile(
                  value: _isBlocked,
                  onChanged: _isBusy ? null : (isOn) => setState(() => _isBlocked = isOn),
                  title: Text(t.shared_block_person(name: person?.name ?? person?.email ?? '')),
                  subtitle: Text(t.shared_block_hides),
                ),
              ],
              const Divider(),
              ListTile(
                leading: const Icon(Icons.open_in_new_rounded),
                title: Text(t.shared_report_drime),
                onTap: () => unawaited(launchUrl(Uri.parse(drimeContact), mode: LaunchMode.externalApplication)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                child: Text(t.shared_report_about, style: quiet),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: FilledButton(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                  onPressed: _isBusy || reason == null ? null : () => unawaited(_send(reason)),
                  child: Text(t.shared_report_send),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
