import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/domain/services/user.service.dart';
import 'package:immich_mobile/drime/smart_album.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/presentation/widgets/map/album_map.dart';
import 'package:immich_mobile/providers/album_lists.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:mocktail/mocktail.dart';

import '../fixtures/user.stub.dart';
import '../medium/repository_context.dart';

class _Users extends Mock implements UserService {}

UserService _users() {
  final users = _Users();
  when(users.tryGetMyUser).thenReturn(null);
  when(users.watchMyUser).thenAnswer((_) => const Stream.empty());
  return users;
}

class _User extends CurrentUserProvider {
  _User(String id) : super(_users()) {
    state = UserStub.admin.copyWith(id: id);
  }
}

void main() {
  late MediumRepositoryContext ctx;

  setUpAll(() async {
    ctx = MediumRepositoryContext();
    await StoreService.init(storeRepository: StoreRepository(ctx.db), listenUpdates: false);
  });
  setUp(() => Store.clear());
  tearDownAll(() => ctx.dispose());

  ProviderContainer as(String user) {
    final container = ProviderContainer(overrides: [currentUserProvider.overrideWith((_) => _User(user))]);
    addTearDown(container.dispose);
    return container;
  }

  test('an album is in one folder at most, and stays when the folder goes', () {
    final container = as('a');
    final folders = container.read(albumFoldersProvider.notifier);
    List<List<String>> albums() => [for (final folder in container.read(albumFoldersProvider)) folder.albums];
    final trips = folders.create('Trips');
    final family = folders.create('Family');
    folders
      ..move('1', to: trips.id)
      ..move('2', to: trips.id)
      ..move('1', to: family.id)
      ..move('1', to: family.id);
    expect(albums(), [
      ['2'],
      ['1'],
    ]);
    folders.move('2');
    expect(albums(), [
      <String>[],
      ['1'],
    ]);
    folders
      ..rename(family.id, 'Home')
      ..delete(trips.id);
    expect(container.read(albumFoldersProvider).single.name, 'Home');
  });

  test('is kept for each account', () async {
    as('a').read(albumFoldersProvider.notifier).create('Trips');
    await pumpEventQueue();
    final album = SmartAlbum(
      id: '1',
      name: 'Summer',
      rules: [
        SmartRule(field: .between, from: DateTime(2026, 6), to: DateTime(2026, 8, 31)),
        const SmartRule(isOn: false),
      ],
    );
    as('b').read(smartAlbumsProvider.notifier)
      ..keep(album)
      ..keep(album.copyWith(name: 'Sun'));
    await pumpEventQueue();
    expect(as('b').read(albumFoldersProvider), isEmpty);
    expect(as('a').read(albumFoldersProvider).single.name, 'Trips');
    final kept = as('b').read(smartAlbumsProvider).single;
    expect(kept.name, 'Sun');
    expect(kept.rules, album.rules);
    await Store.put(StoreKey.smartAlbums, '{broken');
    expect(as('b').read(smartAlbumsProvider), isEmpty);
  });

  test('the map starts where the photos of an album are', () {
    expect(boundsOf([]), isNull);
    expect(
      boundsOf(const [LatLng(1, 5), LatLng(-2, 7), LatLng(0, 6)]),
      LatLngBounds(southwest: const LatLng(-2, 5), northeast: const LatLng(1, 7)),
    );
  });
}
