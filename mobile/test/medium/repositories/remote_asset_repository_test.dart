import 'package:async/async.dart';
import 'package:drift/drift.dart' hide isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_exif.repository.dart';
import 'package:immich_mobile/utils/option.dart';

import '../repository_context.dart';

void main() {
  late MediumRepositoryContext ctx;
  late RemoteAssetRepository sut;

  setUp(() {
    ctx = MediumRepositoryContext();
    sut = RemoteAssetRepository(ctx.db);
  });

  tearDown(() async {
    await ctx.dispose();
  });

  group('getStackChildren', () {
    test('returns stack children from oldest to newest', () async {
      final user = await ctx.newUser();
      const stackId = 'stack';
      final primary = await ctx.newRemoteAsset(
        id: 'primary',
        ownerId: user.id,
        stackId: stackId,
        createdAt: DateTime(2026, 1, 2),
      );
      final beforePrimary = await ctx.newRemoteAsset(
        id: 'before-primary',
        ownerId: user.id,
        stackId: stackId,
        createdAt: DateTime(2026, 1, 1),
      );
      final afterPrimary = await ctx.newRemoteAsset(
        id: 'after-primary',
        ownerId: user.id,
        stackId: stackId,
        createdAt: DateTime(2026, 1, 3),
      );
      await ctx.newRemoteAsset(ownerId: user.id, stackId: 'other-stack');

      final primaryAsset = await sut.get(primary.id);
      final stack = await sut.getStackChildren(primaryAsset!);

      expect(stack.map((asset) => asset.id), [beforePrimary.id, afterPrimary.id]);
    });
  });

  group('getByChecksum', () {
    late String userId;

    setUp(() async {
      final user = await ctx.newUser();
      userId = user.id;
      await ctx.newAuthUser(id: userId);
    });

    test('returns all assets when a partner shares the checksum', () async {
      const checksum = 'shared-partner-checksum';
      final mine = await ctx.newRemoteAsset(ownerId: userId, checksum: checksum);
      final partner = await ctx.newUser();
      final theirs = await ctx.newRemoteAsset(ownerId: partner.id, checksum: checksum);

      final result = await sut.getAllDebugForChecksum(checksum);
      final mineResult = result.firstWhere((asset) => asset.id == mine.id);
      final theirResult = result.firstWhere((asset) => asset.id == theirs.id);

      expect(result, isNotEmpty);
      expect(mineResult.id, mine.id);
      expect(mineResult.ownerId, userId);

      expect(theirResult.id, theirs.id);
      expect(theirResult.ownerId, partner.id);
    });

    test('returns partner asset only if there is no matching user asset', () async {
      const checksum = 'partner-only';
      final partner = await ctx.newUser();
      final theirs = await ctx.newRemoteAsset(ownerId: partner.id, checksum: checksum);

      final result = await sut.getAllDebugForChecksum(checksum);

      expect(result.length, 1);
      expect(result[0].id, theirs.id);
    });

    test('returns the current user\'s asset', () async {
      const checksum = 'simple';
      final remote = await ctx.newRemoteAsset(ownerId: userId, checksum: checksum);

      final result = await sut.getAllDebugForChecksum(checksum);

      expect(result.length, 1);
      expect(result[0].id, remote.id);
    });
  });

  group('watchDeletedAssetIds', () {
    late String userId;

    setUp(() async {
      final user = await ctx.newUser();
      userId = user.id;
      await ctx.newAuthUser(id: userId);
    });

    test('hides trashed and archived assets but keeps matching and unsynced ones', () async {
      final timeline = await ctx.newRemoteAsset(ownerId: userId);
      final trashed = await ctx.newRemoteAsset(ownerId: userId, deletedAt: DateTime(2020));
      final archived = await ctx.newRemoteAsset(ownerId: userId, visibility: AssetVisibility.archive);

      final result = await sut.watchDeletedAssetIds([
        timeline.id,
        trashed.id,
        archived.id,
        'never-synced',
      ], AssetVisibility.timeline).first;

      expect(result, {trashed.id, archived.id});
    });

    test('hides assets not matching the requested visibility for archive searches', () async {
      final timeline = await ctx.newRemoteAsset(ownerId: userId);
      final archived = await ctx.newRemoteAsset(ownerId: userId, visibility: AssetVisibility.archive);

      final result = await sut.watchDeletedAssetIds([timeline.id, archived.id], AssetVisibility.archive).first;

      expect(result, {timeline.id});
    });

    test('emits when an asset is trashed and again when it is restored', () async {
      final asset = await ctx.newRemoteAsset(ownerId: userId);
      final queue = StreamQueue(sut.watchDeletedAssetIds([asset.id], AssetVisibility.timeline));

      expect(await queue.next, isEmpty);

      await sut.trash([asset.id]);
      expect(await queue.next, {asset.id});

      await sut.restoreTrash([asset.id]);
      expect(await queue.next, isEmpty);

      await queue.cancel();
    });
  });

  group('updateAssets', () {
    Future<String?> groupDate(String id) async =>
        (await (ctx.db.remoteAssetEntity.select()..where((row) => row.id.equals(id))).getSingle()).groupDate;

    test('a created_at edit moves group_date only for rows without local_date_time', () async {
      final user = await ctx.newUser();
      final withLocal = await ctx.newRemoteAsset(ownerId: user.id, localDateTime: DateTime.utc(2024, 1, 5, 12));
      final noLocal = await ctx.newRemoteAsset(ownerId: user.id, createdAt: DateTime.utc(2024, 1, 1, 12));
      final clearLocal = ctx.db.update(ctx.db.remoteAssetEntity)..where((row) => row.id.equals(noLocal.id));
      await clearLocal.write(const RemoteAssetEntityCompanion(localDateTime: Value(null)));

      await sut.updateAssets([withLocal.id, noLocal.id], createdAt: .some(DateTime.utc(2026, 7, 24, 12)));

      expect(await groupDate(withLocal.id), '2024-01-05');
      expect(await groupDate(noLocal.id), '2026-07-24');
    });

    test('a favorite edit leaves group_date alone', () async {
      final user = await ctx.newUser();
      final asset = await ctx.newRemoteAsset(ownerId: user.id, createdAt: DateTime.utc(2024, 1, 1, 12));
      final clearLocal = ctx.db.update(ctx.db.remoteAssetEntity)..where((row) => row.id.equals(asset.id));
      await clearLocal.write(const RemoteAssetEntityCompanion(localDateTime: Value(null)));

      await sut.updateAssets([asset.id], isFavorite: const .some(true));

      expect(await groupDate(asset.id), '2024-01-01');
    });
  });

  test('moveDates moves each photo by the same distance, and its day in the timeline', () async {
    final user = await ctx.newUser();
    final dates = [DateTime.utc(2026, 1, 2, 23), DateTime.utc(2026, 1, 2, 23, 5), DateTime.utc(2026, 1, 4, 1)];
    for (final (index, date) in dates.indexed) {
      await ctx.newRemoteAsset(id: '$index', ownerId: user.id, createdAt: date, localDateTime: date);
      await ctx.newRemoteExif(assetId: '$index');
    }
    final exif = RemoteExifRepository(ctx.db);
    await exif.updateExif(['0'], dateTimeOriginal: .some(dates[0]), timeZone: const .some('UTC+05:30'));

    const distance = Duration(minutes: 61);
    await sut.moveDates(['0', '1'], distance);
    await exif.moveDates(['0', '1'], distance);

    final rows = {for (final row in await ctx.db.select(ctx.db.remoteAssetEntity).get()) row.id: row};
    expect(
      [for (var i = 0; i < 3; i++) rows['$i']!.createdAt.toUtc()],
      [dates[0].add(distance), dates[1].add(distance), dates[2]],
    );
    expect([for (var i = 0; i < 3; i++) rows['$i']!.groupDate], ['2026-01-03', '2026-01-03', '2026-01-04']);
    final info = {for (final row in await ctx.db.select(ctx.db.remoteExifEntity).get()) row.assetId: row};
    expect(info['0']!.dateTimeOriginal!.toUtc(), dates[0].add(distance));
    expect(info['0']!.timeZone, 'UTC+05:30');
    expect(info['1']!.dateTimeOriginal, isNull);
  });
}
