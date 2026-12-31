import 'dart:async';
import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/models/upload/share_intent_attachment.model.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/share_inbox.dart';
import 'package:immich_mobile/services/share_intent_service.dart';
import 'package:logging/logging.dart';

final shareIntentUploadProvider = StateNotifierProvider<ShareIntentUploadStateNotifier, List<ShareIntentAttachment>>(
  (ref) => ShareIntentUploadStateNotifier(
    ref.watch(appRouterProvider),
    ref.read(waitingSharesProvider.notifier),
    ref.read(shareInboxProvider),
    ref.read(shareIntentServiceProvider),
  ),
);

class ShareIntentUploadStateNotifier extends StateNotifier<List<ShareIntentAttachment>> {
  final AppRouter router;
  final ShareInboxSender _sender;
  final ShareInbox _inbox;
  final ShareIntentService _shareIntentService;
  final _log = Logger('ShareIntentUpload');

  /// Attachment → the file in the app's own storage
  final _kept = <int, WaitingFile>{};

  ShareIntentUploadStateNotifier(this.router, this._sender, this._inbox, this._shareIntentService) : super([]);

  void init() {
    _shareIntentService.onSharedMedia = onSharedMedia;
    _shareIntentService.init();
  }

  void onSharedMedia(List<ShareIntentAttachment> attachments) {
    router.removeWhere((route) => route.name == "ShareIntentRoute");
    clearAttachments();
    _kept.clear();
    if (Store.tryGet(StoreKey.accessToken) == null) {
      // the sign-in page says that they wait
      unawaited(_keepForSignIn(attachments));
      return;
    }
    addAttachments(attachments);
    unawaited(router.push(ShareIntentRoute(attachments: attachments)));
  }

  Future<void> _keepForSignIn(List<ShareIntentAttachment> attachments) async {
    for (final attachment in attachments) {
      try {
        await _sender.put(attachment.file);
      } on FileSystemException catch (error) {
        _log.warning('A shared file could not be kept: ${error.osError}');
      }
    }
  }

  void addAttachments(List<ShareIntentAttachment> attachments) {
    if (attachments.isEmpty) {
      return;
    }
    state = [...state, ...attachments];
  }

  void removeAttachment(ShareIntentAttachment attachment) {
    final updatedState = state.where((element) => element != attachment).toList();
    if (updatedState.length != state.length) {
      state = updatedState;
    }
  }

  void clearAttachments() {
    if (state.isEmpty) {
      return;
    }

    state = [];
  }

  /// Sends the chosen files. They are first moved into the app's own storage: what can't be sent now waits there and goes
  /// later by itself, or with another tap here.
  Future<void> uploadAll() async {
    final chosen = [
      for (final attachment in state)
        if (attachment.status != UploadStatus.complete) attachment,
    ];
    for (final attachment in chosen) {
      _change(attachment.id, (it) => it.copyWith(status: UploadStatus.running, uploadProgress: 0));
    }
    for (final attachment in chosen) {
      try {
        if (_kept[attachment.id] == null) {
          final kept = _kept[attachment.id] = await _sender.put(attachment.file);
          final file = await _inbox.file(kept);
          _change(attachment.id, (it) => it.copyWith(keptAt: file.path));
        }
      } on FileSystemException catch (error) {
        _log.warning('A shared file could not be kept: ${error.osError}');
      }
    }
    final waiting = chosen.toList();
    Future<void> worker() async {
      while (waiting.isNotEmpty) {
        await _send(waiting.removeAt(0).id);
      }
    }

    await Future.wait([for (var i = 0; i < 3; i++) worker()]);
  }

  Future<void> _send(int id) async {
    final kept = _kept[id];
    var isSent = false;
    if (kept != null) {
      if (!(await _inbox.file(kept)).existsSync()) {
        // went by itself in the meantime
        isSent = true;
      } else {
        final result = await _sender.sendOne(
          kept,
          onProgress: (sent, total) => _change(id, (it) => it.copyWith(uploadProgress: total > 0 ? sent / total : 0)),
        );
        isSent = result.isSuccess;
      }
    }
    _change(
      id,
      (it) => isSent
          ? it.copyWith(status: UploadStatus.complete, uploadProgress: 1)
          : it.copyWith(status: UploadStatus.failed),
    );
  }

  void _change(int id, ShareIntentAttachment Function(ShareIntentAttachment attachment) change) {
    if (mounted) {
      state = [for (final attachment in state) attachment.id == id ? change(attachment) : attachment];
    }
  }
}
