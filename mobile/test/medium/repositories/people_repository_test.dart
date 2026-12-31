import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/dao/person.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/infrastructure/repositories/timeline.repository.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../repository_context.dart';

void main() {
  late MediumRepositoryContext ctx;
  late PeopleDatabaseRepository sut;

  setUpAll(initializeDateFormatting);

  setUp(() {
    ctx = MediumRepositoryContext();
    sut = PeopleDatabaseRepository(ctx.db);
  });

  tearDown(() async {
    await ctx.dispose();
  });

  group('watchPeopleForAsset', () {
    test('does not duplicate a person with multiple face records on the same asset', () async {
      // Regression check for #20585: a join on asset_face_entity returned one row
      // per face, so a person appeared twice in the asset details panel when the
      // same face was on the asset more than once (e.g., metadata import + ML)
      final user = await ctx.newUser();
      final asset = await ctx.newRemoteAsset(ownerId: user.id);

      final person = await ctx.newPerson(ownerId: user.id);
      await ctx.newFace(assetId: asset.id, personId: person.id);
      await ctx.newFace(assetId: asset.id, personId: person.id);

      final people = await sut.watchPeopleForAsset(asset.id).first;

      expect(people, hasLength(1));
      expect(people.single.id, person.id);
    });

    test('returns all distinct people of an asset', () async {
      final user = await ctx.newUser();
      final asset = await ctx.newRemoteAsset(ownerId: user.id);

      final person1 = await ctx.newPerson(ownerId: user.id);
      final person2 = await ctx.newPerson(ownerId: user.id);
      await ctx.newFace(assetId: asset.id, personId: person1.id);
      await ctx.newFace(assetId: asset.id, personId: person2.id);

      final people = await sut.watchPeopleForAsset(asset.id).first;

      expect(people, hasLength(2));
      expect(people.map((person) => person.id), containsAll([person1.id, person2.id]));
    });

    test('does not return hidden people', () async {
      final user = await ctx.newUser();
      final asset = await ctx.newRemoteAsset(ownerId: user.id);

      final hidden = await ctx.newPerson(ownerId: user.id, isHidden: true);
      await ctx.newFace(assetId: asset.id, personId: hidden.id);

      final people = await sut.watchPeopleForAsset(asset.id).first;

      expect(people, isEmpty);
    });

    test('does not return people from other assets', () async {
      final user = await ctx.newUser();
      final asset = await ctx.newRemoteAsset(ownerId: user.id);
      final otherAsset = await ctx.newRemoteAsset(ownerId: user.id);

      final person = await ctx.newPerson(ownerId: user.id);
      await ctx.newFace(assetId: otherAsset.id, personId: person.id);

      final people = await sut.watchPeopleForAsset(asset.id).first;

      expect(people, isEmpty);
    });
  });

  test('photos that are only on the phone count, as long as Drime does not have them', () async {
    final user = await ctx.newUser();
    final person = await ctx.newPerson(ownerId: user.id, name: '');
    final timeline = TimelineRepository(ctx.db).person(user.id, person.id, .day);
    final remote = await ctx.newRemoteAsset(ownerId: user.id, createdAt: DateTime.utc(2026, 5, 2, 12));
    await ctx.newFace(assetId: remote.id, personId: person.id);
    for (final (id, day) in [('a', 1), ('b', 3)]) {
      await ctx.newLocalAsset(id: id, checksum: 'sum-$id', createdAt: DateTime.utc(2026, 5, day, 12));
      await ctx.newFace(assetId: SmartIndex.phoneId('sum-$id'), personId: person.id);
    }
    expect((await sut.watchAll().first).single.id, person.id);
    expect((await sut.watchPeopleForAsset(SmartIndex.phoneId('sum-a')).first).single.id, person.id);
    Future<List<String?>> shown() async => [
      for (final asset in await timeline.assetSource(0, 10)) asset.localId ?? asset.remoteId,
    ];
    expect(await shown(), ['b', remote.id, 'a']);
    expect((await timeline.bucketSource().first).map((bucket) => bucket.assetCount), [1, 1, 1]);
    // a copy on the phone is not another photo
    await ctx.newLocalAsset(id: 'c', checksum: 'sum-b', createdAt: DateTime.utc(2026, 5, 3, 12));
    expect(await shown(), ['b', remote.id, 'a']);
    // hidden now: Drime has it, in the locked folder
    await ctx.newRemoteAsset(ownerId: user.id, checksum: 'sum-b', visibility: .locked);
    expect(await shown(), [remote.id, 'a']);
    expect(await sut.watchAll().first, isEmpty);
  });
}
