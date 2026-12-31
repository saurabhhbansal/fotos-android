import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/shared_hidden.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/album.provider.dart';
import 'package:immich_mobile/widgets/sharing/shared_report.dart';

/// Who invites and what is hidden in shared albums. Read again whenever the albums of the app change.
final sharedHiddenProvider = FutureProvider.autoDispose<SharedHiddenState>((ref) {
  ref.watch(remoteAlbumProvider.select((state) => state.albums));
  return DrimeService.instance.sharedHidden();
});

/// Albums other people shared with this account, before anything of them is shown: who it is comes first
/// (`SharedInvitations` of the iPhone app). Takes no space without any.
class SharedInvitations extends ConsumerWidget {
  const SharedInvitations({super.key});

  Future<void> _set(BuildContext context, WidgetRef ref, AlbumInvitation album, {required bool isHidden}) async {
    if (await hideShared(context, [
      (kind: HiddenKind.album, id: album.folder, name: album.album),
    ], isHidden: isHidden)) {
      ref.invalidate(sharedHiddenProvider);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.t;
    final invitations = ref.watch(sharedHiddenProvider).valueOrNull?.invitations ?? const [];
    return Column(
      children: [
        for (final album in invitations)
          Card.filled(
            color: context.colorScheme.surfaceContainer,
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    spacing: 12,
                    children: [
                      Icon(Icons.mail_outline_rounded, color: context.primaryColor),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.shared_invitation(name: album.person?.name ?? t.shared_somebody, album: album.album),
                              style: context.textTheme.titleSmall,
                            ),
                            if (album.person?.email case final email?
                                when email.isNotEmpty && email != album.person?.name)
                              Text(email, style: context.textTheme.bodySmall),
                          ],
                        ),
                      ),
                      PopupMenuButton<Future<void> Function()>(
                        onSelected: (action) => unawaited(action()),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: () => _set(context, ref, album, isHidden: true),
                            child: Text(t.shared_hide_album),
                          ),
                          if (album.person?.id case final id?)
                            PopupMenuItem(
                              value: () async {
                                if (await blockPerson(context, id, album.person?.name ?? t.shared_somebody)) {
                                  ref.invalidate(sharedHiddenProvider);
                                }
                              },
                              child: Text(t.shared_block_ask),
                            ),
                          PopupMenuItem(
                            value: () async {
                              if (await SharedReportPage.open(context, (
                                folder: album.folder,
                                album: album.album,
                                photo: null,
                                person: album.person,
                              ))) {
                                ref.invalidate(sharedHiddenProvider);
                              }
                            },
                            child: Text(t.shared_report_ask),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilledButton(
                      onPressed: () => unawaited(_set(context, ref, album, isHidden: false)),
                      child: Text(t.shared_show_album),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Everything that is hidden in shared albums, to show it again (`HiddenSharedPage`)
class SharedHiddenPage extends ConsumerWidget {
  const SharedHiddenPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.t;
    final hidden = ref.watch(sharedHiddenProvider).valueOrNull?.hidden;
    final sections = {
      HiddenKind.person: t.shared_blocked_people,
      HiddenKind.album: t.shared_hidden_albums,
      HiddenKind.photo: t.shared_hidden_photos,
      HiddenKind.comment: t.shared_hidden_comments,
    };
    return Scaffold(
      appBar: AppBar(title: Text(t.shared_hidden_title)),
      body: hidden == null
          ? const Center(child: CircularProgressIndicator())
          : hidden.isEmpty
          ? Center(child: Text(t.shared_hidden_nothing))
          : ListView(
              children: [
                for (final MapEntry(key: kind, value: title) in sections.entries)
                  if (hidden.where((thing) => thing.kind == kind).toList() case final things
                      when things.isNotEmpty) ...[
                    ListTile(title: Text(title, style: context.textTheme.titleSmall)),
                    for (final thing in things)
                      ListTile(
                        title: Text(
                          kind == HiddenKind.photo
                              ? t.shared_hidden_photo(album: thing.name ?? '')
                              : thing.name ?? t.shared_no_name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: TextButton(
                          onPressed: () async {
                            if (await hideShared(context, [thing], isHidden: false)) {
                              ref.invalidate(sharedHiddenProvider);
                            }
                          },
                          child: Text(kind == HiddenKind.person ? t.shared_unblock : t.shared_show),
                        ),
                      ),
                  ],
              ],
            ),
    );
  }
}
