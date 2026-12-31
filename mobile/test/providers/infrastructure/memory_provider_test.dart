import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/db/main/table/remote/asset.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/domain/services/user.service.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/memory_rules.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../../medium/repository_context.dart';

class _MockUserService extends Mock implements UserService {}

class _Drime extends Fake implements DrimeService {
  List<FoundMemory> found = const [];
  int asked = 0;

  @override
  Future<List<FoundMemory>> memories() async {
    asked++;
    return found;
  }
}

void main() {
  late MediumRepositoryContext ctx;
  late String userId;
  late _Drime drime;

  setUp(() async {
    ctx = MediumRepositoryContext();
    userId = (await ctx.newUser()).id;
    DrimeService.instance = drime = _Drime();
  });
  tearDown(() => ctx.dispose());

  FoundMemory memory(List<String> photos, {MemoryKind kind = .bestOf, String? cover}) => (
    id: kind.name,
    kind: kind,
    year: 2025,
    name: null,
    person: null,
    title: null,
    date: DateTime.utc(2025),
    isFavorite: false,
    photos: photos,
    cover: cover ?? photos.first,
  );

  ProviderContainer container({bool isOn = true}) {
    final service = _MockUserService();
    when(service.tryGetMyUser).thenReturn(
      UserDto(id: userId, email: 'user@test.dev', name: 'user', memoryEnabled: isOn, profileChangedAt: DateTime(2026)),
    );
    when(service.watchMyUser).thenAnswer((_) => const Stream.empty());
    final container = ProviderContainer(
      overrides: [
        driftProvider.overrideWithValue(ctx.db),
        currentUserProvider.overrideWith((ref) => CurrentUserProvider(service)),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('photos in Drime and on this phone, in their order, and none without three', () async {
    for (final id in ['a', 'b', 'c', 'd']) {
      await ctx.newRemoteAsset(id: id, ownerId: userId);
    }
    final here = await ctx.newLocalAsset(id: '7', checksum: 'here');
    final name = SmartIndex.phoneId('here');
    drime.found = [
      memory(['c', name, 'a'], cover: name),
      memory(['a', 'b', 'gone'], kind: .town),
    ];
    final memories = await container().read(memoriesProvider.future);
    expect(memories.single.assets.map((photo) => photo.id), ['c', here.id, 'a']);
    expect(memories.single.cover.id, here.id);
  });

  test('photos of excluded albums only in a memory somebody made', () async {
    for (final id in ['a', 'b', 'c', 'd']) {
      await ctx.newRemoteAsset(id: id, ownerId: userId);
    }
    final album = await ctx.newRemoteAlbum(ownerId: userId);
    await ctx.newRemoteAlbumAsset(albumId: album.id, assetId: 'a');
    await ctx.db.remoteAlbumRepository.setExcludedFromTimeline(album.id, true);
    drime.found = [
      memory(['a', 'b', 'c', 'd']),
      memory(['a', 'b', 'c', 'd'], kind: .custom),
    ];
    final memories = await container().read(memoriesProvider.future);
    expect([for (final memory in memories) memory.assets.length], [3, 4]);
  });

  test('a hidden photo leaves at once; nothing is asked when memories are switched off', () async {
    for (final id in ['a', 'b', 'c', 'd']) {
      await ctx.newRemoteAsset(id: id, ownerId: userId);
    }
    drime.found = [
      memory(['a', 'b', 'c', 'd']),
    ];
    expect(await container(isOn: false).read(memoriesProvider.future), isEmpty);
    expect(drime.asked, 0);

    var shown = const <Memory>[];
    container().listen(memoriesProvider, (_, next) => shown = next.valueOrNull ?? const []);
    Future<void> until(int count) async {
      for (var i = 0; i < 200 && (shown.isEmpty || shown.single.assets.length != count); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(shown.single.assets, hasLength(count));
    }

    await until(4);
    final watch = Stopwatch()..start();
    await (ctx.db.update(ctx.db.remoteAssetEntity)..where((row) => row.id.equals('a'))).write(
      const RemoteAssetEntityCompanion(visibility: .new(AssetVisibility.locked)),
    );
    await until(3);
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
  });
}
