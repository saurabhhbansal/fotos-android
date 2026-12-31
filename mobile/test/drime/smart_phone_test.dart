import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/local/album.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/album_asset.drift.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/smart/smart_phone.dart';

/// What the server in the app reads of the photos of this phone
void main() {
  test('photos that are only here, with their folder and whether that is excluded from All Photos', () async {
    final directory = await Directory.systemTemp.createTemp('phone');
    final file = File('${directory.path}/immich.sqlite');
    final db = Drift(NativeDatabase(file));
    addTearDown(() async {
      await db.close();
      await directory.delete(recursive: true);
    });
    Future<void> photo(String id, String folder, {bool isExcluded = false}) async {
      await db
          .into(db.localAssetEntity)
          .insert(
            LocalAssetEntityCompanion.insert(
              id: id,
              name: '$id.mp4',
              type: AssetType.video,
              checksum: Value('sum$id'),
              durationMs: const Value(2500),
              width: const Value(1080),
              height: const Value(2340),
              isFavorite: const Value(true),
              createdAt: Value(DateTime.utc(2026, 5, 4)),
            ),
          );
      await db
          .into(db.localAlbumEntity)
          .insert(
            LocalAlbumEntityCompanion.insert(
              id: folder,
              name: folder,
              backupSelection: BackupSelection.none,
              isExcludedFromTimeline: Value(isExcluded),
            ),
          );
      await db
          .into(db.localAlbumAssetEntity)
          .insert(LocalAlbumAssetEntityCompanion.insert(assetId: id, albumId: folder));
    }

    await photo('1', 'Camera');
    await photo('2', 'Chats', isExcluded: true);
    final photos = AndroidSmartPhone(database: file.path, headers: const {}).onlyHere()!;
    expect(photos.map((photo) => (photo.id, photo.folder, photo.isExcluded)), [
      ('1', 'Camera', false),
      ('2', 'Chats', true),
    ]);
    final first = photos.first;
    expect(
      (first.length, first.width, first.height, first.isFavorite),
      (const Duration(milliseconds: 2500), 1080, 2340, true),
    );
    expect(first.taken, DateTime.utc(2026, 5, 4));
  });
}
