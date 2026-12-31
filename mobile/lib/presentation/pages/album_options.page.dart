import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/album.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/drime/shared_hidden.dart';
import 'package:immich_mobile/drime/shared_notes.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/keep_awake.dart';
import 'package:immich_mobile/utils/bytes_units.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:immich_mobile/widgets/sharing/shared_report.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'package:share_plus/share_plus.dart';

/// Shares an album through Drime: with a link anybody can open in a browser, or with people who have a Drime account. An
/// album of the library is copied for that by Drime; the library itself is never shared.
@RoutePage()
class AlbumOptionsPage extends ConsumerStatefulWidget {
  final RemoteAlbum album;
  const AlbumOptionsPage({super.key, required this.album});

  @override
  ConsumerState<AlbumOptionsPage> createState() => _AlbumOptionsPageState();
}

class _AlbumOptionsPageState extends ConsumerState<AlbumOptionsPage> {
  static final _log = Logger('AlbumOptionsPage');

  AlbumSharing? _sharing;
  String? _problem;
  bool _isBusy = false;

  /// The copying that is going on
  String? _job;
  (int, int)? _progress;

  /// Cancel was pressed: whatever the copying still answers, nothing is shared after it
  bool _isCancelled = false;

  DrimeService get _drime => DrimeService.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  /// A copying that is going on, begun when the page was open before, is followed again.
  Future<void> _open() async {
    await _do(() => _drime.share(widget.album.id));
    if (!mounted || _sharing?.copying == null) {
      return;
    }
    await _do(() async {
      await _copy(isPlain: false);
      return _sharing!;
    });
  }

  @override
  void dispose() {
    KeepAwake.set(this, isOn: false);
    super.dispose();
  }

  /// Does one step after the other and shows what came of it.
  Future<bool> _do(Future<AlbumSharing> Function() work) async {
    if (_isBusy) {
      return false;
    }
    setState(() {
      _isBusy = true;
      _problem = null;
    });
    String? problem;
    AlbumSharing? sharing;
    var isDone = false;
    try {
      sharing = await work();
      isDone = true;
    } on DrimeException catch (error) {
      if (error.status == DrimeService.cancelled) {
        // what was copied until then stays, and the next try adds the rest
        sharing = await _drime.share(widget.album.id).then<AlbumSharing?>((now) => now, onError: (_) => null);
      } else {
        problem = error.message;
      }
    } catch (error, stack) {
      _log.warning('Sharing did not work', error, stack);
      problem = mounted ? context.t.share_album_error : null;
    }
    if (!mounted) {
      return false;
    }
    setState(() {
      _isBusy = false;
      _setJob(null);
      _progress = null;
      _sharing = sharing ?? _sharing;
      _problem = problem ?? _problem;
    });
    return isDone;
  }

  /// The screen stays on while an album is copied.
  void _setJob(String? job) {
    _job = job;
    KeepAwake.set(this, isOn: job != null);
  }

  Future<AlbumSharing> _act(String action, [Map<String, Object?> how = const {}]) =>
      _drime.share(_sharing?.album ?? widget.album.id, action, how);

  /// An album of the library needs its copies in Drime first.
  Future<void> _copy({required bool isPlain}) async {
    final sharing = _sharing!;
    // (an empty one is looked at again: there has to be something to show)
    final isFilled = sharing.missing == 0 && sharing.photos != 0;
    final running = sharing.copying;
    if (running == null && sharing.album != null && (isFilled || SharedAlbums.isId(widget.album.id))) {
      return;
    }
    final job = running ?? DrimeOAuth.random();
    _isCancelled = false;
    setState(() => _setJob(job));
    final copied = await _drime.copyAlbum(
      widget.album.id,
      isPlain: isPlain,
      job: job,
      progress: (done, total) {
        if (mounted) {
          setState(() => _progress = (done, total));
        }
      },
    );
    if (mounted) {
      setState(() {
        _setJob(null);
        _sharing = copied.sharing;
        _problem = copied.problem;
      });
    }
    if (_isCancelled) {
      throw const DrimeException(DrimeService.cancelled, 'Cancelled.');
    }
  }

  void _cancel() {
    _isCancelled = true;
    // (without an answer nothing is lost: the page doesn't go on)
    unawaited(_drime.call('share', {'action': 'stop', 'job': _job}).then((_) {}, onError: (_) {}));
  }

  /// What was done to the shared album, with what the page is about
  AlbumSharing _with(AlbumSharing done) => AlbumSharing(
    album: done.album,
    isMine: done.isMine,
    arePeopleKnown: done.arePeopleKnown,
    people: done.people,
    link: done.link,
    photos: done.photos,
    missing: _sharing?.missing ?? 0,
    bytes: _sharing?.bytes ?? 0,
    isListed: done.isListed,
    letsAdd: done.letsAdd,
  );

  Future<bool> _confirm(String title, String content) async =>
      await showDialog<bool>(
        context: context,
        builder: (_) => ConfirmDialog(title: title, content: content, ok: context.t.confirm),
      ) ??
      false;

  Future<void> _invite() async {
    final invitation = await showDialog<({String email, bool canEdit})>(
      context: context,
      builder: (_) => _InviteDialog(canEdit: _sharing?.letsAdd ?? false),
    );
    if (invitation == null || !mounted) {
      return;
    }
    final isDone = await _do(() async {
      await _copy(isPlain: false);
      return _with(await _act('invite', {'email': invitation.email, 'canEdit': invitation.canEdit}));
    });
    if (isDone && mounted && !_sharing!.isListed) {
      setState(() => _problem = context.t.share_album_not_listed);
    }
  }

  Future<void> _link() async {
    final link = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _LinkDialog(link: _sharing?.link),
    );
    if (link == null || !mounted) {
      return;
    }
    final isNew = _sharing?.link == null;
    await _do(() async {
      if (isNew) {
        await _copy(isPlain: true);
      }
      return _with(await _act('link', link));
    });
  }

  Future<void> _unlink() async {
    if (await _confirm(context.t.share_album_link_off, context.t.share_album_link_off_confirm)) {
      await _do(() async => _with(await _act('unlink')));
    }
  }

  Future<void> _remove(AlbumMember person) async {
    if (await _confirm(context.t.share_album_remove_person, context.t.share_album_remove_person_confirm)) {
      await _do(() async => _with(await _act('remove', {'person': person.id})));
    }
  }

  Future<void> _stop() async {
    if (await _confirm(context.t.share_album_stop, context.t.share_album_stop_confirm)) {
      await _do(() async => _with(await _act('end')));
    }
  }

  Future<void> _leave() async {
    if (!await _confirm(context.t.leave_album, context.t.share_album_leave_confirm) || !mounted) {
      return;
    }
    final user = ref.read(currentUserProvider);
    final isDone = await _do(() async {
      await ref.read(remoteAlbumProvider.notifier).leaveAlbum(widget.album.id, userId: user!.id);
      return _sharing!;
    });
    if (isDone && mounted) {
      unawaited(context.navigateTo(const AlbumsRoute()));
    }
  }

  // About the others in it

  /// What was in the album may be gone now
  void _toAlbums({required bool isDone}) {
    if (isDone && mounted) {
      unawaited(context.navigateTo(const AlbumsRoute()));
    }
  }

  Future<void> _ownerOf(Future<void> Function(ReportSubject subject) action) async {
    ReportSubject? subject;
    try {
      final about = await _drime.aboutShared(widget.album.id);
      subject = (folder: about.folder, album: about.album, photo: null, person: about.person);
    } on DrimeException catch (error) {
      if (mounted) {
        setState(() => _problem = error.message);
      }
    }
    if (subject != null && mounted) {
      await action(subject);
    }
  }

  Future<void> _hideAlbum() => _ownerOf((subject) async {
    final isDone = await hideShared(context, [
      (kind: HiddenKind.album, id: subject.folder, name: subject.album),
    ], isHidden: true);
    _toAlbums(isDone: isDone);
  });

  /// Somebody Drime did not name can only be reported, which hides the album.
  Future<void> _block(ReportSubject subject) async {
    final id = subject.person?.id;
    if (id == null) {
      return _report(subject);
    }
    final name = subject.person?.name ?? context.t.shared_somebody;
    _toAlbums(isDone: await blockPerson(context, id, name));
  }

  Future<void> _report(ReportSubject subject) async => _toAlbums(isDone: await SharedReportPage.open(context, subject));

  Future<void> _reportMember(AlbumMember person) => _ownerOf(
    (subject) => _report((
      folder: subject.folder,
      album: subject.album,
      photo: null,
      person: (id: person.number, name: person.name, email: person.email),
    )),
  );

  @override
  Widget build(BuildContext context) {
    final sharing = _sharing;
    return Scaffold(
      appBar: AppBar(title: Text(context.t.share_album), centerTitle: true),
      body: ListView(
        children: [
          SizedBox(height: 4, child: _isBusy && _job == null ? const LinearProgressIndicator() : null),
          if (_problem case final problem?)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(problem, style: TextStyle(color: context.colorScheme.error)),
            ),
          if (_job != null) _buildCopying(context),
          if (sharing != null) ...[
            if (sharing.isMine) ...[
              if (sharing.missing > 0) _buildMissing(context, sharing),
              ..._buildLink(context, sharing.link),
              const Divider(),
            ] else
              ListTile(
                leading: const Icon(Icons.person_outline_rounded),
                title: Text(context.t.shared_by_user(user: widget.album.ownerName)),
                trailing: PopupMenuButton<Future<void> Function()>(
                  enabled: !_isBusy,
                  onSelected: (action) => unawaited(action()),
                  itemBuilder: (_) => [
                    PopupMenuItem(value: _hideAlbum, child: Text(context.t.shared_hide_album)),
                    PopupMenuItem(value: () => _ownerOf(_block), child: Text(context.t.shared_block_ask)),
                    PopupMenuItem(value: () => _ownerOf(_report), child: Text(context.t.shared_report_ask)),
                  ],
                ),
              ),
            ..._buildPeople(context, sharing),
          ],
        ],
      ),
    );
  }

  Widget _buildCopying(BuildContext context) {
    final progress = _progress;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Text(
            progress == null
                ? context.t.share_dialog_preparing
                : context.t.share_album_copying(done: progress.$1, total: progress.$2),
          ),
          LinearProgressIndicator(value: progress == null || progress.$2 == 0 ? null : progress.$1 / progress.$2),
          TextButton(onPressed: _cancel, child: Text(context.t.cancel)),
        ],
      ),
    );
  }

  Widget _buildMissing(BuildContext context, AlbumSharing sharing) => ListTile(
    title: Text(
      context.t.share_album_about(space: formatBytes(sharing.bytes)),
      style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceSecondary),
    ),
    subtitle: sharing.album == null
        ? null
        : Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.add_rounded),
              label: Text(context.t.share_album_add_missing(count: sharing.missing)),
              onPressed: _isBusy
                  ? null
                  : () => unawaited(
                      _do(() async {
                        await _copy(isPlain: sharing.link != null && sharing.people.isEmpty);
                        return _sharing!;
                      }),
                    ),
            ),
          ),
  );

  List<Widget> _buildLink(BuildContext context, AlbumLink? link) {
    final url = link?.url;
    if (link == null || url == null) {
      return [
        ListTile(
          leading: const Icon(Icons.link_rounded),
          title: Text(context.t.share_link),
          subtitle: Text(context.t.share_album_link_about),
          enabled: !_isBusy,
          onTap: _link,
        ),
      ];
    }
    final expires = link.expires;
    return [
      ListTile(
        leading: const Icon(Icons.link_rounded),
        title: SelectableText(url),
        subtitle: Text(
          [
            link.download ?? true ? context.t.share_album_link_downloads : context.t.share_album_link_view_only,
            if (link.isLocked ?? false) context.t.share_album_link_locked,
            expires == null
                ? context.t.share_album_link_unlimited
                : context.t.share_album_link_ends(date: DateFormat.yMMMd().add_jm().format(expires)),
          ].join(' • '),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Wrap(
          spacing: 8,
          children: [
            FilledButton.tonalIcon(
              icon: const Icon(Icons.share_rounded),
              label: Text(context.t.share),
              onPressed: () => unawaited(Share.shareUri(Uri.parse(url))),
            ),
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: url));
                if (context.mounted) {
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(SnackBar(content: Text(context.t.shared_link_clipboard_copied_massage)));
                }
              },
              child: Text(context.t.copy_link),
            ),
            TextButton(onPressed: _isBusy ? null : _link, child: Text(context.t.share_album_link_settings)),
            TextButton(
              onPressed: _isBusy ? null : _unlink,
              child: Text(context.t.share_album_link_off, style: TextStyle(color: context.colorScheme.error)),
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _buildPeople(BuildContext context, AlbumSharing sharing) => [
    if (sharing.isMine)
      ListTile(
        leading: const Icon(Icons.person_add_rounded),
        title: Text(context.t.invite_people),
        subtitle: !sharing.arePeopleKnown
            ? Text(context.t.share_album_people_unknown)
            : sharing.people.isEmpty
            ? Text(context.t.share_album_invite_first)
            : null,
        enabled: !_isBusy,
        onTap: _invite,
      )
    else if (!sharing.arePeopleKnown)
      ListTile(title: Text(context.t.share_album_people_unknown)),
    if (sharing.isMine && sharing.album != null)
      SwitchListTile(
        secondary: const Icon(Icons.add_photo_alternate_outlined),
        title: Text(context.t.share_album_all_can_add),
        subtitle: Text(context.t.share_album_all_can_add_about),
        value: sharing.letsAdd,
        onChanged: _isBusy || !sharing.arePeopleKnown
            ? null
            : (value) => unawaited(_do(() async => _with(await _act('permitAll', {'canEdit': value})))),
      ),
    for (final person in sharing.people)
      ListTile(
        leading: CircleAvatar(child: Text(person.name.isEmpty ? '?' : person.name.characters.first.toUpperCase())),
        title: Text(person.name),
        subtitle: Text(
          [
            if (person.email != person.name) person.email,
            if (person.canEdit case final canEdit?)
              canEdit ? context.t.share_album_can_add : context.t.share_album_link_view_only,
          ].join('\n'),
        ),
        trailing: _buildPersonMenu(context, person, isMine: sharing.isMine),
      ),
    // (without a list of the people the answer says how it can be stopped)
    if (sharing.isMine && sharing.album != null && (sharing.people.isNotEmpty || !sharing.arePeopleKnown))
      ListTile(
        leading: Icon(Icons.block_rounded, color: context.colorScheme.error),
        title: Text(context.t.share_album_stop),
        enabled: !_isBusy,
        onTap: _stop,
      ),
    if (!sharing.isMine)
      ListTile(
        leading: Icon(Icons.exit_to_app_rounded, color: context.colorScheme.error),
        title: Text(context.t.leave_album),
        enabled: !_isBusy,
        onTap: _leave,
      ),
  ];

  Widget _buildPersonMenu(BuildContext context, AlbumMember person, {required bool isMine}) =>
      PopupMenuButton<VoidCallback>(
        enabled: !_isBusy,
        onSelected: (action) => action(),
        itemBuilder: (_) => [
          if (isMine)
            CheckedPopupMenuItem(
              checked: person.canEdit ?? false,
              value: () => unawaited(
                _do(
                  () async => _with(await _act('permit', {'person': person.id, 'canEdit': !(person.canEdit ?? false)})),
                ),
              ),
              child: Text(context.t.share_album_can_add),
            ),
          if (isMine)
            PopupMenuItem(
              value: () => unawaited(_remove(person)),
              child: Text(context.t.remove_user),
            ),
          if (person.number case final number?)
            PopupMenuItem(
              value: () => unawaited(blockPerson(context, number, person.name)),
              child: Text(context.t.shared_block_ask),
            ),
          PopupMenuItem(value: () => unawaited(_reportMember(person)), child: Text(context.t.shared_report_ask)),
        ],
      );
}

class _InviteDialog extends StatefulWidget {
  /// The first choice
  final bool canEdit;

  const _InviteDialog({required this.canEdit});

  @override
  State<_InviteDialog> createState() => _InviteDialogState();
}

class _InviteDialogState extends State<_InviteDialog> {
  final _email = TextEditingController();
  late bool _canEdit = widget.canEdit;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final email = SharedText.email(_email.text);
    return AlertDialog(
      title: Text(context.t.invite_people),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _email,
              autofocus: true,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: InputDecoration(labelText: context.t.share_album_email),
              onChanged: (_) => setState(() {}),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.t.share_album_can_add),
              value: _canEdit,
              onChanged: (value) => setState(() => _canEdit = value),
            ),
            if (email != null) Text(context.t.share_album_confirm_invite(email: email)),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.t.cancel)),
        TextButton(
          onPressed: email == null ? null : () => Navigator.of(context).pop((email: email, canEdit: _canEdit)),
          child: Text(context.t.share),
        ),
      ],
    );
  }
}

/// Drime sets everything anew when a link is changed, and never tells the password it has.
class _LinkDialog extends StatefulWidget {
  final AlbumLink? link;
  const _LinkDialog({required this.link});

  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  final _password = TextEditingController();
  late bool _download = widget.link?.download ?? true;
  late bool _isLocked = widget.link?.isLocked ?? false;
  late DateTime? _expires = widget.link?.expires;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final now = DateTime.now();
    final first = DateTime(now.year, now.month, now.day + 1);
    final expires = _expires;
    final day = await showDatePicker(
      context: context,
      firstDate: first,
      lastDate: DateTime(now.year + 5),
      initialDate: expires != null && expires.isAfter(first) ? expires : now.add(const Duration(days: 30)),
    );
    if (day != null && mounted) {
      // to the end of that day
      setState(() => _expires = DateTime(day.year, day.month, day.day, 23, 59));
    }
  }

  @override
  Widget build(BuildContext context) {
    final expires = _expires;
    return AlertDialog(
      title: Text(context.t.share_link),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.t.share_album_link_downloads),
              value: _download,
              onChanged: (value) => setState(() => _download = value),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                expires == null
                    ? context.t.share_album_link_unlimited
                    : context.t.share_album_link_ends(date: DateFormat.yMMMd().format(expires)),
              ),
              trailing: expires == null
                  ? const Icon(Icons.calendar_today_rounded)
                  : IconButton(
                      icon: const Icon(Icons.clear_rounded),
                      tooltip: context.t.share_album_link_unlimited,
                      onPressed: () => setState(() => _expires = null),
                    ),
              onTap: _pick,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.t.require_password),
              value: _isLocked,
              onChanged: (value) => setState(() => _isLocked = value),
            ),
            if (_isLocked)
              TextField(
                controller: _password,
                obscureText: true,
                decoration: InputDecoration(labelText: context.t.share_album_new_password),
                onChanged: (_) => setState(() {}),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.t.cancel)),
        TextButton(
          onPressed: _isLocked && _password.text.isEmpty
              ? null
              : () => Navigator.of(context).pop(<String, Object?>{
                  'download': _download,
                  'expires': expires?.toUtc().toIso8601String(),
                  'password': _isLocked ? _password.text : null,
                }),
          child: Text(widget.link == null ? context.t.share_album_link_create : context.t.save),
        ),
      ],
    );
  }
}
