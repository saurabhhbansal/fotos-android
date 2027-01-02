import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/agents/agent_phones.dart';
import 'package:immich_mobile/drime/agents/cloudflare.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/agents/agent_blocks.dart';
import 'package:immich_mobile/presentation/widgets/agents/agent_phones.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:immich_mobile/widgets/settings/agent_activity.dart';
import 'package:immich_mobile/widgets/settings/agent_request.page.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

/// "AI assistants": the server in the person's own Cloudflare account, what assistants may do, and what waits for the person
class AgentSettings extends ConsumerStatefulWidget {
  const AgentSettings({super.key});

  @override
  ConsumerState<AgentSettings> createState() => _AgentSettingsState();
}

class _AgentSettingsState extends ConsumerState<AgentSettings> {
  Map<String, dynamic>? _state;

  /// What the server says about itself
  Map<String, dynamic> _server = const {};
  String? _lookedAt;
  String? _problem;

  /// [_problem] is that the last look failed: it goes when one works again
  bool _isUnread = false;
  bool _isBusy = false;
  Timer? _again;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh(resumes: true));
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  /// Often while something is being done, else now and then
  void _later() {
    _again?.cancel();
    if (mounted) {
      _again = Timer(Duration(milliseconds: _state?['doing'] == null ? 5000 : 800), () => unawaited(_refresh()));
    }
  }

  Future<void> _refresh({bool resumes = false}) async {
    try {
      final state = await DrimeService.instance.agents();
      if (!mounted) {
        return;
      }
      setState(() {
        _state = state;
        if (_isUnread) {
          _isUnread = false;
          _problem = null;
        }
      });
      final setup = state['setup'] as Map?;
      if (resumes && setup?['step'] == 'address') {
        await DrimeService.instance.agents('resume');
      }
      final host = '${(state['link'] as Map?)?['host'] ?? (setup?['step'] == 'drime' ? setup!['host'] : '')}';
      if (host.isNotEmpty && host != _lookedAt && state['doing'] == null) {
        _lookedAt = host;
        final server = await DrimeService.instance.agents('look');
        if (mounted) {
          setState(() => _server = server);
        }
      }
    } on Exception catch (error) {
      if (mounted) {
        setState(() {
          _isUnread = true;
          _problem = _explain(error);
        });
      }
    } finally {
      _later();
    }
  }

  String _explain(Exception error) => error is DrimeException ? error.message : context.t.scaffold_body_error_occurred;

  Future<Map<String, dynamic>?> _do(String action, [Map<String, Object?> how = const {}]) async {
    if (_isBusy) {
      return null;
    }
    setState(() {
      _isBusy = true;
      _isUnread = false;
      _problem = null;
    });
    Map<String, dynamic>? state;
    String? problem;
    try {
      state = await DrimeService.instance.agents(action, how);
    } on Exception catch (error) {
      problem = mounted ? _explain(error) : null;
    }
    if (mounted) {
      setState(() {
        _isBusy = false;
        _problem = problem;
        _state = state ?? _state;
      });
      _later();
    }
    return state;
  }

  /// Opens the page of Cloudflare or Drime; its answer goes straight to the server of the app.
  Future<void> _browser(String action, [Map<String, Object?> how = const {}]) async {
    _lookedAt = null;
    final url = (await _do(action, how))?['url'] as String?;
    if (url == null) {
      return;
    }
    try {
      await FlutterWebAuth2.authenticate(url: url, callbackUrlScheme: DrimeOAuth.doneScheme);
    } on PlatformException {
      // the page was closed
      await _do('cancel');
    }
  }

  Future<bool> _asks(String title, String text, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (_) => ConfirmDialog(title: title, content: text, ok: yes),
      ) ??
      false;

  /// Texts the person enters; null: cancelled
  Future<List<String>?> _enter(String title, String about, List<String> labels, {Uri? page}) => showDialog(
    context: context,
    builder: (_) => _EnterDialog(title: title, about: about, labels: labels, page: page),
  );

  Future<void> _paste(String purpose) async {
    final t = context.t;
    final said = await _enter(t.agents_cloudflare_token, t.agents_cloudflare_token_about, [
      t.agents_token,
    ], page: Cloudflare.tokenPage);
    if (said != null) {
      await _do('paste', {'token': said.single, 'purpose': purpose});
    }
  }

  Future<void> _byHand() async {
    final t = context.t;
    final said = await _enter(t.agents_by_hand, '', [t.agents_address, t.agents_secret]);
    if (said != null) {
      await _do('byHand', {'address': said.first, 'secret': said.last});
    }
  }

  Future<void> _drimeToken() async {
    final t = context.t;
    final said = await _enter(t.agents_drime_token, t.agents_drime_token_about, [
      t.agents_token,
    ], page: Uri.parse('https://app.drime.cloud/account-settings'));
    if (said != null) {
      await _do('token', {'token': said.single});
    }
  }

  /// Takes the server of another phone. Nothing is sent before the person has seen its name.
  Future<void> _join() async {
    final t = context.t;
    final said = await _enter(t.agents_enter_code, t.agents_join_about, [t.agents_code]);
    if (said == null || !mounted) {
      return;
    }
    final code = AgentJoinCode.read(said.single);
    if (code == null) {
      setState(() {
        _problem = t.agents_not_a_code;
        _isUnread = false;
      });
    } else if (await _asks(
      t.agents_connect_host(host: code.base.host),
      t.agents_connect_host_about,
      t.agents_connect,
    )) {
      // what the page knows about a server is about the one before
      _lookedAt = null;
      _server = const {};
      await _do('join', {'code': code.text});
    }
  }

  Future<void> _addPhone() async {
    final code = (await _do('joinCode'))?['code'] as String?;
    if (code != null && mounted) {
      await showDialog<void>(context: context, builder: (_) => AgentCodeDialog(code));
    }
  }

  Future<void> _takeOver() async {
    final t = context.t;
    if (await _asks(t.agents_use_this_library, t.agents_use_this_library_confirm, t.agents_use_this_library)) {
      await _do('takeOver');
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    if (state == null) {
      return Center(child: _problem == null ? const CircularProgressIndicator() : Text(_problem!));
    }
    final t = context.t;
    final requests = (state['requests'] as List).cast<Map<String, dynamic>>();
    final link = state['link'] as Map<String, dynamic>?;
    final said = _problem ?? state['said'] as String?;
    final ask = state['ask'] as Map<String, dynamic>?;
    return ListView(
      padding: const EdgeInsets.only(top: 16, bottom: 48),
      children: [
        if (requests.isNotEmpty) ...[
          AgentTitle(t.agents_waiting_for_you),
          for (final request in requests)
            ListTile(
              leading: Icon(AgentWords.icon('${request['kind']}')),
              title: Text(AgentWords.request(t, request)),
              subtitle: Text(AgentWords.origin(request)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(
                  context,
                ).push(MaterialPageRoute<void>(builder: (_) => AgentRequestPage(request: request)));
                await _refresh();
              },
            ),
          AgentAbout(t.agents_nothing_removed),
          const Divider(height: 32),
        ],
        if (link == null) AgentAbout(t.agents_about),
        if (said != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Text(said, style: context.textTheme.titleSmall),
          ),
        if (state['doing'] case final String doing)
          ListTile(
            leading: const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3)),
            title: Text(doing),
            trailing: TextButton(onPressed: () => _do('cancel'), child: Text(t.cancel)),
          )
        else if (ask != null)
          ..._answers(context, ask)
        else if (link == null)
          ..._setUp(context, (state['setup'] as Map<String, dynamic>?)?['step'] as String?)
        else
          ..._connection(context, state, link),
        const Divider(height: 32),
        ..._rights(context, state['sharing'] as Map<String, dynamic>),
        if (link != null || (state['history'] as List).isNotEmpty) ...[
          const Divider(height: 32),
          ListTile(
            title: Text(t.agents_activity),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const AgentActivityPage())),
          ),
        ],
      ],
    );
  }

  List<Widget> _answers(BuildContext context, Map<String, dynamic> ask) {
    final t = context.t;
    final cancel = TextButton(onPressed: () => _do('cancel'), child: Text(t.cancel));
    if (ask['kind'] == 'account') {
      return [
        AgentAbout(t.agents_account_which),
        for (final account in ask['accounts'] as List)
          ListTile(
            title: Text('${account['name']}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _do('choose', {'account': account['id']}),
          ),
        cancel,
      ];
    }
    final isRemoving = ask['kind'] == 'remove';
    final name = '${ask['name']}';
    final removal = _state?['isShared'] == true
        ? t.agents_remove_confirm_shared(name: name)
        : t.agents_remove_confirm(name: name);
    return [
      AgentAbout(isRemoving ? removal : t.agents_existing(name: name)),
      AgentButton(isRemoving ? t.agents_remove_server : t.agents_existing_use, () => _do('confirm')),
      cancel,
    ];
  }

  List<Widget> _setUp(BuildContext context, String? step) {
    final t = context.t;
    final again = TextButton(onPressed: () => _do('startOver'), child: Text(t.agents_start_over));
    return switch (step) {
      'address' => [AgentAbout(t.agents_waiting_address), AgentButton(t.continue$, () => _do('resume')), again],
      'drime' => [
        AgentTitle(t.agents_one_more_step),
        if (_server['canAllow'] != false) ...[
          AgentAbout(t.agents_allow_drime_about),
          AgentButton(t.agents_allow_drime, () => _browser('allow')),
        ],
        TextButton(onPressed: _drimeToken, child: Text(t.agents_drime_token)),
        again,
      ],
      _ => [
        if (step != null) AgentAbout(t.agents_unfinished),
        AgentAbout(t.agents_cloudflare_about),
        AgentButton(t.agents_cloudflare_set_up, () => _browser('signIn')),
        TextButton(onPressed: () => _paste('setUp'), child: Text(t.agents_cloudflare_token)),
        TextButton(onPressed: _byHand, child: Text(t.agents_by_hand)),
        TextButton(onPressed: _join, child: Text(t.agents_join)),
      ],
    };
  }

  List<Widget> _connection(BuildContext context, Map<String, dynamic> state, Map<String, dynamic> link) {
    final t = context.t;
    String time(Object? text) => switch (DateTime.tryParse('$text')) {
      final time? => DateFormat.yMMMd().add_jm().format(time.toLocal()),
      null => t.agents_updated_never,
    };
    final (url, key) = ('${link['url']}', '${link['key']}');
    final pictures = (state['sharing'] as Map)['pictures'] as int;
    if (state['isTakenOver'] == true) {
      return [
        AgentAbout(t.agents_taken_over),
        ListTile(title: Text(t.agents_server), subtitle: Text('${link['host']}')),
        AgentButton(t.agents_enter_code, _join),
        _leaveTile(context, t.agents_disconnect_confirm_taken),
      ];
    }
    final turn = state['turn'] as String? ?? AgentTurn.claim.name;
    final isWriting = turn == AgentTurn.mine.name || turn == AgentTurn.claim.name;
    final isShared = state['isShared'] == true;
    return [
      if (state['isSignedOut'] == true) ...[
        AgentAbout(t.agents_signed_out),
        if (_server['canAllow'] != false) AgentButton(t.agents_allow_again, () => _browser('allow')),
        TextButton(onPressed: _drimeToken, child: Text(t.agents_drime_token)),
      ] else if (link['hasSignIn'] != true && _server['canAllow'] == true) ...[
        // it was connected with a token, which reaches every file and is only gone once the person deletes it
        AgentAbout(t.agents_allow_drime_about),
        AgentButton(t.agents_allow_instead_of_token, () => _browser('allow')),
      ],
      ListTile(title: Text(t.agents_server), subtitle: Text('${link['host']}')),
      if (isWriting)
        ListTile(
          title: Text(t.agents_updated),
          subtitle: Text(time(state['lastExport'])),
          trailing: IconButton(
            tooltip: t.refresh,
            icon: const Icon(Icons.sync),
            onPressed: _isBusy ? null : () => _do('sync'),
          ),
        ),
      if (_server['lastUsed'] case final used?) ListTile(title: Text(t.agents_last_used), subtitle: Text(time(used))),
      if (state['syncProblem'] case final String problem) AgentAbout(problem),
      AgentTitle(t.agents_for_assistant),
      AgentCopyTile(title: t.agents_address, value: url),
      AgentCopyTile(title: t.agents_access_key, value: key, isSecret: true),
      AgentCopyTile(title: t.agents_address_with_key, value: '$url/$key', isSecret: true),
      AgentCopyTile(
        title: t.agents_claude_code,
        value: 'claude mcp add --transport http fotos $url --header "Authorization: Bearer $key"',
        isSecret: true,
      ),
      AgentAbout(t.agents_for_assistant_about),
      AgentPhonesSection(
        turn: turn,
        isShared: isShared,
        writerName: state['writerName'] as String?,
        onTakeOver: _isBusy ? null : _takeOver,
        onAddPhone: _isBusy ? null : _addPhone,
      ),
      if (isWriting)
        ListTile(
          title: Text(t.agents_pictures),
          subtitle: Text(t.agents_pictures_about),
          trailing: DropdownButton<int>(
            value: const [0, 500, 2000, 5000].contains(pictures) ? pictures : 0,
            items: [
              DropdownMenuItem(value: 0, child: Text(t.disabled)),
              for (final number in const [500, 2000, 5000])
                DropdownMenuItem(
                  value: number,
                  child: Text(t.agents_pictures_newest(number: number)),
                ),
            ],
            onChanged: (number) => _share('pictures', number ?? 0),
          ),
        ),
      ListTile(
        title: Text(t.agents_new_key),
        onTap: () async {
          final warning = isShared ? t.agents_new_key_confirm_shared : t.agents_new_key_confirm;
          if (await _asks(t.agents_new_key, warning, t.agents_new_key)) {
            await _do('rotate');
          }
        },
      ),
      if (link['isMade'] == true) ...[
        if (_server['hasUpdate'] == true) ListTile(title: Text(t.agents_update_server), onTap: () => _choose('update')),
        ListTile(title: Text(t.agents_remove_server), onTap: () => _choose('remove')),
      ],
      if (isShared) _leaveTile(context, t.agents_remove_here_confirm),
      _disconnectTile(
        context,
        title: isShared ? t.agents_disconnect_all : t.agents_disconnect,
        warning: switch ((link['hasSignIn'] == true, isShared)) {
          (true, false) => t.agents_disconnect_confirm,
          (true, true) => t.agents_disconnect_confirm_shared,
          (false, false) => t.agents_disconnect_confirm_token,
          (false, true) => t.agents_disconnect_confirm_token_shared,
        },
      ),
    ];
  }

  /// A way out that has to be confirmed
  Widget _endTile(BuildContext context, {required String title, required String warning, required String action}) =>
      ListTile(
        title: Text(title, style: TextStyle(color: context.colorScheme.error)),
        onTap: () async {
          if (await _asks(title, warning, title)) {
            await _do(action);
          }
        },
      );

  /// This phone forgets the server, which stays for the others
  Widget _leaveTile(BuildContext context, String warning) =>
      _endTile(context, title: context.t.agents_remove_here, warning: warning, action: 'leave');

  Widget _disconnectTile(BuildContext context, {required String title, required String warning}) =>
      _endTile(context, title: title, warning: warning, action: 'disconnect');

  /// Both need the access to Cloudflare once more.
  Future<void> _choose(String purpose) async {
    final t = context.t;
    final how = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(purpose == 'update' ? t.agents_update_server : t.agents_remove_server),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop('signIn'),
            child: Text(t.agents_cloudflare_set_up),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop('paste'),
            child: Text(t.agents_cloudflare_token),
          ),
        ],
      ),
    );
    if (how == 'signIn') {
      await _browser('signIn', {'purpose': purpose});
    } else if (how == 'paste' && mounted) {
      await _paste(purpose);
    }
  }

  Future<void> _share(String what, Object value) =>
      _do('sharing', {...(_state!['sharing'] as Map).cast<String, Object?>(), what: value});

  List<Widget> _rights(BuildContext context, Map<String, dynamic> sharing) {
    final t = context.t;
    return [
      AgentTitle(t.agents_rights),
      for (final (key, title, about) in [
        ('changes', t.agents_allow_changes, t.agents_allow_changes_about),
        ('people', t.agents_share_people, t.agents_share_people_about),
        ('locations', t.agents_share_locations, null),
        ('originals', t.agents_share_originals, t.agents_share_originals_about),
      ])
        SwitchListTile(
          title: Text(title),
          subtitle: about == null ? null : Text(about),
          value: sharing[key] == true,
          onChanged: _isBusy ? null : (value) => _share(key, value),
        ),
    ];
  }
}

class _EnterDialog extends StatefulWidget {
  final String title;
  final String about;
  final List<String> labels;

  /// Where to get what is asked for
  final Uri? page;

  const _EnterDialog({required this.title, required this.about, required this.labels, this.page});

  @override
  State<_EnterDialog> createState() => _EnterDialogState();
}

class _EnterDialogState extends State<_EnterDialog> {
  late final _fields = [for (final _ in widget.labels) TextEditingController()];

  @override
  void dispose() {
    for (final field in _fields) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.title),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.about.isNotEmpty) Text(widget.about),
        if (widget.page case final page?)
          TextButton(
            onPressed: () => unawaited(launchUrl(page, mode: LaunchMode.externalApplication)),
            child: Text(page.host.contains('drime') ? 'Drime' : context.t.agents_cloudflare_open),
          ),
        for (final (i, label) in widget.labels.indexed)
          TextField(
            controller: _fields[i],
            // the last one is always a secret
            obscureText: i == widget.labels.length - 1,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(labelText: label),
          ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.t.cancel)),
      TextButton(
        onPressed: () => Navigator.of(context).pop([for (final field in _fields) field.text]),
        child: Text(context.t.continue$),
      ),
    ],
  );
}
