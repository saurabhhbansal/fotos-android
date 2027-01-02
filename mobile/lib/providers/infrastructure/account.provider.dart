import 'dart:io';

import 'package:collection/collection.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

// What the account page shows

final accountStorageProvider = FutureProvider.autoDispose((ref) => DrimeService.instance.accountStorage());

/// How far search and people have looked at the photos
final accountLookingProvider = FutureProvider.autoDispose((ref) => DrimeService.instance.looking());

/// The photos and videos of All Photos
final accountCountsProvider = StreamProvider.autoDispose<({int photos, int videos})>((ref) {
  final user = ref.watch(currentUserProvider.select((user) => user?.id));
  return user == null ? const Stream.empty() : ref.watch(driftProvider).timelineRepository.watchCounts([user]);
});

/// The picture the person chose for the account. It stays on this phone, and is shown for that account only.
final accountPictureProvider = AsyncNotifierProvider<AccountPictureNotifier, File?>(AccountPictureNotifier.new);

class AccountPictureNotifier extends AsyncNotifier<File?> {
  /// Large enough for the account page on any phone
  static const _edge = 360.0;

  @override
  Future<File?> build() async {
    final user = ref.watch(currentUserProvider.select((user) => user?.id));
    return user == null ? null : (await _kept(user)).firstOrNull;
  }

  Future<void> choose() async {
    final user = ref.read(currentUserProvider)?.id;
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: _edge,
      maxHeight: _edge,
      imageQuality: 85,
    );
    if (user == null || picked == null) {
      return;
    }
    // a name of its own each time: a picture is kept in memory by its path
    final directory = await getApplicationSupportDirectory();
    final path = p.join(directory.path, '${_prefix(user)}${DateTime.now().millisecondsSinceEpoch}.jpg');
    final picture = await File(picked.path).copy(path);
    for (final old in await _kept(user)) {
      if (old.path != picture.path) {
        await old.delete();
      }
    }
    state = AsyncData(picture);
  }

  Future<void> remove() async {
    final user = ref.read(currentUserProvider)?.id;
    if (user == null) {
      return;
    }
    for (final picture in await _kept(user)) {
      await picture.delete();
    }
    state = const AsyncData(null);
  }

  static String _prefix(String user) => 'account-picture-$user-';

  /// The newest first
  Future<List<File>> _kept(String user) async {
    final directory = await getApplicationSupportDirectory();
    final pictures = await directory
        .list()
        .where((entry) => entry is File && p.basename(entry.path).startsWith(_prefix(user)))
        .cast<File>()
        .toList();
    return pictures..sort((a, b) => b.path.compareTo(a.path));
  }
}
