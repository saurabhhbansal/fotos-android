import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/remote_album.service.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/domain/services/sync_stream.service.dart';
import 'package:immich_mobile/drime/agents/agent_catalog.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_details.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/drime_place_names.dart';
import 'package:immich_mobile/drime/drime_server.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/drime_sharing.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/drime/shared_hidden.dart';
import 'package:immich_mobile/drime/smart/analysis_copy.dart';
import 'package:immich_mobile/drime/smart/analysis_parts.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/drime/smart/smart_store.dart';
import 'package:immich_mobile/drime/smart_album.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_api.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/sync_stream.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/user_api.repository.dart';
import 'package:immich_mobile/repositories/album_api_repository.dart';
import 'package:immich_mobile/services/api.service.dart';
import 'package:openapi/api.dart' as openapi show AssetVisibility;
import 'package:openapi/api.dart' hide AssetVisibility;
import 'package:socket_io_client/socket_io_client.dart' hide Socket;
import 'package:web_socket/io_web_socket.dart';

import '../infrastructure/repository.mock.dart';
import '../medium/repository_context.dart';
import '../service.mocks.dart';
import 'fake_drime.dart';
import 'fake_smart.dart';
import 'memory_store.dart';

class _SignedInClient extends http.BaseClient {
  final http.Client _inner = IOClient();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers['cookie'] = 'immich_access_token=secret; immich_is_authenticated=true';
    return _inner.send(request);
  }
}

void main() {
  late FakeDrime drime;
  late Directory directory;
  late DrimeServer server;
  late MemoryStore store;
  late MemoryStore ending;
  late MediumRepositoryContext ctx;
  late SyncStreamService sync;
  late ApiService api;
  late DateTime now;
  var mayErase = false;
  var isFree = false;
  Future<Uint8List?> Function(Uri video)? videoPicture;
  Future<bool> Function(String original, String path, int edge)? shrink;
  Future<bool> Function(({String? localId, String? path}) original, EditRecipe recipe, String path)? edit;
  FakeLooker? looker;
  bool? mayFindPeople = true;
  late FakePhone phone;
  var phoneDates = <String, DateTime>{};

  /// The ID of this device; null: nothing is kept of the analysis
  String? deviceId;
  final places = DrimePlaceNames(File('assets/places.bin').readAsBytesSync());
  final client = _SignedInClient();

  Uri uri(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  Future<void> startServer({Duration heartbeat = const Duration(seconds: 10)}) async {
    final drimeApi = DrimeApi(store, ending: ending, site: drime.site, backoff: (_) => Duration.zero);
    server = DrimeServer(
      api: drimeApi,
      library: DrimeLibrary(
        drimeApi,
        device: 'Galaxy S25',
        model: 'samsung SM-S931B',
        deviceId: () async => deviceId ?? 'this-phone',
        phoneDates: () => phoneDates,
        directory: directory,
        largeFile: 2000,
        now: () => now,
      ),
      secret: 'secret',
      directory: directory,
      heartbeat: heartbeat,
      retryPause: Duration.zero,
      places: places,
      isFree: () async => isFree,
      videoPicture: (video) async => videoPicture?.call(video),
      shrink: (original, path, edge) async => shrink?.call(original, path, edge) ?? false,
      edit: (original, recipe, path) async => edit?.call(original, recipe, path) ?? false,
      smart: looker == null
          ? null
          : (server, account) {
              final store = SmartStore('${directory.path}/smart-$account.sqlite');
              if (mayFindPeople case final isAllowed?) {
                store.setMayFindPeople(isAllowed);
              }
              return SmartIndex(
                store: store,
                looker: looker!,
                phone: phone,
                api: server.api,
                library: server.library,
                isFree: () async => isFree,
                isSettled: () => server.isSettled,
                original: server.originalOf,
                directory: directory,
                now: () => now,
                copy: deviceId == null
                    ? null
                    : (photos) => AnalysisCopy(
                        store: store,
                        api: server.api,
                        folder: ({required bool create}) => SharedAlbums.folderIn(server.api, create: create),
                        device: () async => deviceId,
                        isFree: () async => isFree,
                        photos: photos,
                        directory: directory,
                        account: account,
                        now: () => now,
                        handPause: const Duration(milliseconds: 1),
                      ),
              );
            },
    );
    await server.start(0);
    await Store.put(StoreKey.serverEndpoint, uri('/api').toString());
    api.setEndpoint(uri('/api').toString());
  }

  setUpAll(() => TestWidgetsFlutterBinding.ensureInitialized());

  setUp(() async {
    HttpOverrides.global = null;
    isFree = false;
    mayErase = false;
    videoPicture = null;
    edit = null;
    looker = null;
    mayFindPeople = true;
    deviceId = null;
    phone = FakePhone();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    now = DateTime.utc(2026, 12, 26, 12);
    drime = FakeDrime();
    await drime.start();
    directory = await Directory.systemTemp.createTemp('drime-test');
    ending = MemoryStore();
    store = MemoryStore(
      DrimeTokens(
        access: drime.access,
        refresh: drime.refresh,
        expires: DateTime.now().add(const Duration(hours: 1)),
        scope: 'files.write folders.write analytics.read',
      ),
    );
    ctx = MediumRepositoryContext();
    await StoreService.init(storeRepository: StoreRepository(ctx.db), listenUpdates: false);
    NetworkRepository.client = client;
    api = ApiService();
    await startServer();
    sync = SyncStreamService(
      syncApiRepository: SyncApiRepository(api),
      syncStreamRepository: SyncStreamRepository(ctx.db),
      localAssetRepository: LocalAssetRepository(ctx.db),
      syncMigrationRepository: MockSyncMigrationRepository(),
      api: api,
    );
  });

  tearDown(() async {
    await server.stop();
    await drime.stop();
    await StoreService.I.dispose();
    await ctx.dispose();
    await directory.delete(recursive: true);
    debugDefaultTargetPlatformOverride = null;
    expect(drime.refused, isEmpty, reason: 'the app asked Drime for something it does not know');
    expect(drime.erased, mayErase ? anything : isEmpty);
    expect(drime.replaced, isEmpty, reason: 'a photo was lost to another one of the same name');
  });

  /// The very first listing shows what it finds as it goes: here all of it is waited for.
  Future<bool> syncNow() async {
    await server.library.refresh().catchError((_) {});
    return sync.sync();
  }

  Future<Map<String, dynamic>> appAssets() async => {
    for (final row in await ctx.db.select(ctx.db.remoteAssetEntity).get()) row.name: row,
  };

  Future<List<Map<String, dynamic>>> backUp(
    File file, {
    String? album,
    String? name,
    String? checksum,
    String? localId,
    String? instead,
    String? editOf,
    bool isPreviousUsed = false,
    bool isFavorite = false,
  }) async {
    final response = await client.post(
      uri('/api/drime/backup'),
      body: jsonEncode({
        'path': file.path,
        'name': name ?? file.uri.pathSegments.last,
        'album': album,
        'taken': DateTime.utc(2026, 7, 4, 9, 30).millisecondsSinceEpoch,
        'latitude': 30.7,
        'longitude': 76.8,
        'width': 4000,
        'height': 3000,
        'checksum': checksum,
        'localId': localId,
        'instead': instead,
        'editOf': editOf,
        'isPreviousUsed': isPreviousUsed,
        'isFavorite': isFavorite,
      }),
    );
    return const LineSplitter()
        .convert(response.body)
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .where((line) => line.isNotEmpty)
        .toList();
  }

  /// Asks for this phone among the devices of the library, or changes something about it.
  Future<Map<String, dynamic>> device(String action, [Map<String, Object?> how = const {}]) async {
    final answer = await client.post(uri('/api/drime/device'), body: jsonEncode({...how, 'action': action}));
    expect(answer.statusCode, 200, reason: answer.body);
    return jsonDecode(answer.body) as Map<String, dynamic>;
  }

  File phoneFile(String name, List<int> data) => File('${directory.path}/$name')..writeAsBytesSync(data);

  List<int> bytes(int count, [int seed = 1]) {
    final random = Random(seed);
    return List.generate(count, (_) => random.nextInt(256));
  }

  group('sign-in', () {
    Future<http.Response> browser(Map<String, String> query) async {
      final request = http.Request('GET', uri('/oauth/callback').replace(queryParameters: query))
        ..followRedirects = false;
      return http.Response.fromStream(await IOClient().send(request));
    }

    test('through the page of Drime', () async {
      store.tokens = null;
      final url = Uri.parse(jsonDecode((await client.post(uri('/api/drime/sign-in'))).body)['url'] as String);
      expect(url.path, '/oauth/authorize');
      expect(url.queryParameters['redirect_uri'], uri('/oauth/callback').toString());
      expect(url.queryParameters['scope'], 'files.write folders.write sharing.write analytics.read workspaces.read');
      expect(url.queryParameters['code_challenge_method'], 'S256');
      drime.challenge = url.queryParameters['code_challenge'];

      expect((await browser({'state': 'wrong', 'code': 'good'})).statusCode, 400);
      final done = await browser({'state': url.queryParameters['state']!, 'code': 'good'});
      expect(done.statusCode, 302);
      expect(done.headers['location'], 'fotos://drime-connected');
      expect(done.body, isNot(contains('good')));

      final finished = await client.post(uri('/api/drime/sign-in/finish'));
      expect(jsonDecode(finished.body), {'accessToken': 'secret', 'isSame': false});
      expect(store.tokens?.access, drime.access);
      final me = await api.usersApi.getMyUser();
      expect(me?.name, 'Test');
      // all that signing in asks for
      expect((await UserApiRepository(api.usersApi).getMyUser())?.memoryEnabled, isTrue);
      expect((await api.authenticationApi.validateAccessToken())?.authStatus, true);
      expect((await api.serverInfoApi.getStorage())?.diskSizeRaw, 1 << 40);
    });

    test('a connection that is lost while the code is traded costs no new sign-in', () async {
      Future<http.Response> signIn(int drops) async {
        store.tokens = null;
        final url = Uri.parse(jsonDecode((await client.post(uri('/api/drime/sign-in'))).body)['url'] as String);
        drime.challenge = url.queryParameters['code_challenge'];
        drime.drops['/oauth/token'] = drops;
        await browser({'state': url.queryParameters['state']!, 'code': 'good'});
        return client.post(uri('/api/drime/sign-in/finish'));
      }

      expect((await signIn(2)).statusCode, 200);
      expect(store.tokens?.access, drime.access);
      expect(drime.asked('/oauth/token'), 3);

      expect((await signIn(3)).statusCode, 502);
      expect(drime.asked('/oauth/token'), 6);
    });

    test('declined', () async {
      final url = Uri.parse(jsonDecode((await client.post(uri('/api/drime/sign-in'))).body)['url'] as String);
      await browser({'state': url.queryParameters['state']!, 'error': 'access_denied'});
      final finished = await client.post(uri('/api/drime/sign-in/finish'));
      expect(finished.statusCode, 400);
      expect(jsonDecode(finished.body)['message'], contains('access token instead'));
    });

    test('one that is not used is given back, without ending the others', () async {
      Future<int> signIn() async {
        final url = Uri.parse(jsonDecode((await client.post(uri('/api/drime/sign-in'))).body)['url'] as String);
        drime.challenge = url.queryParameters['code_challenge'];
        await browser({'state': url.queryParameters['state']!, 'code': 'good'});
        final status = (await client.post(uri('/api/drime/sign-in/finish'))).statusCode;
        for (var i = 0; i < 50 && drime.givenBack.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        return status;
      }

      final before = store.tokens;
      drime.scope = 'files.write';
      expect(await signIn(), 403);
      expect(drime.givenBack, [drime.access]);

      drime
        ..scope = 'files.write folders.write'
        ..givenBack.clear()
        ..failures['users/me'] = [400];
      expect(await signIn(), isNot(200));
      expect(drime.givenBack, [drime.access]);
      expect(store.tokens, same(before));
      expect(drime.authorizationEnded, isFalse);
    });

    test('another account is refused and changes nothing, also with an access token', () async {
      final photo = drime.file('a.jpg', drime.folder('iPhone', drime.folder('Camera uploads')), [1]);
      await syncNow();
      await api.usersApi.getMyUser();
      await api.assetsApi.updateAsset(
        DrimeServer.assetId(photo.id),
        UpdateAssetDto(description: const Optional.present('At the lake')),
      );
      final before = store.tokens;
      drime.account = 8;
      final answer = await client.post(uri('/api/drime/token'), body: jsonEncode({'token': drime.access}));
      expect(answer.statusCode, DrimeOAuth.otherAccount);
      expect(jsonDecode(answer.body)['message'], contains('sign out of the old one first'));

      final url = Uri.parse(jsonDecode((await client.post(uri('/api/drime/sign-in'))).body)['url'] as String);
      drime.challenge = url.queryParameters['code_challenge'];
      final (access, refresh) = (drime.access, drime.refresh);
      await browser({'state': url.queryParameters['state']!, 'code': 'good'});
      expect((await client.post(uri('/api/drime/sign-in/finish'))).statusCode, DrimeOAuth.otherAccount);
      for (var i = 0; i < 50 && drime.givenBack.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // the new sign-in is given back, nobody else's is ended
      expect(drime.givenBack, [drime.access]);
      expect(drime.authorizationEnded, isFalse);
      expect(store.tokens, same(before));
      expect(server.library.notes.isEmpty, isFalse);
      expect(server.library.items, isNotEmpty);

      // the way to it is signing out first
      drime
        ..account = 7
        ..access = access
        ..refresh = refresh;
      await api.authenticationApi.logout();
      expect(utf8.decode(drime.named('fotos-android.json').single.data), contains('At the lake'));
      drime
        ..account = 8
        ..access = 'access-8';
      final after = await client.post(uri('/api/drime/token'), body: jsonEncode({'token': drime.access}));
      expect(jsonDecode(after.body), {'accessToken': 'secret', 'isSame': false});
      expect(server.library.notes.isEmpty, isTrue);
    });

    test('a library of an account that is no longer known is left alone', () async {
      drime.file('a.jpg', drime.folder('iPhone', drime.folder('Camera uploads')), [1]);
      await syncNow();
      await server.stop();
      File('${directory.path}/state.json').deleteSync();
      store.tokens = null;
      await startServer();
      final answer = await client.post(uri('/api/drime/token'), body: jsonEncode({'token': drime.access}));
      expect(answer.statusCode, DrimeOAuth.otherAccount);
      expect(store.tokens, isNull);
      expect(server.library.items, isNotEmpty);
    });

    test('the account page hears what Drime has, and nothing where that is not known', () async {
      Future<Map> account() async => jsonDecode((await client.post(uri('/api/drime/account'))).body) as Map;
      final folder = drime.folder('iPhone', drime.folder('Camera uploads'));
      drime.file('a.jpg', folder, [1, 2, 3]);
      drime.file('elsewhere.jpg', drime.folder('Holiday'), [1]);
      await syncNow();

      expect(await account(), {
        'isToken': false,
        'mayReadStorage': true,
        'used': 1024,
        'total': 1 << 40,
        'photoBytes': 3,
      });

      // a sign-in that may not ask for the storage
      store.tokens = DrimeTokens(
        access: drime.access,
        refresh: drime.refresh,
        expires: DateTime.now().add(const Duration(hours: 1)),
        scope: 'files.write folders.write',
      );
      await server.stop();
      await startServer();
      expect(await account(), {
        'isToken': false,
        'mayReadStorage': false,
        'used': null,
        'total': null,
        'photoBytes': 3,
      });
    });

    group('that Drime has ended', () {
      setUp(() async {
        final folder = drime.folder('iPhone', drime.folder('Camera uploads'));
        drime.file('a.jpg', folder, [1]);
        await syncNow();
        await client.post(uri('/api/drime/unlock'));
        await api.usersApi.getMyUser();
        expect(jsonDecode((await client.post(uri('/api/drime/state'))).body)['needsReconnect'], false);
        expect(jsonDecode((await client.post(uri('/api/drime/state/tell'))).body), {'tell': false});
        drime
          ..access = 'ended'
          ..authorizationEnded = true;
        await server.library.refresh(force: true).catchError((_) {});
      });

      test('signs nobody out: the library stays, and it is told once', () async {
        expect(store.tokens?.ended, isTrue);
        await server.stop();
        await startServer();
        expect(jsonDecode((await client.post(uri('/api/drime/state'))).body)['needsReconnect'], true);
        expect((await api.authenticationApi.validateAccessToken())?.authStatus, true);
        expect((await api.usersApi.getMyUser())?.name, 'Test');
        expect(server.library.items, hasLength(1));
        expect(jsonDecode((await client.post(uri('/api/drime/state/tell'))).body), {'tell': true});
        expect(jsonDecode((await client.post(uri('/api/drime/state/tell'))).body), {'tell': false});
      });

      test('closes the locked folder until the person signs in again', () async {
        Future<Map> status() async => jsonDecode((await client.get(uri('/api/auth/status'))).body) as Map;
        expect((await status())['isElevated'], false);
        await expectLater(
          api.authenticationApi.unlockAuthSession(SessionUnlockDto(pinCode: const Optional.present('123456'))),
          throwsA(isA<ApiException>()),
        );
        expect((await status())['isElevated'], false);
      });

      test('goes on with the same account as if nothing had happened', () async {
        drime
          ..access = 'access-new'
          ..authorizationEnded = false;
        final answer = await client.post(uri('/api/drime/token'), body: jsonEncode({'token': drime.access}));
        expect(jsonDecode(answer.body), {'accessToken': 'secret', 'isSame': true});
        expect(server.library.items, hasLength(1));
        final state = jsonDecode((await client.post(uri('/api/drime/state'))).body) as Map;
        expect(state['needsReconnect'], false);
        // what the app has is still right: it does not get all of it again
        expect(await syncNow(), isTrue);
        expect(await appAssets(), hasLength(1));
        expect((await client.post(uri('/api/drime/unlock'))).statusCode, 200);
      });

      test('gives an app that has nothing any more all of it', () async {
        await ctx.db.delete(ctx.db.remoteAssetEntity).go();
        drime
          ..access = 'access-new'
          ..authorizationEnded = false;
        final body = jsonEncode({'token': drime.access, 'isEmpty': true});
        expect((await client.post(uri('/api/drime/token'), body: body)).statusCode, 200);
        expect(await syncNow(), isTrue);
        expect(await appAssets(), hasLength(1));
      });
    });

    group('what Drime does not have yet', () {
      late FakeFile hidden;
      late FakeFile other;
      const locked = openapi.AssetVisibility.locked;

      Future<int> signIn(int account) async {
        drime
          ..account = account
          ..authorizationEnded = false
          ..access = 'access-new-$account';
        return (await client.post(uri('/api/drime/token'), body: jsonEncode({'token': drime.access}))).statusCode;
      }

      /// The sign-in has ended; then a photo is hidden and another gets a caption.
      setUp(() async {
        final folder = drime.folder('iPhone', drime.folder('Camera uploads'));
        hidden = drime.file('a.jpg', folder, [1]);
        other = drime.file('b.jpg', folder, [2]);
        await syncNow();
        await api.usersApi.getMyUser();
        drime
          ..access = 'ended'
          ..authorizationEnded = true;
        await api.assetsApi.updateAssets(
          AssetBulkUpdateDto(ids: [DrimeServer.assetId(hidden.id)], visibility: const Optional.present(locked)),
        );
        await api.assetsApi.updateAsset(
          DrimeServer.assetId(other.id),
          UpdateAssetDto(description: const Optional.present('At the lake')),
        );
        await server.library.share();
        expect(server.library.hasUnsent, isTrue);
        expect(drime.named('fotos-android.json'), isEmpty);
      });

      Future<void> isAllThere() async {
        expect(server.library.item(hidden.id)?.isHidden, isTrue);
        await syncNow();
        expect(await appAssets(), contains('b.jpg'));
        expect(utf8.decode(drime.named('fotos-android.json').single.data), contains('At the lake'));
        expect(utf8.decode(drime.named('drime-photos-hidden.json').single.data), contains('${hidden.id}'));
        expect(server.library.hasUnsent, isFalse);
      }

      test('stays and is sent with the next sign-in', () async {
        expect(await signIn(7), 200);
        await server.library.refresh();
        await isAllThere();
      });

      test('waits on the phone after signing out, also when the app was closed', () async {
        expect(jsonDecode((await client.post(uri('/api/drime/unsent'))).body), {'unsent': true});
        await api.authenticationApi.logout();
        expect(server.library.notes.isEmpty, isTrue);
        await server.stop();
        await startServer();
        expect(await signIn(7), 200);
        await server.library.refresh();
        await isAllThere();
        expect(File('${directory.path}/kept-7.json').existsSync(), isFalse);
        expect(jsonDecode((await client.post(uri('/api/drime/unsent'))).body), {'unsent': false});
      });

      test('somebody who was blocked stays blocked after signing out, and is so for no other account', () async {
        const person = (kind: HiddenKind.person, id: 9, name: 'Anna');
        await server.shared.hide([person], isHidden: true);
        expect(jsonDecode((await client.post(uri('/api/drime/unsent'))).body), {'unsent': true});
        await api.authenticationApi.logout();
        expect(await signIn(8), 200);
        await api.usersApi.getMyUser();
        expect(server.shared.hidden, isEmpty);
        await api.authenticationApi.logout();
        await server.stop();
        await startServer();
        expect(await signIn(7), 200);
        await api.usersApi.getMyUser();
        expect(server.shared.hidden.map((entry) => (entry.kind, entry.id)), [('person', 9)]);
        await server.shared.shareHidden();
        expect(server.shared.hasUnsent, isFalse);
        expect(drime.files.values.where((file) => file.name.startsWith('shared-hidden-')), hasLength(1));
        expect(directory.listSync().where((file) => file.path.contains('kept-shared')), isEmpty);
      });

      test('is never sent for another account, and is there when the right one is back', () async {
        await api.authenticationApi.logout();
        expect(await signIn(8), 200);
        await syncNow();
        expect(server.library.item(hidden.id)?.isHidden, isFalse);
        expect((server.library.hidden.isEmpty, server.library.notes.isEmpty), (true, true));
        for (final name in ['fotos-android.json', 'drime-photos-hidden.json']) {
          for (final file in drime.named(name)) {
            expect(utf8.decode(file.data), isNot(anyOf(contains('At the lake'), contains('${hidden.id}'))));
          }
        }
        await api.authenticationApi.logout();
        expect(await signIn(7), 200);
        await server.library.refresh();
        await isAllThere();
      });
    });

    test('with an access token, a wrong one changes nothing', () async {
      final before = store.tokens;
      final wrong = await client.post(uri('/api/drime/token'), body: jsonEncode({'token': 'nonsense'}));
      expect(wrong.statusCode, 403);
      expect(store.tokens, same(before));
      final right = await client.post(uri('/api/drime/token'), body: jsonEncode({'token': ' ${drime.access} '}));
      expect(jsonDecode(right.body), {'accessToken': 'secret', 'isSame': false});
      expect(store.tokens?.isPersonal, true);
    });

    test('signing out ends the access of this phone and signs out no other', () async {
      final access = drime.access;
      await api.authenticationApi.logout();
      expect(store.tokens, null);
      for (var i = 0; i < 50 && ending.tokens != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(drime.givenBack, [access]);
      expect(drime.authorizationEnded, isFalse);
      expect((await api.authenticationApi.validateAccessToken())?.authStatus, false);
    });

    test('Drime hears of a sign-out without a connection at the next start', () async {
      drime.failures['/oauth/revoke'] = [503];
      await api.authenticationApi.logout();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(store.tokens, null);
      expect(ending.tokens?.access, drime.access);
      expect(ending.tokens?.refresh, isEmpty);
      drime.givenBack.clear();
      await server.stop();
      await startServer();
      for (var i = 0; i < 50 && ending.tokens != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(ending.tokens, null);
      expect(drime.givenBack, [drime.access]);
      expect(drime.authorizationEnded, isFalse);
    });

    test('signing out leaves an access token the person made alone', () async {
      await client.post(uri('/api/drime/token'), body: jsonEncode({'token': drime.access}));
      drime.givenBack.clear();
      await api.authenticationApi.logout();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(drime.givenBack, isEmpty);
    });

    test('a slow sign-out does not take the next sign-in with it', () async {
      final photo = drime.file('a.jpg', drime.folder('iPhone', drime.folder('Camera uploads')), [1]);
      await syncNow();
      await client.post(uri('/api/drime/unlock'));
      // something to send while it signs out
      drime.delays['drive/file-entries'] = const Duration(milliseconds: 300);
      await api.assetsApi.updateAsset(
        DrimeServer.assetId(photo.id),
        UpdateAssetDto(description: const Optional.present('At the lake')),
      );
      final out = client.post(uri('/api/auth/logout'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final back = await client.post(uri('/api/drime/token'), body: jsonEncode({'token': drime.access}));
      expect(back.statusCode, 200);
      expect((await out).statusCode, 200);
      expect(store.tokens?.access, drime.access);
      final status = jsonDecode((await client.get(uri('/api/auth/status'))).body) as Map;
      expect((status['isElevated'], status['pinCode']), (false, false));
    });

    test('signing in again closes the locked folder', () async {
      await client.post(uri('/api/drime/unlock'));
      await api.usersApi.getMyUser();
      await client.post(uri('/api/drime/token'), body: jsonEncode({'token': drime.access}));
      final status = jsonDecode((await client.get(uri('/api/auth/status'))).body) as Map;
      expect((status['isElevated'], status['pinCode']), (false, false));
    });

    test('a token that ran out is renewed once for many calls', () async {
      final root = drime.folder('Camera uploads');
      for (var i = 0; i < 12; i++) {
        drime.file('$i.jpg', drime.folder('Album $i', root), [i]);
      }
      drime.access = 'something newer';
      await server.library.refresh(force: true);
      expect(drime.asked('/oauth/token'), 1);
      expect(server.library.items, hasLength(12));
    });
  });

  group('access', () {
    test('other apps on the phone get nothing without the secret', () async {
      for (final path in ['/api/users/me', '/api/server/config', '/api/assets/x/original']) {
        expect((await http.get(uri(path))).statusCode, 401, reason: path);
      }
      expect((await http.post(uri('/api/drime/backup'), body: '{}')).statusCode, 401);
      expect((await http.post(uri('/api/drime/sign-in'))).statusCode, 401);
      final guess = await http.get(uri('/api/users/me'), headers: {'cookie': 'immich_access_token=secreu'});
      expect(guess.statusCode, 401);
    });
  });

  // What each call means is tested with its feature. Here: the server inside the app answers every one of them.
  test('every call the app makes to its server is answered', () async {
    looker = FakeLooker();
    await server.stop();
    await startServer();
    final folder = drime.folder('iPhone', drime.folder('Camera uploads'));
    for (var i = 1; i <= 3; i++) {
      drime.file('$i.jpg', folder, [i]);
    }
    await syncNow();
    final ids = [for (final item in server.library.items) DrimeServer.assetId(item.entry.id)];

    await api.serverInfoApi.getServerVersion();
    await api.serverInfoApi.getServerFeatures();
    await api.serverInfoApi.getServerConfig();
    await api.serverInfoApi.getStorage();
    await api.authenticationApi.validateAccessToken();
    await api.authenticationApi.getAuthStatus();
    await api.usersApi.getMyUser();
    await api.usersApi.getMyPreferences();

    await api.syncApi.sendSyncAck(SyncAckSetDto(acks: const []));
    await api.syncApi.deleteSyncAck(SyncAckDeleteDto(types: const Optional.present([SyncEntityType.albumV1])));

    await api.assetsApi.getAssetInfo(ids[0]);
    await api.assetsApi.updateAsset(ids[0], UpdateAssetDto(isFavorite: const Optional.present(true)));
    await api.assetsApi.updateAssets(AssetBulkUpdateDto(ids: [ids[1]], isFavorite: const Optional.present(true)));
    await api.assetsApi.deleteAssets(AssetBulkDeleteDto(ids: [ids[2]]));
    await api.trashApi.restoreAssets(BulkIdsDto(ids: [ids[2]]));

    final stack = (await api.stacksApi.createStack(StackCreateDto(assetIds: ids.take(2).toList())))!;
    await api.stacksApi.deleteStacks(BulkIdsDto(ids: [stack.id]));

    final album = (await api.albumsApi.createAlbum(CreateAlbumDto(albumName: 'Lake')))!;
    await api.albumsApi.updateAlbumInfo(album.id, UpdateAlbumDto(albumName: const Optional.present('Sea')));
    await api.albumsApi.addAssetsToAlbum(album.id, BulkIdsDto(ids: [ids[0]]));
    await api.albumsApi.removeAssetFromAlbum(album.id, BulkIdsDto(ids: [ids[0]]));
    await api.albumsApi.deleteAlbum(album.id);

    await api.searchApi.searchAssets(MetadataSearchDto(isFavorite: const Optional.present(true)));
    await api.searchApi.searchSmart(SmartSearchDto(query: const Optional.present('a lake')));
    await api.searchApi.getSearchSuggestions(SearchSuggestionType.country);
    await api.viewApi.getUniqueOriginalPaths();
    await api.viewApi.getAssetsByOriginalPath('iPhone');

    // nobody has this number: the answer says so
    const nobody = '00000000-0000-4000-a000-000000000000';
    for (final call in [
      () => api.peopleApi.updatePerson(nobody, PersonUpdateDto(name: const Optional.present('Anna'))),
      () => api.peopleApi.mergePeople(MergePersonDto(ids: [nobody, nobody])),
    ]) {
      await expectLater(call(), throwsA(isA<ApiException>().having((error) => error.code, 'code', lessThan(500))));
    }

    await api.authenticationApi.lockAuthSession();
    await api.authenticationApi.logout();
  });

  group('library', () {
    late FakeFile root;
    late FakeFile iPhone;

    setUp(() {
      root = drime.folder('Camera uploads');
      iPhone = drime.folder('iPhone', root);
    });

    test('photos of all phones reach the app, with their time and content', () async {
      final taken = DateTime.utc(2024, 2, 3, 4, 5, 6);
      final photo = drime.file('IMG_1.HEIC', iPhone, [1], mime: 'image/heic', taken: taken);
      drime.file('clip.mp4', drime.folder('Paris', iPhone), [2], mime: 'video/mp4', taken: taken);
      drime.file('notes.txt', iPhone, [3], mime: 'text/plain');
      drime.file('elsewhere.jpg', drime.folder('Private'), [4]);
      drime.file('top.jpg', null, [5]);

      expect(await syncNow(), true);

      final assets = await appAssets();
      expect(assets.keys, unorderedEquals(['IMG_1.HEIC', 'clip.mp4']));
      final row = assets['IMG_1.HEIC'];
      expect(row.checksum, DrimeItem.toBase64(photo.sha));
      expect((row.createdAt as DateTime).toUtc(), taken);
      expect(row.type, AssetType.image);
      expect(assets['clip.mp4'].type, AssetType.video);
      expect(await ctx.db.select(ctx.db.authUserEntity).get(), hasLength(1));
      final exif = await ctx.db.select(ctx.db.remoteExifEntity).get();
      expect(exif, hasLength(2));
    });

    test('names in every script reach the app', () async {
      const names = ['तस्वीर 1.jpg', 'été 🎉.jpg', 'ਫੋਟੋ.jpg'];
      for (final (index, name) in names.indexed) {
        drime.file(name, iPhone, [index]);
      }
      expect(await syncNow(), true);
      expect((await appAssets()).keys, unorderedEquals(names));
    });

    test('the next sync brings only what changed', () async {
      final gone = drime.file('gone.jpg', iPhone, [1]);
      drime.file('stays.jpg', iPhone, [2]);
      await syncNow();
      final listed = drime.asked('GET drive/file-entries');

      await syncNow();
      expect(drime.asked('GET drive/file-entries'), listed, reason: 'a fresh list is not asked for again');

      drime.files.remove(gone.id);
      drime.file('new.jpg', iPhone, [1]);
      now = now.add(const Duration(hours: 1));
      await syncNow();
      expect((await appAssets()).keys, unorderedEquals(['stays.jpg', 'new.jpg']));

      final lines = await client.post(uri('/api/sync/stream'), body: '{"types":[]}');
      expect(lines.body, isNot(contains('AssetV2')));
    });

    test('a restarted app knows the library without asking Drime', () async {
      drime.file('a.jpg', iPhone, [1]);
      await syncNow();
      await server.stop();
      final asked = drime.asked('users/me') + drime.asked('hash/check');
      await startServer();
      expect(server.library.items, hasLength(1));
      drime.calls.clear();
      await syncNow();
      // the shared albums and what is hidden in them are looked for (two short lists each), the photos are not listed again
      expect(drime.asked('users/me') + drime.asked('hash/check'), 0, reason: '$asked');
      expect(drime.asked('GET drive/file-entries'), lessThan(6));
      expect(await appAssets(), hasLength(1));
    });

    test('signing in again with the same account finds what is new right away', () async {
      final old = drime.file('old.jpg', iPhone, [1]);
      await syncNow();
      await client.post(uri('/api/drime/token'), body: jsonEncode({'token': drime.access}));
      drime.files.remove(old.id);
      drime.file('new.jpg', iPhone, [2]);
      await syncNow();
      expect((await appAssets()).keys, ['new.jpg']);
    });

    test('photos hidden in the iPhone app are only in the locked folder', () async {
      final byEntry = drime.file('IMG_1.HEIC', iPhone, [1]);
      drime.file('IMG_1.MOV', iPhone, [11], mime: 'video/quicktime');
      final byHash = drime.file('IMG_2.HEIC', iPhone, [2]);
      final shownAgain = drime.file('IMG_3.HEIC', iPhone, [3]);
      drime.file(
        'drime-photos-hidden.json',
        root,
        utf8.encode(
          jsonEncode({
            'version': 2,
            'entries': [byEntry.id],
            'hashes': [byHash.sha],
            'marks': [
              {'e': byEntry.id, 'h': true, 't': 5.0},
              {'e': 99999, 's': byHash.sha, 'h': true, 't': 5.0},
              {'e': shownAgain.id, 'h': true, 't': 5.0},
              {'e': shownAgain.id, 'h': false, 't': 6.0},
            ],
          }),
        ),
        mime: 'application/json',
      );
      await syncNow();
      final assets = await appAssets();
      expect(assets['IMG_1.HEIC'].visibility, AssetVisibility.locked);
      expect(assets['IMG_1.MOV'].visibility, AssetVisibility.hidden);
      expect(assets['IMG_2.HEIC'].visibility, AssetVisibility.locked);
      expect(assets['IMG_3.HEIC'].visibility, AssetVisibility.timeline);
    });

    test('a photo hidden only by its content stays hidden when the list is written again', () async {
      final photo = drime.file('IMG_1.HEIC', iPhone, [1]);
      final other = drime.file('IMG_2.HEIC', iPhone, [2]);
      drime.file(
        'drime-photos-hidden.json',
        root,
        utf8.encode(
          jsonEncode({
            'version': 1,
            'entries': <int>[],
            'hashes': [photo.sha],
          }),
        ),
        mime: 'application/json',
      );
      await syncNow();
      expect((await appAssets())['IMG_1.HEIC'].visibility, AssetVisibility.locked);
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(
          ids: [DrimeServer.assetId(other.id)],
          visibility: const Optional.present(openapi.AssetVisibility.locked),
        ),
      );
      await server.library.share();
      final list = utf8.decode(drime.named('drime-photos-hidden.json').singleWhere((file) => !file.trashed).data);
      expect((jsonDecode(list) as Map)['hashes'], unorderedEquals([photo.sha, other.sha]));

      // another start, and another phone
      await server.stop();
      await startServer();
      await syncNow();
      expect((await appAssets())['IMG_1.HEIC'].visibility, AssetVisibility.locked);
      await server.library.clear();
      now = now.add(const Duration(hours: 1));
      await syncNow();
      expect((await appAssets())['IMG_1.HEIC'].visibility, AssetVisibility.locked);
    });

    test('a hidden list that cannot be read: what this phone knows counts, and the rest goes on', () async {
      Future<Object?> isBroken() async =>
          (jsonDecode((await client.post(uri('/api/drime/state'))).body) as Map)['hiddenBroken'];
      final hidden = drime.file('IMG_1.HEIC', iPhone, [1]);
      drime.file('IMG_2.HEIC', iPhone, [2]);
      final list = drime.file(
        'drime-photos-hidden.json',
        root,
        utf8.encode(
          jsonEncode({
            'version': 1,
            'entries': [hidden.id],
          }),
        ),
        mime: 'application/json',
      );
      await syncNow();
      expect((await appAssets())['IMG_1.HEIC'].visibility, AssetVisibility.locked);
      expect(await isBroken(), false);

      final broken = drime.file('drime-photos-hidden.json', root, utf8.encode('broken'), mime: 'application/json');
      list.trashed = true;
      drime.file('IMG_3.HEIC', iPhone, [3]);
      now = now.add(const Duration(hours: 1));
      await syncNow();
      final assets = await appAssets();
      expect(assets['IMG_1.HEIC'].visibility, AssetVisibility.locked);
      expect(assets['IMG_3.HEIC'].visibility, AssetVisibility.timeline);
      expect((broken.trashed, utf8.decode(broken.data)), (false, 'broken'));
    });

    test('nothing but a hidden list that cannot be read: the library shows, and the app says so', () async {
      drime.file('IMG_1.HEIC', iPhone, [1]);
      drime.file('drime-photos-hidden.json', root, utf8.encode('broken'), mime: 'application/json');
      await syncNow();
      expect(await appAssets(), hasLength(1));
      expect((jsonDecode((await client.post(uri('/api/drime/state'))).body) as Map)['hiddenBroken'], true);
    });

    test('a Live Photo is one item', () async {
      final taken = DateTime.utc(2025);
      drime.file('IMG_7.HEIC', iPhone, [1], taken: taken);
      final motion = drime.file('IMG_7.MOV', iPhone, [2], mime: 'video/quicktime', taken: taken);
      drime.file('IMG_8.MOV', iPhone, [3], mime: 'video/quicktime', taken: taken);
      await syncNow();
      final assets = await appAssets();
      expect(assets['IMG_7.HEIC'].livePhotoVideoId, DrimeServer.assetId(motion.id));
      expect(assets['IMG_7.MOV'].visibility, AssetVisibility.hidden);
      expect(assets['IMG_8.MOV'].visibility, AssetVisibility.timeline);
    });

    test('what the app could not store is sent again, and only that', () async {
      final first = drime.file('IMG_1.jpg', iPhone, [1]);
      drime.file('IMG_2.jpg', iPhone, [2]);
      await syncNow();

      /// What a sync sends about photos, as "type number", and confirms it but for [failing]
      Future<List<String>> stream({String? failing}) async {
        final response = await client.post(uri('/api/sync/stream'), body: jsonEncode({'types': <String>[]}));
        final lines = [
          for (final line in const LineSplitter().convert(response.body)) jsonDecode(line) as Map<String, dynamic>,
        ];
        await client.post(
          uri('/api/sync/ack'),
          body: jsonEncode({
            'acks': [?failing, lines.last['ack']],
          }),
        );
        return [
          for (final line in lines)
            if ('${line['type']}'.startsWith('Asset'))
              '${line['type']} ${(line['data'] as Map)['id'] ?? (line['data'] as Map)['assetId']}',
        ];
      }

      final id = DrimeServer.assetId(first.id);
      expect(await stream(), isEmpty);
      await stream(failing: 'Failed|$id');
      expect(await stream(), unorderedEquals(['AssetV2 $id', 'AssetExifV1 $id']));
      expect(await stream(), isEmpty);

      // also the news that one is gone
      drime.files.remove(first.id);
      await server.library.refresh(force: true);
      expect(await stream(failing: 'Failed|$id'), ['AssetDeleteV1 $id']);
      expect(await stream(), ['AssetDeleteV1 $id']);
      expect(await stream(), isEmpty);
    });

    test('Restore Originals takes a Live Photo as one, with its video', () async {
      final taken = DateTime.utc(2025);
      drime.file('IMG_7.HEIC', iPhone, [1], taken: taken);
      final motion = drime.file('IMG_7.MOV', iPhone, [2, 3], mime: 'video/quicktime', taken: taken);
      await syncNow();
      final reply = jsonDecode((await client.post(uri('/api/drime/originals'))).body) as Map;
      final item = (reply['items'] as List).single as Map;
      expect(item['name'], 'IMG_7.HEIC');
      expect(item['motion'], {
        'id': DrimeServer.assetId(motion.id),
        'name': 'IMG_7.MOV',
        'size': 2,
        'sha256': motion.sha,
      });
    });

    test('a video of any kind is the motion of a photo with its name and time, a long or later one is not', () async {
      final taken = DateTime.utc(2025);
      drime.file('IMG_7.HEIC', iPhone, [1], taken: taken);
      final motion = drime.file('IMG_7.mp4', drime.folder('Paris', iPhone), [2], mime: 'video/mp4', taken: taken);
      drime.file('IMG_8.HEIC', iPhone, [3], taken: taken);
      drime.file('IMG_8.MOV', iPhone, [4], mime: 'video/quicktime', taken: taken.add(const Duration(minutes: 3)));
      await syncNow();
      final assets = await appAssets();
      expect(assets['IMG_7.HEIC'].livePhotoVideoId, DrimeServer.assetId(motion.id));
      expect(assets['IMG_7.mp4'].visibility, AssetVisibility.hidden);
      expect(assets['IMG_8.HEIC'].livePhotoVideoId, isNull);
      expect(assets['IMG_8.MOV'].visibility, AssetVisibility.timeline);
    });

    test('files with the same content are one photo, those without a hash are all there', () async {
      drime.file('a.jpg', iPhone, [1]);
      drime.file('b.jpg', drime.folder('Other', root), [1]);
      drime.file('c.jpg', iPhone, [1], hashed: false);
      await syncNow();
      expect((await appAssets()).keys, unorderedEquals(['a.jpg', 'c.jpg']));
    });

    test('the same picture with another motion is another Live Photo', () async {
      final other = drime.folder('Other', root);
      final taken = DateTime.utc(2025);
      drime.file('IMG_1.HEIC', iPhone, [1], taken: taken);
      drime.file('IMG_1.MOV', iPhone, [2], mime: 'video/quicktime', taken: taken);
      drime.file('IMG_2.HEIC', other, [1], taken: taken);
      drime.file('IMG_2.MOV', other, [3], mime: 'video/quicktime', taken: taken);
      drime.file('IMG_3.HEIC', other, [1], taken: taken);
      drime.file('IMG_3.MOV', other, [2], mime: 'video/quicktime', taken: taken);
      await syncNow();
      final assets = await appAssets();
      expect([
        for (final MapEntry(:key, :value) in assets.entries)
          if (value.visibility == AssetVisibility.timeline) key,
      ], unorderedEquals(['IMG_1.HEIC', 'IMG_2.HEIC']));
    });

    test('several pages, a busy Drime and a slow one', () async {
      await server.stop();
      await startServer(heartbeat: const Duration(milliseconds: 20));
      drime.pageSize = 100;
      for (var i = 0; i < 730; i++) {
        drime.file('$i.jpg', iPhone, [i ~/ 256, i % 256]);
      }
      drime.failures['drive/file-entries'] = [429, 503];
      drime.delays['drive/file-entries'] = const Duration(milliseconds: 60);
      await syncNow();
      expect(await appAssets(), hasLength(730));
    });

    test('Drime out of reach: the app keeps what it has', () async {
      drime.file('a.jpg', iPhone, [1]);
      await syncNow();
      now = now.add(const Duration(hours: 1));
      drime.failures['drive/file-entries'] = List.filled(50, 503, growable: true);
      await expectLater(syncNow(), throwsA(anything));
      expect(await appAssets(), hasLength(1));
    });

    test('pictures: small from Drime, large and videos from the original, parts of a video', () async {
      final photo = drime.file('a.jpg', iPhone, bytes(5000), pictured: true);
      final plain = drime.file('b.png', iPhone, [7, 8], mime: 'image/png');
      final video = drime.file('c.mp4', iPhone, bytes(9000, 2), mime: 'video/mp4');
      await syncNow();
      Future<http.Response> get(FakeFile file, String what, [Map<String, String>? headers]) =>
          client.get(uri('/api/assets/${DrimeServer.assetId(file.id)}/$what'), headers: headers);

      final small = await get(photo, 'thumbnail?size=thumbnail&edited=true');
      expect(small.body, 'small a.jpg');
      expect(small.headers['content-type'], 'image/webp');
      expect((await get(photo, 'thumbnail?size=preview&edited=true')).bodyBytes, photo.data);
      expect((await get(plain, 'thumbnail?size=thumbnail')).bodyBytes, plain.data);
      expect((await get(photo, 'original?edited=true')).bodyBytes, photo.data);
      expect((await get(video, 'thumbnail?size=thumbnail')).statusCode, 404);

      final part = await get(video, 'video/playback?', {'range': 'bytes=1000-1999'});
      expect(part.statusCode, 206);
      expect(part.headers['content-range'], 'bytes 1000-1999/9000');
      expect(part.headers['content-type'], 'video/mp4');
      expect(part.bodyBytes, video.data.sublist(1000, 2000));
    });

    test('the address of a small picture that ran out is renewed', () async {
      final photo = drime.file('a.jpg', iPhone, [1], pictured: true);
      await syncNow();
      photo.pictureVersion = 2;
      final small = await client.get(uri('/api/assets/${DrimeServer.assetId(photo.id)}/thumbnail?size=thumbnail'));
      expect(small.body, 'small a.jpg');
    });

    test('small pictures kept for offline are shown without Drime, until they are removed', () async {
      shrink = (original, path, edge) async {
        await File(path).writeAsString('shrunk to $edge');
        return true;
      };
      final photo = drime.file('a.jpg', iPhone, [1], pictured: true);
      final plain = drime.file('b.png', iPhone, [7, 8], mime: 'image/png');
      await syncNow();
      final ids = [
        for (final file in [photo, plain]) DrimeServer.assetId(file.id),
      ];
      Future<Map<String, dynamic>> offline(Map<String, Object> what) async {
        final reply = await client.post(uri('/api/drime/offline'), body: jsonEncode({'ids': ids, ...what}));
        return jsonDecode(reply.body) as Map<String, dynamic>;
      }

      expect((await offline({}))['ids'], isEmpty);
      final kept = await offline({'keep': true});
      expect(kept['ids'], ids);
      expect(kept['bytes'], 'small a.jpg'.length + 'shrunk to 320'.length);

      drime.failures['thumbs/${photo.id}/1'] = [503];
      final before = (drime.calls.length, drime.downloads);
      Future<String> small(FakeFile file) async =>
          (await client.get(uri('/api/assets/${DrimeServer.assetId(file.id)}/thumbnail?size=thumbnail'))).body;
      expect(await small(photo), 'small a.jpg');
      expect(await small(plain), 'shrunk to 320');
      expect((drime.calls.length, drime.downloads), before);

      final cleared = await offline({'clear': true});
      expect(cleared, {'ids': <Object>[], 'bytes': 0});
    });
  });

  group('what the person changes', () {
    late FakeFile root;
    late FakeFile iPhone;

    setUp(() {
      root = drime.folder('Camera uploads');
      iPhone = drime.folder('iPhone', root);
    });

    String id(FakeFile file) => DrimeServer.assetId(file.id);
    Map<String, dynamic> kept(String name) =>
        jsonDecode(utf8.decode(drime.named(name).singleWhere((file) => !file.trashed).data)) as Map<String, dynamic>;
    Future<int> call(String method, String path, [Object? body]) async {
      final request = http.Request(method, uri('/api$path'));
      if (body != null) {
        request.body = jsonEncode(body);
      }
      return (await client.send(request)).statusCode;
    }

    Future<void> unlock() async {
      await client.post(uri('/api/drime/unlock'));
    }

    test('hiding a Live Photo writes the list the iPhone app reads', () async {
      final photo = drime.file('IMG_1.HEIC', iPhone, [1]);
      final motion = drime.file('IMG_1.MOV', iPhone, [2], mime: 'video/quicktime');
      final other = drime.file('IMG_2.HEIC', iPhone, [3]);
      await syncNow();
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(ids: [id(photo)], visibility: const Optional.present(openapi.AssetVisibility.locked)),
      );
      await server.library.share();
      final list = kept('drime-photos-hidden.json');
      expect(list['version'], 2);
      expect(list['entries'], [photo.id, motion.id]);
      expect(list['hashes'], unorderedEquals([photo.sha, motion.sha]));
      final mark = (list['marks'] as List).first as Map;
      expect(mark, {'e': photo.id, 's': photo.sha, 'h': true, 't': now.millisecondsSinceEpoch / 1000});

      await syncNow();
      expect((await appAssets())['IMG_1.HEIC'].visibility, AssetVisibility.locked);
      expect((await appAssets())['IMG_2.HEIC'].visibility, AssetVisibility.timeline);

      // closed: neither the pictures nor a change are to be had
      expect(await call('GET', '/assets/${id(photo)}/original'), 401);
      expect(await call('GET', '/assets/${id(motion)}/original'), 401);
      expect(await call('GET', '/assets/${id(other)}/original'), 200);
      expect(
        await call('PATCH', '/assets', {
          'ids': [id(photo)],
          'visibility': 'timeline',
        }),
        401,
      );
      expect(
        await call('DELETE', '/assets', {
          'ids': [id(photo)],
        }),
        401,
      );

      await unlock();
      expect(await call('GET', '/assets/${id(photo)}/original'), 200);
      expect(
        await call('PATCH', '/assets', {
          'ids': [id(photo)],
          'visibility': 'timeline',
        }),
        204,
      );
      await server.library.share();
      expect(kept('drime-photos-hidden.json')['entries'], isEmpty);
      expect(drime.named('drime-photos-hidden.json').where((file) => !file.trashed), hasLength(1));
      await api.authenticationApi.lockAuthSession();
      expect((await api.authenticationApi.getAuthStatus())!.isElevated, false);
    });

    test('the later change of two phones counts, and none is lost', () async {
      final a = drime.file('a.jpg', iPhone, [1]);
      final b = drime.file('b.jpg', iPhone, [2]);
      await syncNow();
      await call('PATCH', '/assets', {
        'ids': [id(a)],
        'visibility': 'locked',
      });
      final later = now.millisecondsSinceEpoch / 1000 + 60;
      drime.file(
        'drime-photos-hidden.json',
        root,
        utf8.encode(
          jsonEncode({
            'version': 2,
            'entries': [b.id],
            'hashes': [b.sha],
            'marks': [
              {'e': a.id, 's': a.sha, 'h': false, 't': later},
              {'e': b.id, 's': b.sha, 'h': true, 't': later},
            ],
          }),
        ),
        mime: 'application/json',
      );
      await server.library.share();
      await syncNow();
      expect((await appAssets())['a.jpg'].visibility, AssetVisibility.timeline);
      expect((await appAssets())['b.jpg'].visibility, AssetVisibility.locked);
      expect(kept('drime-photos-hidden.json')['entries'], [b.id]);
    });

    test('nothing about a hidden photo is told while the folder is closed', () async {
      final photo = drime.file('a.jpg', iPhone, [1]);
      await syncNow();
      final hide = {
        'ids': [id(photo)],
        'visibility': 'locked',
      };
      expect(await call('PUT', '/assets', hide), 204);
      expect(await call('GET', '/assets/${id(photo)}'), 401);
      await unlock();
      expect(await call('GET', '/assets/${id(photo)}'), 200);
      await api.authenticationApi.lockAuthSession();
      expect(await call('GET', '/assets/${id(photo)}'), 401);
    });

    test('a photo can be hidden before Drime has it: it arrives there hidden', () async {
      final before = drime.file('a.jpg', iPhone, [1]);
      await syncNow();
      Future<int> mark(bool isHidden) => call('POST', '/drime/hide', {
        'checksums': [
          DrimeItem.toBase64(sha256.convert([7]).toString()),
        ],
        'hidden': isHidden,
      });
      expect(await mark(true), 200);
      final photo = drime.file('b.jpg', iPhone, [7]);
      now = now.add(const Duration(hours: 1));
      await syncNow();
      expect((await appAssets())['b.jpg'].visibility, AssetVisibility.locked);
      expect((await appAssets())['a.jpg'].visibility, AssetVisibility.timeline);
      expect(await call('GET', '/assets/${id(photo)}/original'), 401);
      expect(await call('GET', '/assets/${id(before)}/original'), 200);
      expect(kept('drime-photos-hidden.json')['hashes'], [photo.sha]);

      expect(await mark(false), 401, reason: 'only with the folder open');
      await unlock();
      expect(await mark(false), 200);
      await syncNow();
      expect((await appAssets())['b.jpg'].visibility, AssetVisibility.timeline);
    });

    test('hidden photos can be looked at without a connection, and their pictures go with them', () async {
      final photo = drime.file('a.jpg', iPhone, bytes(5000));
      await syncNow();
      await unlock();
      await call('PATCH', '/assets', {
        'ids': [id(photo)],
        'visibility': 'locked',
      });
      final folder = Directory('${directory.path}/hidden-pictures');
      Future<void> keep() async {
        final picture = File('${directory.path}/new.jpg')..writeAsBytesSync([1, 2, 3]);
        expect(await call('POST', '/drime/hidden-picture', {'id': id(photo), 'path': picture.path}), 200);
        expect(picture.existsSync(), false);
        expect(folder.listSync(), hasLength(1));
      }

      await keep();
      Future<http.Response> look() => client.get(uri('/api/assets/${id(photo)}/thumbnail?size=preview'));
      expect((await look()).bodyBytes, hasLength(5000));
      final site = drime.site;
      await drime.stop();
      expect((await look()).bodyBytes, [1, 2, 3], reason: '$site is gone');
      await api.authenticationApi.lockAuthSession();
      expect((await look()).statusCode, 401);
    });

    test('the kept picture of a hidden photo goes when it is shown again, and at the sign-out', () async {
      final photo = drime.file('a.jpg', iPhone, [1]);
      await syncNow();
      await unlock();
      Future<void> show(String visibility) => call('PATCH', '/assets', {
        'ids': [id(photo)],
        'visibility': visibility,
      });
      final folder = Directory('${directory.path}/hidden-pictures');
      Future<void> keep() async {
        final picture = File('${directory.path}/new.jpg')..writeAsBytesSync([1]);
        await call('POST', '/drime/hidden-picture', {'id': id(photo), 'path': picture.path});
      }

      await show('locked');
      await keep();
      await syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(folder.listSync(), hasLength(1));
      await show('timeline');
      await syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(folder.listSync(), isEmpty);

      await show('locked');
      await keep();
      await api.authenticationApi.logout();
      expect(folder.existsSync(), false);
    });

    test('the PIN of an earlier version: wrong ones make the next wait, also after a new start', () async {
      Future<int> attempt(String pin) => call('POST', '/auth/session/unlock', {'pinCode': pin});
      final state = File('${directory.path}/state.json');
      Future<void> restart([void Function(Map<String, dynamic> state)? change]) async {
        await server.stop();
        if (change != null) {
          final json = jsonDecode(await state.readAsString()) as Map<String, dynamic>;
          change(json);
          await state.writeAsString(jsonEncode(json));
        }
        await startServer();
      }

      await syncNow();
      var hash = utf8.encode('salt123456');
      for (var i = 0; i < 20000; i++) {
        hash = Uint8List.fromList(sha256.convert(hash).bytes);
      }
      await restart((state) => state['pin'] = 'salt:${base64Encode(hash)}');
      expect((await api.authenticationApi.getAuthStatus())!.pinCode, true);
      for (var i = 0; i < 5; i++) {
        expect(await attempt('000000'), 400);
      }
      expect(await attempt('123456'), 429);
      await restart();
      expect(await attempt('123456'), 429);

      // the wait is over, and the next wrong one has to wait twice as long
      await restart((state) => state['pinAgain'] = '2020-01-01T00:00:00.000');
      expect(await attempt('000000'), 400);
      final again = DateTime.parse((jsonDecode(await state.readAsString()) as Map)['pinAgain'] as String);
      expect(again.difference(DateTime.now()).inSeconds, inInclusiveRange(45, 60));

      await restart((state) => state['pinAgain'] = null);
      expect(await attempt('123456'), 204);
      expect((await api.authenticationApi.getAuthStatus())!.isElevated, true);
    });

    test('favourites, captions, dates and places come back on a new phone', () async {
      final photo = drime.file('a.jpg', iPhone, [1], taken: DateTime.utc(2024, 5, 5, 10));
      await syncNow();
      await api.assetsApi.updateAsset(
        id(photo),
        UpdateAssetDto(isFavorite: const Optional.present(true), description: const Optional.present('At the lake')),
      );
      await call('PATCH', '/assets', {
        'ids': [id(photo)],
        'dateTimeOriginal': '2023-01-02T03:04:05.000+05:30',
        'latitude': 1.5,
        'longitude': 2.5,
      });
      await server.library.share();

      // another phone, or this one after a new installation
      await server.stop();
      for (final name in ['library.json', 'kept.json', 'state.json']) {
        File('${directory.path}/$name').deleteSync();
      }
      await startServer();
      await syncNow();
      final row = (await appAssets())['a.jpg'];
      expect(row.isFavorite, true);
      expect((row.createdAt as DateTime).toUtc(), DateTime.utc(2023, 1, 1, 21, 34, 5));
      expect(row.localDateTime, isNot(null));
      final exif = await ctx.db.select(ctx.db.remoteExifEntity).getSingle();
      expect(exif.description, 'At the lake');
      expect((exif.latitude, exif.longitude), (1.5, 2.5));
    });

    test('a photo that left the phone stays when its file is moved in Drime', () async {
      final elsewhere = drime.folder('My own order');
      final photo = drime.file('a.jpg', iPhone, [1], taken: DateTime.utc(2024, 5, 5));
      final second = drime.file('b.jpg', iPhone, [2], taken: DateTime.utc(2024, 5, 6));
      final hidden = drime.file('c.jpg', iPhone, [3], taken: DateTime.utc(2024, 5, 7));
      final deleted = drime.file('d.jpg', iPhone, [4], taken: DateTime.utc(2024, 5, 8));
      final other = drime.file('e.jpg', iPhone, [5], taken: DateTime.utc(2024, 5, 9));
      final gone = drime.file('f.jpg', iPhone, [6], taken: DateTime.utc(2024, 5, 9));
      final all = [photo, second, hidden, deleted, other, gone];
      Future<List<dynamic>> freed([Map<String, Object?> body = const {}]) async =>
          (jsonDecode((await client.post(uri('/api/drime/freed'), body: jsonEncode(body))).body) as Map)['lost']
              as List;
      await syncNow();
      expect(
        await freed({
          'ids': [
            for (final file in all)
              if (file != other) id(file),
          ],
        }),
        isEmpty,
      );
      await call('PATCH', '/assets', {
        'ids': [id(hidden)],
        'visibility': 'locked',
      });

      for (final file in all) {
        file.parent = elsewhere.id;
      }
      deleted.trashed = true;
      drime.files.remove(gone.id);
      now = now.add(const Duration(hours: 1));
      await syncNow();
      final rows = await appAssets();
      Set<String> shown(Map<String, dynamic> rows) => {
        for (final MapEntry(:key, :value) in rows.entries)
          if (value.deletedAt == null && value.visibility == AssetVisibility.timeline) key,
      };
      expect(shown(rows), {'a.jpg', 'b.jpg'});
      expect(rows['c.jpg'].visibility, AssetVisibility.locked);
      expect(rows['d.jpg'].deletedAt, isNotNull);
      expect(await freed(), [id(gone)]);
      final original = await call('GET', '/assets/${id(photo)}/original');
      expect(original, 200);

      // what was in the trash and is erased there, nobody misses
      drime.files.remove(deleted.id);
      now = now.add(const Duration(hours: 1));
      await syncNow();
      expect(await freed(), [id(gone)]);
      expect(await freed({'isSeen': true}), isEmpty);

      // the next start knows it without being told, and signing out forgets it
      await server.library.close();
      await server.stop();
      await startServer();
      now = now.add(const Duration(hours: 1));
      await syncNow();
      expect(shown(await appAssets()), {'a.jpg', 'b.jpg'});
      await server.library.clear();
      await syncNow();
      expect(shown(await appAssets()), isEmpty);
      expect(await freed(), isEmpty);

      // told anew, it looks at once
      expect(
        await freed({
          'ids': [id(photo), id(gone)],
        }),
        isEmpty,
      );
      await syncNow();
      expect(shown(await appAssets()), {'a.jpg'});
    });

    test('Drime can’t be asked for a moved file: nothing leaves the library', () async {
      final photo = drime.file('a.jpg', iPhone, [1], taken: DateTime.utc(2024, 5, 5));
      await syncNow();
      await server.library.setFreed({photo.id});
      photo.parent = drime.folder('Elsewhere').id;
      drime.failures['file-entries/${photo.id}/model'] = List.filled(9, 400, growable: true);
      now = now.add(const Duration(hours: 1));
      await expectLater(syncNow(), throwsA(anything));
      expect((await appAssets())['a.jpg'].deletedAt, isNull);
      expect(server.library.lost, isEmpty);
      drime.failures.clear();
      await syncNow();
      expect((await appAssets())['a.jpg'].deletedAt, isNull);
    });

    test('the date of the phone counts, also for a freed photo, until the person corrects it', () async {
      final undated = drime.file('chat.jpg', iPhone, [1]);
      final zone = drime.file('IMG_1.HEIC', iPhone, [2], taken: DateTime.utc(2024, 7, 1, 18, 30));
      final same = drime.file('IMG_2.HEIC', iPhone, [3], taken: DateTime.utc(2024, 7, 1, 18, 30, 5, 250));
      phoneDates = {
        DrimeItem.toBase64(undated.sha): DateTime.utc(2023, 5, 6, 7),
        DrimeItem.toBase64(zone.sha): DateTime.utc(2024, 7, 1, 13),
        DrimeItem.toBase64(same.sha): DateTime.utc(2024, 7, 1, 18, 30, 5),
      };
      addTearDown(() => phoneDates = {});
      await syncNow();
      Future<DateTime> taken(String name) async => ((await appAssets())[name].createdAt as DateTime).toUtc();
      expect(await taken('chat.jpg'), DateTime.utc(2023, 5, 6, 7));
      expect(await taken('IMG_1.HEIC'), DateTime.utc(2024, 7, 1, 13));
      expect(await taken('IMG_2.HEIC'), DateTime.utc(2024, 7, 1, 18, 30, 5, 250));

      await call('PATCH', '/assets', {
        'ids': [id(undated)],
        'dateTimeOriginal': '2020-01-02T03:04:05.000Z',
      });
      await syncNow();
      expect(await taken('chat.jpg'), DateTime.utc(2020, 1, 2, 3, 4, 5));
    });

    test('another form of a photo of this phone is no second photo', () async {
      final taken = DateTime.utc(2024, 7, 1, 13);
      final other = drime.folder('Google Photos', root);
      final photo = drime.file('IMG_1.HEIC', iPhone, [1], taken: taken);
      final form = drime.file('IMG_E1 (1).JPG', other, [2], taken: taken.add(const Duration(hours: 2)));
      drime.file('IMG_1.JPG', other, [3], taken: taken.add(const Duration(minutes: 5)));
      final second = drime.file('IMG_1 (2).HEIC', iPhone, [5], taken: taken);
      await syncNow();
      expect(await appAssets(), hasLength(4), reason: 'photos of nobody here are left alone');

      phoneDates = {DrimeItem.toBase64(photo.sha): taken, DrimeItem.toBase64(second.sha): taken};
      addTearDown(() => phoneDates = {});
      await syncNow();
      expect(
        (await appAssets()).keys,
        unorderedEquals(['IMG_1.HEIC', 'IMG_1 (2).HEIC', 'IMG_1.JPG']),
        reason: 'what was taken at another time and both files of the phone stay',
      );

      await api.assetsApi.deleteAssets(AssetBulkDeleteDto(ids: [id(photo)]));
      expect((photo.trashed, form.trashed, second.trashed), (true, true, false));
      phoneDates.remove(DrimeItem.toBase64(photo.sha));
      await syncNow();
      await api.trashApi.restoreAssets(BulkIdsDto(ids: [id(photo)]));
      expect((photo.trashed, form.trashed), (false, false));
    });

    test('several photos keep their distance and their time zone when their dates move', () async {
      final first = DateTime.utc(2024, 5, 5, 10, 0, 7);
      final photos = [
        for (final (index, after) in const [Duration.zero, Duration(minutes: 3), Duration(days: 2)].indexed)
          drime.file('$index.jpg', iPhone, [index], taken: first.add(after)),
      ];
      await syncNow();
      // (the last one got another date and zone before)
      await call('PATCH', '/assets', {
        'ids': [id(photos.last)],
        'dateTimeOriginal': '2024-05-07T15:30:07.000+05:30',
      });
      await call('PATCH', '/assets', {
        'ids': [for (final photo in photos) id(photo)],
        'dateTimeRelative': -90,
      });
      await syncNow();
      final rows = await appAssets();
      final moved = [for (var i = 0; i < 3; i++) (rows['$i.jpg'].createdAt as DateTime).toUtc()];
      expect(moved.first, first.subtract(const Duration(minutes: 90)));
      expect(moved[1].difference(moved[0]), const Duration(minutes: 3));
      expect(moved[2].difference(moved[0]), const Duration(days: 2));
      expect(rows['2.jpg'].localDateTime, DateTime.utc(2024, 5, 7, 14, 0, 7));
      final exif = {for (final row in await ctx.db.select(ctx.db.remoteExifEntity).get()) row.assetId: row};
      expect(exif[id(photos.last)]!.timeZone, 'UTC+05:30');
    });

    test('sending twice at once leaves one list', () async {
      final photo = drime.file('a.jpg', iPhone, [1]);
      await syncNow();
      for (final isFavorite in [true, false]) {
        await call('PATCH', '/assets', {
          'ids': [id(photo)],
          'isFavorite': isFavorite,
        });
        final library = server.library;
        await Future.wait([library.share(), library.share(), library.refresh(force: true)]);
        expect(drime.named('fotos-android.json').where((file) => !file.trashed), hasLength(1));
      }
    });

    test('changes made without Drime are sent when it is back', () async {
      final photo = drime.file('a.jpg', iPhone, [1]);
      await syncNow();
      drime.failures['drive/file-entries'] = List.filled(5, 503, growable: true);
      await call('PATCH', '/assets', {
        'ids': [id(photo)],
        'isFavorite': true,
      });
      await server.library.share();
      expect(drime.named('fotos-android.json'), isEmpty);
      await server.stop();
      await startServer();
      await server.library.refresh(force: true);
      expect((kept('fotos-android.json')['photos'] as Map).keys, ['${photo.id}']);
    });

    test('albums: made, filled, renamed, emptied, deleted', () async {
      final photos = [
        for (var i = 0; i < 3; i++) drime.file('$i.jpg', iPhone, [i], taken: DateTime.utc(2024, 1, 1 + i)),
      ];
      await syncNow();
      final album = (await api.albumsApi.createAlbum(
        CreateAlbumDto(albumName: 'Lake', assetIds: Optional.present([id(photos[0]), id(photos[1])])),
      ))!;
      expect(album.assetCount, 2);
      expect(album.albumThumbnailAssetId, id(photos[1]));
      final added = (await api.albumsApi.addAssetsToAlbum(album.id, BulkIdsDto(ids: [id(photos[1]), id(photos[2])])))!;
      expect(added.map((answer) => answer.success), [false, true]);
      await syncNow();
      expect(await ctx.db.select(ctx.db.remoteAlbumEntity).get(), hasLength(1));
      expect(await ctx.db.select(ctx.db.remoteAlbumAssetEntity).get(), hasLength(3));

      await api.albumsApi.updateAlbumInfo(album.id, UpdateAlbumDto(albumName: const Optional.present('Sea')));
      await api.albumsApi.removeAssetFromAlbum(album.id, BulkIdsDto(ids: [id(photos[0])]));
      await call('PATCH', '/assets', {
        'ids': [id(photos[1])],
        'visibility': 'locked',
      });
      await syncNow();
      expect((await ctx.db.select(ctx.db.remoteAlbumEntity).getSingle()).name, 'Sea');
      final left = await ctx.db.select(ctx.db.remoteAlbumAssetEntity).get();
      expect(left.map((row) => row.assetId), [id(photos[2])], reason: 'a hidden photo is in no album');

      await api.albumsApi.deleteAlbum(album.id);
      await syncNow();
      expect(await ctx.db.select(ctx.db.remoteAlbumEntity).get(), isEmpty);
      expect(await ctx.db.select(ctx.db.remoteAlbumAssetEntity).get(), isEmpty);
      expect(await appAssets(), hasLength(3));
    });

    test('a photo that was sent again stays in its album, with its caption', () async {
      final photo = drime.file('a.jpg', iPhone, [1, 2]);
      final other = drime.file('b.jpg', iPhone, [3]);
      await syncNow();
      final album = (await api.albumsApi.createAlbum(
        CreateAlbumDto(albumName: 'Lake', assetIds: Optional.present([id(photo), id(other)])),
      ))!;
      await api.assetsApi.updateAsset(id(photo), UpdateAssetDto(description: const Optional.present('Boat')));
      await syncNow();

      drime.files.remove(photo.id);
      final again = drime.file('a.jpg', iPhone, [1, 2]);
      now = now.add(const Duration(hours: 1));
      await syncNow();
      Future<List<String>> members() async =>
          (await ctx.db.select(ctx.db.remoteAlbumAssetEntity).get()).map((row) => row.assetId).toList();
      expect(await members(), unorderedEquals([id(again), id(other)]));
      expect((await api.assetsApi.getAssetInfo(id(again)))!.exifInfo.orElse(null)?.description.orElse(null), 'Boat');

      // taken out under the new number, it does not come back under the old one
      await api.albumsApi.removeAssetFromAlbum(album.id, BulkIdsDto(ids: [id(again)]));
      await syncNow();
      expect(await members(), [id(other)]);
    });

    test('a photo that is in Drime twice is hidden, deleted and restored as one', () async {
      final photo = drime.file('a.jpg', iPhone, [1, 2]);
      final copy = drime.file('a.jpg', drime.folder('Other', root), [1, 2]);
      await syncNow();
      expect(await appAssets(), hasLength(1));

      await call('PATCH', '/assets', {
        'ids': [id(photo)],
        'visibility': 'locked',
      });
      await syncNow();
      expect((await appAssets()).values.single.visibility, AssetVisibility.locked);
      await unlock();
      await call('PATCH', '/assets', {
        'ids': [id(photo)],
        'visibility': 'timeline',
      });
      await syncNow();
      expect((await appAssets()).values.single.visibility, AssetVisibility.timeline);

      await api.assetsApi.deleteAssets(AssetBulkDeleteDto(ids: [id(photo)]));
      expect((photo.trashed, copy.trashed), (true, true));
      await syncNow();
      await api.trashApi.restoreAssets(BulkIdsDto(ids: [id(photo)]));
      expect((photo.trashed, copy.trashed), (false, false));
    });

    test('notes of an iPhone: a second copy, whole seconds and a caption that was taken away', () async {
      final a = drime.file('a.jpg', iPhone, [1]);
      final b = drime.file('b.jpg', iPhone, [2]);
      void notes(String name, Map<String, Object?> photos, {int version = 1}) => drime.file(
        name,
        root,
        utf8.encode(jsonEncode({'version': version, 'photos': photos, 'albums': <String, Object?>{}})),
        mime: 'application/json',
      );
      notes('fotos-android.json', {
        '${a.id}': {
          'hash': a.sha,
          'description': ['At the lake', 1798650000.5],
        },
      });
      notes('fotos-android (1).json', {
        '${a.id}': {
          'hash': a.sha,
          'description': [null, 1798650001],
        },
        '${b.id}': {
          'hash': b.sha,
          'favorite': [true, 1798650000],
        },
      });
      await syncNow();
      expect((await api.assetsApi.getAssetInfo(id(a)))!.exifInfo.orElse(null)?.description.orElse(null) ?? '', '');
      expect((await appAssets())['b.jpg'].isFavorite, true);
      final left = drime.files.values.where((file) => file.name.startsWith('fotos-android') && !file.trashed);
      expect(left.map((file) => file.name), ['fotos-android.json'], reason: 'the two became one');

      // a later version of the format is read and left alone
      left.single.trashed = true;
      notes('fotos-android.json', {
        '${b.id}': {
          'hash': b.sha,
          'favorite': [false, 1798650002],
        },
      }, version: 2);
      now = now.add(const Duration(hours: 1));
      await syncNow();
      expect((await appAssets())['b.jpg'].isFavorite, false);
      await api.assetsApi.updateAsset(id(a), UpdateAssetDto(isFavorite: const Optional.present(true)));
      await server.library.share();
      expect(kept('fotos-android.json')['version'], 2);
    });

    test('a stack is one photo', () async {
      final photos = [
        for (var i = 0; i < 3; i++) drime.file('$i.jpg', iPhone, [i]),
      ];
      await syncNow();
      final stack = (await api.stacksApi.createStack(StackCreateDto(assetIds: photos.map(id).toList())))!;
      expect(stack.primaryAssetId, id(photos.first));
      await syncNow();
      expect((await ctx.db.select(ctx.db.stackEntity).getSingle()).primaryAssetId, id(photos.first));
      expect((await appAssets()).values.map((row) => row.stackId), everyElement(stack.id));
      await api.stacksApi.deleteStacks(BulkIdsDto(ids: [stack.id]));
      await syncNow();
      expect(await ctx.db.select(ctx.db.stackEntity).get(), isEmpty);
      expect((await appAssets()).values.map((row) => row.stackId), everyElement(null));
    });

    test('a hidden photo is not in its stack until it is back', () async {
      final photos = [
        for (var i = 0; i < 3; i++) drime.file('$i.jpg', iPhone, [i]),
      ];
      await syncNow();
      final stack = (await api.stacksApi.createStack(StackCreateDto(assetIds: photos.map(id).toList())))!;
      Future<Map<String, String?>> stacks() async {
        await syncNow();
        return {for (final MapEntry(:key, :value) in (await appAssets()).entries) key: value.stackId as String?};
      }

      await unlock();
      Future<void> show(int photo, String visibility) => call('PATCH', '/assets', {
        'ids': [id(photos[photo])],
        'visibility': visibility,
      });
      await show(0, 'locked');
      expect(await stacks(), {'0.jpg': null, '1.jpg': stack.id, '2.jpg': stack.id});
      // one photo alone is no stack
      await show(1, 'locked');
      expect(await stacks(), {'0.jpg': null, '1.jpg': null, '2.jpg': null});
      expect(await ctx.db.select(ctx.db.stackEntity).get(), isEmpty);
      await show(0, 'timeline');
      await show(1, 'timeline');
      expect(await stacks(), {'0.jpg': stack.id, '1.jpg': stack.id, '2.jpg': stack.id});
    });

    test('before a deletion: are all of them still there?', () async {
      final photo = drime.file('a.jpg', iPhone, [1]);
      await syncNow();
      expect(
        await call('POST', '/drime/known', {
          'ids': [id(photo)],
        }),
        200,
      );
      expect(
        await call('POST', '/drime/known', {
          'ids': [id(photo), DrimeServer.assetId(1)],
        }),
        404,
      );
    });

    test('the trash is Drime’s: there and back, and for good only from there', () async {
      final photo = drime.file('IMG_1.HEIC', iPhone, [1]);
      final motion = drime.file('IMG_1.MOV', iPhone, [2], mime: 'video/quicktime');
      final other = drime.file('b.jpg', iPhone, [3]);
      await syncNow();
      // even when it is asked to delete for good
      await api.assetsApi.deleteAssets(AssetBulkDeleteDto(ids: [id(photo)], force: const Optional.present(true)));
      expect((photo.trashed, motion.trashed, other.trashed), (true, true, false));
      await syncNow();
      expect((await appAssets())['IMG_1.HEIC'].deletedAt, isNot(null));

      expect((await api.trashApi.restoreAssets(BulkIdsDto(ids: [id(photo)])))!.count, 1);
      expect((photo.trashed, motion.trashed), (false, false));
      await syncNow();
      expect((await appAssets())['IMG_1.HEIC'].deletedAt, null);
      expect((await appAssets())['IMG_1.HEIC'].livePhotoVideoId, id(motion));

      await api.assetsApi.deleteAssets(AssetBulkDeleteDto(ids: [id(other)]));
      final document = drime.file('taxes.pdf', null, [9], mime: 'application/pdf')..trashed = true;
      mayErase = true;
      // only what was chosen: nothing deletes or restores all of the trash
      expect((await call('POST', '/trash/empty'), await call('POST', '/trash/restore')), (501, 501));
      expect(drime.erased, isEmpty);
      await api.assetsApi.deleteAssets(AssetBulkDeleteDto(ids: [id(other)], force: const Optional.present(true)));
      expect(drime.erased, [other.id]);
      expect(drime.files, contains(document.id), reason: 'only what the app shows');
      await syncNow();
      expect((await appAssets()).keys, unorderedEquals(['IMG_1.HEIC', 'IMG_1.MOV']));
    });

    test('something restored elsewhere in the meantime is not deleted for good', () async {
      final photo = drime.file('a.jpg', iPhone, [1])..trashed = true;
      await syncNow();
      final gone = drime.file('b.jpg', iPhone, [2])..trashed = true;
      await server.library.refresh(force: true);
      photo.trashed = false;
      final delete = AssetBulkDeleteDto(ids: [id(photo), id(gone)], force: const Optional.present(true));
      await expectLater(
        api.assetsApi.deleteAssets(delete),
        throwsA(isA<ApiException>().having((e) => e.code, 'code', 409)),
      );
      expect(drime.files.keys, containsAll([photo.id, gone.id]));
      // the app reads the trash again, so that the person is asked about what is really in it
      await server.library.refresh(force: true);
      await sync.sync();
      expect((await appAssets())['a.jpg'].deletedAt, null);
      expect((await appAssets())['b.jpg'].deletedAt, isNot(null));
    });

    test('a file in the trash does not stand in for the same photo on this phone', () async {
      final photo = drime.file('a.jpg', iPhone, [1])..trashed = true;
      await syncNow();
      expect((await appAssets())['a.jpg'].checksum, isNot(DrimeItem.toBase64(photo.sha)));
    });

    test('a hidden photo in the trash: there, but only behind the lock', () async {
      final photo = drime.file('a.jpg', iPhone, [1]);
      await syncNow();
      await unlock();
      await call('PATCH', '/assets', {
        'ids': [id(photo)],
        'visibility': 'locked',
      });
      await call('DELETE', '/assets', {
        'ids': [id(photo)],
      });
      expect(photo.trashed, true);
      await syncNow();
      final asset = (await appAssets())['a.jpg'];
      expect((asset.visibility, asset.deletedAt != null), (AssetVisibility.locked, true));

      await api.authenticationApi.lockAuthSession();
      final restore = {
        'ids': [id(photo)],
      };
      expect(await call('GET', '/assets/${id(photo)}/thumbnail'), 401);
      expect(await call('POST', '/trash/restore/assets', restore), 401);
      expect(photo.trashed, true);
      await unlock();
      expect(await call('POST', '/trash/restore/assets', restore), 200);
      expect(photo.trashed, false);
      await syncNow();
      expect((await appAssets())['a.jpg'].visibility, AssetVisibility.locked);
    });

    test('the large view of a photo is a preview that is made once and kept', () async {
      final large = drime.file('large.jpg', iPhone, bytes(2 << 20));
      final small = drime.file('small.jpg', iPhone, bytes(3000));
      final unreadable = drime.file('unreadable.dng', iPhone, bytes((2 << 20) + 1));
      await syncNow();
      var made = 0;
      shrink = (original, path, edge) async {
        made++;
        if (File(original).lengthSync() != 2 << 20) {
          return false;
        }
        await File(path).writeAsBytes([edge >> 8, edge & 255]);
        return true;
      };
      Future<http.Response> view(FakeFile file, [String size = 'preview']) =>
          client.get(uri('/api/assets/${id(file)}/thumbnail?size=$size'));

      for (var i = 0; i < 2; i++) {
        final preview = await view(large);
        expect(preview.bodyBytes, [8, 0]);
        expect(preview.headers['cache-control'], 'no-store');
      }
      expect((made, drime.downloads), (1, 1));

      final whole = await view(large, 'fullsize');
      expect(whole.bodyBytes, large.data);
      // and it stays out of the app's cache, which the small pictures share
      expect(whole.headers['cache-control'], isNot(contains('max-age')));

      expect((await view(small)).bodyBytes, small.data);
      expect(made, 1);

      // what no picture can be made of is shown as it is, and asked for once only
      for (var i = 0; i < 2; i++) {
        expect((await view(unreadable)).bodyBytes, unreadable.data);
      }
      expect(made, 2);
    });

    Future<Set<String>> prove(Map<String, String> paths, {bool readBack = false}) async {
      final response = await client.post(
        uri('/api/drime/prove'),
        body: jsonEncode({'files': paths, 'readBack': readBack}),
      );
      return {
        for (final line in const LineSplitter().convert(response.body))
          if (jsonDecode(line) case {'id': final String id, 'proven': true}) id,
      };
    }

    test('a file of this phone is proven only when Drime holds exactly that', () async {
      final same = drime.file('same.jpg', iPhone, [1, 2, 3]);
      final other = drime.file('other.jpg', iPhone, [1, 2, 4]);
      final trashed = drime.file('trashed.jpg', iPhone, [5]);
      await syncNow();
      trashed.trashed = true;

      final proven = await prove({
        id(same): phoneFile('1', [1, 2, 3]).path,
        id(other): phoneFile('2', [1, 2, 3]).path,
        id(trashed): phoneFile('3', [5]).path,
        DrimeServer.assetId(1): phoneFile('5', [1]).path,
      });

      expect(proven, {id(same)});
    });

    test('no original may leave while the library is on a cloud this version does not know', () async {
      final same = drime.file('same.jpg', iPhone, [1, 2, 3]);
      await syncNow();
      final files = {
        id(same): phoneFile('1', [1, 2, 3]).path,
      };
      final sha = {
        id(same): '${sha256.convert([1, 2, 3])}',
      };
      List<int> library(Map<String, Object?> cloud) => utf8.encode(
        jsonEncode({
          'version': 1,
          'clouds': [cloud],
        }),
      );
      final listed = drime.file('fotos-library.json', root, library({'cloudId': 'c', 'kind': 'pcloud'}));

      final refused = await client.post(uri('/api/drime/prove'), body: jsonEncode({'files': files}));
      expect(refused.statusCode, DrimeException.unknownCloud);
      expect(refused.body, contains('Update Fotos'));
      final still = await client.post(uri('/api/drime/still'), body: jsonEncode({'files': sha}));
      expect(still.statusCode, DrimeException.unknownCloud);

      // taken out of the library again
      listed.data = Uint8List.fromList(library({'cloudId': 'c', 'kind': 'pcloud', 'removedAt': 1}));
      expect(await prove(files), {id(same)});
    });

    test('a large file is compared with the checksum of the storage, without loading it', () async {
      final whole = drime.file('whole.mp4', iPhone, bytes(3000), mime: 'video/mp4');
      final inParts = drime.file('parts.mp4', iPhone, bytes(3001), mime: 'video/mp4')
        ..storedAs = '${md5.convert(md5.convert(bytes(3001)).bytes)}-1';
      final other = drime.file('other.mp4', iPhone, bytes(3002), mime: 'video/mp4');
      await syncNow();
      // Drime gives up on all of them, if it is asked
      for (final file in [whole, inParts, other]) {
        drime.failures['file-entries/${file.id}/verify-integrity'] = [504, 504];
      }

      final proven = await prove({
        id(whole): phoneFile('1', bytes(3000)).path,
        id(inParts): phoneFile('2', bytes(3001)).path,
        id(other): phoneFile('3', Uint8List(3002)).path,
      });

      expect(proven, {id(whole), id(inParts)});
      expect(drime.downloads, 0);
    });

    test('a large file that can\'t be checked is loaded only on Wi-Fi and for Hide', () async {
      final large = drime.file('large.mp4', iPhone, bytes(3000), mime: 'video/mp4')..summed = false;
      await syncNow();
      final paths = {id(large): phoneFile('1', bytes(3000)).path};
      Future<Set<String>> ask({required bool readBack, required bool onWifi}) {
        isFree = onWifi;
        drime.failures['file-entries/${large.id}/verify-integrity'] = [504, 504];
        return prove(paths, readBack: readBack);
      }

      expect(await ask(readBack: false, onWifi: true), isEmpty);
      expect(await ask(readBack: true, onWifi: false), isEmpty);
      final before = drime.downloads;
      expect(await ask(readBack: true, onWifi: true), {id(large)});
      expect(drime.downloads, greaterThan(before));
    });

    test('asked right before the removal, only what Drime holds at that moment is named', () async {
      final there = drime.file('there.jpg', iPhone, [1]);
      final other = drime.file('other.jpg', iPhone, [2]);
      final trashed = drime.file('trashed.jpg', iPhone, [3]);
      final unhashed = drime.file('unhashed.jpg', iPhone, [4])..hashed = false;
      final broken = drime.file('broken.jpg', iPhone, [5])..hashed = false;
      final large = drime.file('large.mp4', iPhone, bytes(3000), mime: 'video/mp4')..hashed = false;
      final gone = drime.file('gone.jpg', iPhone, [6]);
      await syncNow();
      final hashes = {
        for (final file in [there, trashed, unhashed, broken, large, gone]) id(file): file.sha,
        id(other): there.sha,
      };
      Future<(int, Object?)> ask() async {
        final response = await client.post(uri('/api/drime/still'), body: jsonEncode({'files': hashes}));
        return (response.statusCode, (jsonDecode(response.body) as Map)['ids']);
      }

      // Drime keeps no hash of it and is too slow to make one: the checksum it was proven with counts
      expect(await prove({id(large): phoneFile('large', bytes(3000)).path}), {id(large)});

      // the app has just read the trash: it is asked for again all the same
      expect(await server.library.isTrashed(trashed.id), isFalse);
      trashed.trashed = true;
      drime.files.remove(gone.id);
      drime.broken.add(broken.id);
      drime.failures['file-entries/${large.id}/verify-integrity'] = [504, 504];
      expect((await ask()).$2, unorderedEquals([id(there), id(unhashed), id(large)]));
      expect(drime.downloads, 0);

      // what the storage holds is something else by now
      large.storedAs = '${md5.convert([0])}';
      drime.failures['file-entries/${large.id}/verify-integrity'] = [504, 504];
      expect((await ask()).$2, unorderedEquals([id(there), id(unhashed)]));

      drime.failures['drive/file-entries'] = [403];
      expect((await ask()).$1, 403);
    });

    test('a file whose folder is in the trash, or can not be found, is not held any more', () async {
      final month = drime.folder('2026-05', iPhone);
      final inMonth = drime.file('may.jpg', month, [1]);
      final beside = drime.file('beside.jpg', iPhone, [2]);
      await syncNow();
      Future<Object?> ask() async {
        final hashes = {
          for (final file in [inMonth, beside]) id(file): file.sha,
        };
        final response = await client.post(uri('/api/drime/still'), body: jsonEncode({'files': hashes}));
        return (jsonDecode(response.body) as Map)['ids'];
      }

      expect(await ask(), unorderedEquals([id(inMonth), id(beside)]));
      // Drime says nothing of the files in it
      month.trashed = true;
      expect(await ask(), [id(beside)]);
      expect(
        await prove({
          id(inMonth): phoneFile('may', [1]).path,
        }),
        isEmpty,
      );
      month.trashed = false;
      drime.failures['file-entries/${month.id}/model'] = [403];
      expect(await ask(), [id(beside)], reason: 'nobody knows');
      iPhone.trashed = true;
      expect(await ask(), isEmpty);
      iPhone.trashed = false;
      drime.files.remove(month.id);
      expect(await ask(), [id(beside)]);
    });

    test(
      'memories: this day in earlier years, without excluded albums, and what the person changes about them',
      () async {
        final today = DateTime.now();
        final then = DateTime(today.year - 2, today.month, today.day, 12);
        final photos = [
          for (var i = 0; i < 4; i++) drime.file('a$i.jpg', iPhone, [1, i], taken: then.add(Duration(minutes: i))),
        ];
        final excluded = drime.file('b.jpg', iPhone, [2], taken: then);
        final screenshot = drime.file('Screenshot_1.jpg', iPhone, [3], taken: then.add(const Duration(minutes: 9)));
        await syncNow();
        final album = (await api.albumsApi.createAlbum(
          CreateAlbumDto(albumName: 'Work', assetIds: Optional.present([id(excluded)])),
        ))!;
        await RemoteAlbumService(
          ctx.db.remoteAlbumRepository,
          AlbumApiRepository(api.albumsApi),
          MockForegroundUploadService(),
        ).setExcludedFromTimeline(album.id, true);
        await syncNow();
        expect((await ctx.db.remoteAlbumRepository.get(album.id))!.isExcludedFromTimeline, isTrue);
        expect(await ctx.db.select(ctx.db.excludedRemoteAsset).map((row) => row.assetId).get(), [id(excluded)]);
        // also when everything is fetched anew, as on another phone
        await ctx.db.delete(ctx.db.remoteAlbumEntity).go();
        await call('DELETE', '/sync/ack', {});
        await syncNow();
        expect(await ctx.db.select(ctx.db.excludedRemoteAsset).map((row) => row.assetId).get(), [id(excluded)]);
        if (today.month == 2 && today.day == 29) {
          return;
        }

        Future<List<Map<String, dynamic>>> memories([Map<String, Object?> change = const {}]) async {
          if (change.isNotEmpty) {
            expect(await call('POST', '/drime/memories', change), 200);
          }
          final answer = await client.post(uri('/api/drime/memories'), body: '{}');
          return (jsonDecode(answer.body)['memories'] as List).cast<Map<String, dynamic>>();
        }

        final memory = (await memories()).single;
        expect(memory['kind'], 'onThisDay');
        expect(memory['year'], then.year);
        expect(memory['ids'], photos.map(id));
        final name = memory['id'] as String;
        final changed = (await memories({
          'action': 'remove',
          'id': name,
          'ids': [id(photos.first)],
        })).single;
        expect(changed['ids'], photos.skip(1).map(id));
        expect(drime.files.values.where((file) => file.name == 'a0.jpg' && !file.trashed), hasLength(1));
        await memories({'action': 'rename', 'id': name, 'title': 'Picnic'});
        await memories({
          'action': 'cover',
          'id': name,
          'ids': [id(photos.last)],
        });
        await memories({'action': 'favorite', 'id': name, 'on': true});
        await server.stop();
        await startServer();
        await syncNow();
        final kept = (await memories()).single;
        expect(
          [kept['title'], kept['cover'], kept['isFavorite'], kept['ids']],
          ['Picnic', id(photos.last), true, photos.skip(1).map(id).toList()],
        );

        // hidden: only two are left
        await call('PATCH', '/assets', {
          'ids': [id(photos[1])],
          'visibility': 'locked',
        });
        expect(await memories(), isEmpty);

        final own = await memories({
          'action': 'make',
          'title': 'Mine',
          'ids': [id(screenshot), id(photos[2]), id(photos[3]), id(photos[1])],
        });
        expect(own.single['title'], 'Mine');
        expect(own.single['ids'], hasLength(3), reason: 'the hidden one stays out');
        expect(await memories({'action': 'delete', 'id': own.single['id']}), isEmpty);
        expect(await call('POST', '/drime/memories', {'action': 'make', 'title': 'Few', 'ids': <String>[]}), 400);
      },
    );

    test('search by name, kind, favourite and caption', () async {
      final beach = drime.file('beach.jpg', iPhone, [1]);
      drime.file('beach walk.mp4', iPhone, [2], mime: 'video/mp4');
      final hidden = drime.file('beach 2.jpg', iPhone, [3]);
      await syncNow();
      await call('PATCH', '/assets', {
        'ids': [id(hidden)],
        'visibility': 'locked',
      });
      await call('PATCH', '/assets', {
        'ids': [id(beach)],
        'isFavorite': true,
        'description': 'Sunset',
      });
      Future<List<String>> find(MetadataSearchDto wanted) async =>
          (await api.searchApi.searchAssets(wanted))!.assets.items.map((item) => item.originalFileName).toList();
      expect(
        await find(MetadataSearchDto(originalFileName: const Optional.present('BEACH'))),
        unorderedEquals(['beach.jpg', 'beach walk.mp4']),
      );
      expect(await find(MetadataSearchDto(type: const Optional.present(AssetTypeEnum.VIDEO))), ['beach walk.mp4']);
      expect(await find(MetadataSearchDto(isFavorite: const Optional.present(true))), ['beach.jpg']);
      expect(await find(MetadataSearchDto(description: const Optional.present('sun'))), ['beach.jpg']);
    });

    test('a day in the search is the day here, and odd questions do no harm', () async {
      drime.file('evening before.jpg', iPhone, [1], taken: DateTime(2024, 5, 4, 23).toUtc());
      drime.file('morning.jpg', iPhone, [2], taken: DateTime(2024, 5, 5, 1).toUtc());
      drime.file('night.jpg', iPhone, [3], taken: DateTime(2024, 5, 5, 23).toUtc());
      await syncNow();
      final found = await api.searchApi.searchAssets(
        MetadataSearchDto(
          takenAfter: Optional.present(DateTime(2024, 5, 5)),
          takenBefore: Optional.present(DateTime(2024, 5, 5, 23, 59, 59)),
        ),
      );
      expect(found!.assets.items.map((item) => item.originalFileName), ['night.jpg', 'morning.jpg']);

      expect(await call('POST', '/search/metadata', {'page': 0, 'size': -5}), 200);
      expect((await client.get(uri('/api'))).statusCode, 404);
    });

    test('damaged notes on this phone: nothing hidden comes to light', () async {
      final photo = drime.file('a.jpg', iPhone, [1]);
      drime.file('b.jpg', iPhone, [2]);
      await syncNow();
      expect(
        await call('PATCH', '/assets', {
          'ids': [id(photo)],
          'visibility': 'locked',
        }),
        204,
      );
      await server.library.share();
      await server.stop();
      File('${directory.path}/kept.json').writeAsStringSync('{"hidden":');
      await startServer();
      expect(server.library.items, isEmpty, reason: 'not before Drime has said what is hidden');
      await syncNow();
      final assets = await appAssets();
      expect(assets['a.jpg'].visibility, AssetVisibility.locked);
      expect(assets['b.jpg'].visibility, AssetVisibility.timeline);
    });

    test('folders are those in Drime, also ones another device chose elsewhere', () async {
      drime.file('a.jpg', drime.folder('Paris', iPhone), [1]);
      final place = drime.folder('Backup', drime.folder('Mine'));
      drime.file('b.jpg', place, [2]);
      drime.file(
        'drime-photos-folders.json',
        root,
        utf8.encode(
          jsonEncode({
            'version': 1,
            'folders': [
              {'id': place.id, 'path': 'Mine/Backup'},
              {'id': 99999, 'path': 'Gone'},
              {'id': 5, 'path': 'Shared', 'workspace': 3},
            ],
          }),
        ),
        mime: 'application/json',
      );
      await syncNow();
      expect(await api.viewApi.getUniqueOriginalPaths(), ['Mine/Backup', 'iPhone/Paris']);
      expect((await api.viewApi.getAssetsByOriginalPath('Mine/Backup'))!.single.originalFileName, 'b.jpg');
    });
  });

  test('what can be restored: everything but the trash and hidden photos', () async {
    final root = drime.folder('Camera uploads');
    final photo = drime.file('IMG_1.JPG', drime.folder('Camera', drime.folder('iPhone', root)), [1]);
    drime.file('IMG_2.JPG', drime.folder('iPhone', root), [2]).trashed = true;
    final hidden = drime.file('IMG_3.JPG', drime.folder('iPhone', root), [3]);
    await syncNow();
    await api.assetsApi.updateAssets(
      AssetBulkUpdateDto(
        ids: [DrimeServer.assetId(hidden.id)],
        visibility: const Optional.present(openapi.AssetVisibility.locked),
      ),
    );
    final reply = jsonDecode((await client.post(uri('/api/drime/originals'), body: '{}')).body) as Map;
    expect((reply['own'], reply['hidden']), ('', 1));
    expect(reply['names'], {'iPhone': 'iPhone'});
    final item = (reply['items'] as List).single as Map;
    expect((item['id'], item['device'], item['sha256']), (DrimeServer.assetId(photo.id), 'iPhone', photo.sha));
  });

  group('duplicates in Drime', () {
    late FakeFile first;
    late FakeFile second;
    late FakeFile other;

    setUp(() async {
      final root = drime.folder('Camera uploads');
      first = drime.file('IMG_1.JPG', drime.folder('iPhone', root), [1, 2, 3]);
      second = drime.file('IMG_1 copy.JPG', drime.folder('Galaxy S25', root), [1, 2, 3]);
      other = drime.file('IMG_2.JPG', drime.folder('iPhone', root), [4]);
      await syncNow();
    });

    String id(FakeFile file) => DrimeServer.assetId(file.id);
    Future<http.Response> call(Object body) => client.post(uri('/api/drime/duplicates'), body: jsonEncode(body));
    Future<List<List<String>>> groups() async => [
      for (final group in jsonDecode((await call({})).body)['groups'] as List)
        [for (final copy in group as List) '${copy['id']} ${copy['folder']}'],
    ];

    test('one stays, with the albums, the favorite and the captions of the others', () async {
      expect(await groups(), [
        ['${id(first)} iPhone', '${id(second)} Galaxy S25'],
      ]);
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(
          ids: [id(second)],
          isFavorite: const Optional.present(true),
          description: const Optional.present('By the sea'),
        ),
      );
      final album = (await api.albumsApi.createAlbum(
        CreateAlbumDto(albumName: 'Summer', assetIds: Optional.present([id(second)])),
      ))!;
      expect((await groups()).single.first, startsWith(id(first)), reason: 'what is noted counts for both');

      expect(
        (await call({
          'keep': id(first),
          'remove': [id(second)],
        })).statusCode,
        200,
      );
      expect((first.trashed, second.trashed, other.trashed), (false, true, false));
      await syncNow();
      final kept = (await appAssets())['IMG_1.JPG'];
      expect(kept.isFavorite, isTrue);
      expect(
        (await api.assetsApi.getAssetInfo(id(first)))!.exifInfo.orElse(null)?.description.orElse(null),
        'By the sea',
      );
      expect((await api.albumsApi.getAlbumInfo(album.id))!.assetCount, 1);
      expect(await groups(), isEmpty);
    });

    test('the one that stays takes the place of the others in their stack', () async {
      await api.stacksApi.createStack(StackCreateDto(assetIds: [id(first), id(other)]));
      await syncNow();
      expect(
        (await call({
          'keep': id(second),
          'remove': [id(first)],
        })).statusCode,
        200,
      );
      expect((first.trashed, second.trashed), (true, false));
      await syncNow();
      final assets = await appAssets();
      final stack = await ctx.db.select(ctx.db.stackEntity).getSingle();
      expect(stack.primaryAssetId, id(second));
      expect((assets['IMG_1 copy.JPG'].stackId, assets['IMG_2.JPG'].stackId), (stack.id, stack.id));
      expect(assets['IMG_1 copy.JPG'].visibility, AssetVisibility.timeline);
    });

    test('nothing goes when it is not the same, or Drime can’t confirm the copy that stays', () async {
      expect(
        (await call({
          'keep': id(first),
          'remove': [id(other)],
        })).statusCode,
        409,
      );
      expect(
        (await call({
          'keep': id(first),
          'remove': [id(first)],
        })).statusCode,
        409,
      );
      expect((await call({'keep': id(first), 'remove': <String>[]})).statusCode, 409);
      drime.broken.add(first.id);
      expect(
        (await call({
          'keep': id(first),
          'remove': [id(second)],
        })).statusCode,
        409,
      );
      expect(drime.files.values.any((file) => file.trashed), isFalse);
    });

    test('hidden ones are not told of', () async {
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(ids: [id(first)], visibility: const Optional.present(openapi.AssetVisibility.locked)),
      );
      expect(await groups(), isEmpty);
    });
  });

  group('shared albums', () {
    late FakeFile phone;
    final taken = DateTime.utc(2024, 2, 3, 4, 5, 6);

    setUp(() => phone = drime.folder('iPhone', drime.folder('Camera uploads')));

    Future<Map<String, dynamic>> share(String album, String action, [Map<String, Object?> how = const {}]) async {
      final response = await client.post(
        uri('/api/drime/share'),
        body: jsonEncode({...how, 'album': album, 'action': action}),
      );
      final last = const LineSplitter().convert(response.body).last;
      return {...jsonDecode(last) as Map<String, dynamic>, 'status': response.statusCode};
    }

    Future<String> album(List<FakeFile> photos) async {
      await syncNow();
      final made = await api.albumsApi.createAlbum(
        CreateAlbumDto(
          albumName: 'Goa',
          assetIds: Optional.present([for (final photo in photos) DrimeServer.assetId(photo.id)]),
        ),
      );
      return made!.id;
    }

    Future<Map<String, dynamic>> hidden([
      String action = 'state',
      List<(String, int, String?)> entries = const [],
    ]) async =>
        jsonDecode(
              (await client.post(
                uri('/api/drime/shared-hidden'),
                body: jsonEncode({
                  'action': action,
                  'entries': [
                    for (final (kind, id, name) in entries) {'kind': kind, 'id': id, 'name': name},
                  ],
                }),
              )).body,
            )
            as Map<String, dynamic>;

    Future<void> letIn(FakeFile folder) => hidden('show', [('album', folder.id, folder.name)]);

    Iterable<FakeFile> inFolder(FakeFile folder) =>
        drime.files.values.where((file) => file.parent == folder.id && !file.trashed);

    Future<List<String>> appAlbum(String id) async {
      final rows = await (ctx.db.select(ctx.db.remoteAlbumAssetEntity)..where((row) => row.albumId.equals(id))).get();
      return [for (final row in rows) row.assetId];
    }

    test('iCloud albums that the iPhone copied to Drime are shown, and can only be looked at', () async {
      final own = drime.folder('Fotos');
      drime.folder('Shared', own);
      final folder = drime.folder('Goa 2', drime.folder('Synced Albums', own));
      final photo = drime.file('IMG_1.HEIC', folder, [1], mime: 'image/heic', taken: DateTime.utc(2026));
      final motion = drime.file('IMG_1.MOV', folder, [2], mime: 'video/quicktime', taken: DateTime.utc(2026));
      final later = drime.file('b.jpg', folder, [3], taken: DateTime.utc(2026));
      drime.file('stranger.jpg', folder, [4], taken: DateTime.utc(2026));
      Map<String, Object?> item(int entry, DateTime taken, {bool chosen = true, int? live}) => {
        'lid': '$entry',
        'taken': taken.millisecondsSinceEpoch / 1000,
        'video': false,
        'chosen': chosen,
        'offset': 3600,
        'entry': entry,
        'liveEntry': live,
      };
      final notes = {
        'version': 1,
        'id': 'x',
        'localID': 'y',
        'title': 'Goa: together',
        'everything': true,
        'items': [
          item(later.id, taken.add(const Duration(days: 1))),
          item(photo.id, taken, live: motion.id),
          item(999, taken),
        ],
      };
      drime.file('fotos-album-sync.json', folder, utf8.encode(jsonEncode(notes)), mime: 'application/json');
      await syncNow();
      await server.shared.refresh(force: true);
      await syncNow();

      final album = (await ctx.db.select(ctx.db.remoteAlbumEntity).get()).single;
      expect(album.name, 'Goa: together');
      final users = await (ctx.db.select(
        ctx.db.remoteAlbumUserEntity,
      )..where((row) => row.albumId.equals(album.id))).get();
      expect(
        {for (final user in users) user.userId: user.role.name},
        {SharedAlbums.icloudId: 'owner', DrimeServer.userId(7): 'viewer'},
      );
      expect(await appAlbum(album.id), unorderedEquals([photo.id, later.id].map(DrimeServer.assetId)));
      final assets = await ctx.db.select(ctx.db.remoteAssetEntity).get();
      final shown = assets.singleWhere((asset) => asset.name == 'IMG_1.HEIC');
      expect((shown.createdAt.toUtc(), shown.livePhotoVideoId), (taken, DrimeServer.assetId(motion.id)));
      final copy = DrimeEntry(id: photo.id, name: photo.name, type: 'image', hash: '', parentId: folder.id);
      expect(server.shared.holds(copy), isTrue, reason: 'never a backup');

      final files = drime.files.values.where((file) => file.parent == folder.id && !file.trashed).length;
      for (final (method, path, body) in [
        ('DELETE', '', const <String, Object?>{}),
        ('PATCH', '', {'albumName': 'Mine'}),
      ]) {
        final request = http.Request(method, uri('/api/albums/${album.id}$path'))..body = jsonEncode(body);
        expect((await client.send(request)).statusCode, isNot(anyOf(200, 204)));
      }
      final gone = await server.shared.remove(folder.id, [photo.id]);
      expect(gone, isEmpty);
      expect(drime.files.values.where((file) => file.parent == folder.id && !file.trashed), hasLength(files));
      expect(folder.trashed, isFalse);

      // the next start knows it before Drime was asked
      final kept = jsonDecode(File('${directory.path}/shared-albums.json').readAsStringSync()) as Map<String, dynamic>;
      expect(SharedAlbum.fromJson((kept['albums'] as List).single as Map<String, dynamic>).isSynced, isTrue);
    });

    test('an own album and one of somebody else can be pinned, and stay pinned after a restart', () async {
      final own = await album([
        drime.file('a.jpg', phone, [1], taken: taken),
      ]);
      final folder = drime.folder('Goa', drime.folder('Synced Albums', drime.folder('Fotos')));
      final photo = drime.file('b.jpg', folder, [2], taken: taken);
      final notes = {
        'version': 1,
        'id': 'x',
        'localID': 'y',
        'title': 'Goa',
        'everything': true,
        'items': [
          {'lid': '1', 'taken': 0, 'video': false, 'chosen': true, 'offset': 0, 'entry': photo.id},
        ],
      };
      drime.file('fotos-album-sync.json', folder, utf8.encode(jsonEncode(notes)), mime: 'application/json');
      Future<void> read() async {
        await syncNow();
        await server.shared.refresh(force: true);
        await syncNow();
      }

      Future<Map<String, bool>> pins() async => {
        for (final row in await ctx.db.select(ctx.db.remoteAlbumEntity).get()) row.id: row.isPinned,
      };

      await read();
      final synced = (await pins()).keys.singleWhere((id) => id != own);

      for (final id in [own, synced]) {
        await api.albumsApi.updateAlbumInfo(id, UpdateAlbumDto(isPinned: const Optional.present(true)));
      }
      await server.stop();
      await startServer();
      await read();
      expect(await pins(), {own: true, synced: true});

      await api.albumsApi.updateAlbumInfo(synced, UpdateAlbumDto(isPinned: const Optional.present(false)));
      await read();
      expect(await pins(), {own: true, synced: false});
    });

    test('an album of the library is copied by Drime and shared, and is in no timeline', () async {
      final photo = drime.file('IMG_1.HEIC', phone, [1], mime: 'image/heic', taken: taken);
      drime.file('IMG_1.MOV', phone, [2], mime: 'video/quicktime', taken: taken);
      final other = drime.file('b.jpg', phone, [3], taken: taken);
      final id = await album([photo, other]);

      final before = await share(id, 'show');
      expect([before['album'], before['missing'], before['bytes']], [null, 2, 3]);
      expect((await share(id, 'invite', {'email': 'a@b.de'}))['status'], 404, reason: 'there is no copy yet');

      final copied = await share(id, 'copy', {'job': '1', 'isPlain': false});
      expect(copied['error'], null);
      final shared = (copied['state'] as Map)['album'] as String;
      expect((copied['state'] as Map)['missing'], 0);
      final folder = drime.named('Goa').single;
      expect(drime.path(folder), 'Fotos/Shared/Goa');
      expect(
        inFolder(folder).map((file) => file.name),
        unorderedEquals(['IMG_1.HEIC', 'b.jpg', 'IMG_1.MOV', matches(r'^drime-photos-album-7-[0-9a-f]{8}\.json$')]),
      );
      expect(drime.files.values.where((file) => file.parent == phone.id), hasLength(3), reason: 'nothing moved');

      expect((await share(shared, 'invite', {'email': 'no address'}))['status'], 400);
      final invited = await share(shared, 'invite', {'email': 'Anna@example.org', 'canEdit': true});
      expect(invited['isListed'], true);
      expect((invited['people'] as List).single['canEdit'], true);

      await syncNow();
      final assets = await ctx.db.select(ctx.db.remoteAssetEntity).get();
      final copies = assets.where((asset) => asset.checksum.startsWith('drime:')).toList();
      expect(copies.map((copy) => copy.name), unorderedEquals(['IMG_1.HEIC', 'b.jpg']));
      final motion = copies.firstWhere((copy) => copy.name == 'IMG_1.HEIC').livePhotoVideoId;
      expect((await client.get(uri('/api/assets/$motion/video/playback'))).bodyBytes, [2]);
      final me = DrimeServer.userId(7);
      expect(copies.map((copy) => copy.ownerId), everyElement(isNot(me)));
      expect(copies.map((copy) => copy.createdAt.toUtc()), everyElement(taken), reason: 'as the notes say');
      expect(await appAlbum(shared), hasLength(2));
      final users = await (ctx.db.select(
        ctx.db.remoteAlbumUserEntity,
      )..where((row) => row.albumId.equals(shared))).get();
      expect(users.map((user) => user.userId), containsAll([me, DrimeServer.userId(20)]));

      final picture = await client.get(uri('/api/assets/${copies.first.id}/original'));
      expect(picture.statusCode, 200);

      // copies are no backup: the same photo is sent again once it is gone from the library
      other.trashed = true;
      now = now.add(const Duration(hours: 1));
      final sent = await backUp(phoneFile('b.jpg', [3]));
      expect(sent.last['id'], isNot(DrimeServer.assetId(other.id)));
      final entry = int.parse((sent.last['id'] as String).substring(24), radix: 16);
      expect(drime.path(drime.files[entry]!), startsWith('Camera uploads/'));
    });

    test('a link shows only the pictures, and can be changed and turned off', () async {
      final photo = drime.file('a.jpg', phone, [1], taken: taken);
      final id = await album([photo]);
      final shared = ((await share(id, 'copy', {'job': '1', 'isPlain': true}))['state'] as Map)['album'] as String;
      expect(inFolder(drime.named('Goa').single).map((file) => file.name), ['a.jpg']);
      final made = await share(shared, 'link', {'download': false, 'password': 'x', 'expires': null});
      final link = made['link'] as Map;
      expect(link['url'], startsWith('https://dri.me/link'));
      expect([link['download'], link['isLocked']], [false, true]);
      final changed = await share(shared, 'link', {'download': true, 'password': null});
      expect((changed['link'] as Map)['url'], link['url']);
      expect((changed['link'] as Map)['isLocked'], false);
      expect(((await share(id, 'show'))['link'] as Map)['url'], link['url']);
      expect((await share(shared, 'unlink'))['link'], null);
    });

    for (final count in [5, 60]) {
      test('cancel while $count photos are copied: nothing to share, and the next try adds the rest', () async {
        final photos = [
          for (var i = 0; i < count; i++) drime.file('p$i.jpg', phone, [i, count], taken: taken),
        ];
        final id = await album(photos);
        drime.delays['file-entries/duplicate'] = const Duration(milliseconds: 300);
        final copying = share(id, 'copy', {'job': 'x', 'isPlain': true});
        while (drime.asked('file-entries/duplicate') == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await share(id, 'stop', {'job': 'x'});
        final cancelled = await copying;
        expect((cancelled['error'], cancelled['state']), ('Cancelled.', null));
        final folder = drime.named('Goa').single;
        final first = min(count, 20);
        expect(inFolder(folder), hasLength(first), reason: 'what Drime was at stays');
        expect((await share(id, 'show'))['missing'], count - first);
        expect(drime.links, isEmpty);

        drime.delays.clear();
        final copied = await share(id, 'copy', {'job': 'y', 'isPlain': true});
        expect((copied['error'], (copied['state'] as Map)['photos']), (null, count));
        expect(inFolder(folder).map((file) => file.name).toSet(), hasLength(count));
        expect(inFolder(folder), hasLength(count));
      });
    }

    test('photos of one name in a shared album never take the place of each other', () async {
      final places = [for (var i = 0; i < 4; i++) drime.folder('Trip $i', phone)];
      final photos = [
        for (final (i, place) in places.indexed) drime.file('IMG_1.jpg', place, [1, i], taken: taken),
      ];
      // one that Drime keeps no hash of
      photos.first.hashed = false;
      final id = await album(photos.sublist(0, 2));
      final copied = await share(id, 'copy', {'job': '1'});
      expect((copied['error'], (copied['state'] as Map)['photos']), (null, 2));
      final shared = (copied['state'] as Map)['album'] as String;
      final folder = drime.named('Goa').single;
      final first = inFolder(folder).map((file) => file.id).toSet();

      await share(shared, 'add', {
        'ids': [for (final photo in photos.skip(1)) DrimeServer.assetId(photo.id)],
      });
      List<FakeFile> there() => [...inFolder(folder).where((file) => !file.name.endsWith('.json'))];
      expect(there().map((file) => file.data), unorderedEquals([for (final photo in photos) photo.data]));
      expect(inFolder(folder).map((file) => file.name).toSet(), hasLength(5));
      expect(
        there().map((file) => file.id),
        containsAll(
          first.intersection({
            for (final file in drime.files.values)
              if (file.type == 'image') file.id,
          }),
        ),
        reason: 'likes and comments belong to the file',
      );
      final notes = inFolder(folder).singleWhere((file) => file.name.endsWith('.json'));
      final noted = [for (final item in (jsonDecode(utf8.decode(notes.data)) as Map)['items'] as List) item['entry']];
      expect(noted, unorderedEquals(there().map((file) => file.id)));
      expect(photos.map((photo) => photo.name), everyElement('IMG_1.jpg'), reason: 'the library is left alone');

      // Drime does not let the one that is there be renamed: then the file itself is sent
      final last = drime.file('IMG_1.jpg', drime.folder('Trip 5', phone), [9], taken: taken);
      await server.library.refresh(force: true);
      final plain = there().firstWhere((file) => file.name == 'IMG_1.jpg');
      drime.failures['file-entries/${plain.id}'] = [403];
      await share(shared, 'add', {
        'ids': [DrimeServer.assetId(last.id)],
      });
      expect(there(), hasLength(5));
      expect(plain.name, 'IMG_1.jpg');
      expect(there().last.name, 'IMG_1-${last.sha.substring(0, 8)}.jpg');
    });

    test('a photo does not take the place of one that somebody else called the same', () async {
      final own = drime.file('IMG_1.jpg', phone, [1], taken: taken);
      final folder = drime.folder('Party');
      drime.sharedWithMe.add(folder.id);
      final theirs = drime.file('IMG_1.jpg', folder, [5], taken: taken);
      await syncNow();
      await server.shared.refresh(force: true);
      await letIn(folder);
      await syncNow();
      final id = '00000000-0000-4000-8005-${folder.id.toRadixString(16).padLeft(12, '0')}';
      for (var i = 0; i < 2; i++) {
        final added = await api.albumsApi.addAssetsToAlbum(id, BulkIdsDto(ids: [DrimeServer.assetId(own.id)]));
        expect(added!.single.success, true);
        final there = inFolder(folder).where((file) => file.type == 'image');
        expect(there.map((file) => file.data), [theirs.data, own.data], reason: 'and it is sent once');
        expect(there.first.name, 'IMG_1.jpg', reason: 'what others added is left alone');
      }
    });

    test('an album without a single photo in it is not ready to be shared', () async {
      final photo = drime.file('a.jpg', phone, [1], taken: taken);
      final id = await album([photo]);
      drime.mayDuplicate = false;
      final failed = await share(id, 'copy', {'job': '1'});
      expect(failed['state'], null);
      expect(failed['error'], contains('Nothing is in the shared album'));

      drime.mayDuplicate = true;
      expect(((await share(id, 'copy', {'job': '2'}))['state'] as Map)['photos'], 1);
      // taken out again elsewhere
      inFolder(drime.named('Goa').single).firstWhere((file) => file.name == 'a.jpg').trashed = true;
      await server.shared.refresh(force: true);
      final empty = await share(id, 'copy', {'job': '3'});
      expect(empty['state'], null);
      expect(empty['error'], contains('Nothing is in the shared album'));
    });

    test('deleting an album takes away a public link this phone does not know of', () async {
      final photo = drime.file('a.jpg', phone, [1], taken: taken);
      final id = await album([photo]);
      final shared = ((await share(id, 'copy', {'job': '1'}))['state'] as Map)['album'] as String;
      final folder = drime.named('Goa').single;
      // made on the web
      await server.api.setLink(folder.id, exists: false, password: null, expires: null, download: true);
      expect(server.shared.album(folder.id)!.link, null);
      expect(drime.links, isNotEmpty);
      await api.albumsApi.deleteAlbum(shared);
      expect(folder.trashed, true);
      expect(drime.links, isEmpty);
    });

    test('people can be changed and removed; deleting the album leaves the library alone', () async {
      final photo = drime.file('a.jpg', phone, [1], taken: taken);
      final id = await album([photo]);
      final shared = ((await share(id, 'copy', {'job': '1'}))['state'] as Map)['album'] as String;
      final folder = drime.named('Goa').single;
      await share(shared, 'invite', {'email': 'a@example.org'});
      await share(shared, 'invite', {'email': 'b@example.org'});
      final permitted = await share(shared, 'permit', {'person': DrimeServer.userId(20), 'canEdit': true});
      expect([for (final person in permitted['people'] as List) person['canEdit']], [true, false]);
      expect((await share(shared, 'remove', {'person': DrimeServer.userId(20)}))['people'], hasLength(1));
      await syncNow();

      await api.albumsApi.deleteAlbum(shared);
      expect(folder.trashed, true);
      expect(drime.people[folder.id], isEmpty);
      expect(photo.trashed, false);
      await syncNow();
      expect((await appAssets()).keys, ['a.jpg']);
      final albums = await ctx.db.select(ctx.db.remoteAlbumEntity).get();
      expect(albums.map((album) => album.id), [id]);
    });

    test('photos added at the same time all get their notes, and copying twice makes one album', () async {
      final photos = [
        for (var i = 0; i < 4; i++) drime.file('p$i.jpg', phone, [i, 9], taken: taken),
      ];
      final id = await album([photos.first]);
      drime.delays['file-entries/duplicate'] = const Duration(milliseconds: 100);
      final copies = await Future.wait([
        share(id, 'copy', {'job': '1'}),
        share(id, 'copy', {'job': '2'}),
      ]);
      expect(copies.map((copy) => copy['error']), [null, null]);
      expect(drime.named('Goa'), hasLength(1));
      final shared = (copies.first['state'] as Map)['album'] as String;
      final folder = drime.named('Goa').single;
      expect(inFolder(folder).where((file) => file.name == 'p0.jpg'), hasLength(1));

      await Future.wait([
        for (final photo in photos.skip(1))
          share(shared, 'add', {
            'ids': [DrimeServer.assetId(photo.id)],
          }),
      ]);
      expect(inFolder(folder).where((file) => file.name.endsWith('.jpg')), hasLength(4));
      final notes = inFolder(folder).singleWhere((file) => file.name.endsWith('.json'));
      expect((jsonDecode(utf8.decode(notes.data)) as Map)['items'], hasLength(4));
    });

    test('one switch lets everybody add; only what one may remove is offered', () async {
      final id = await album([
        drime.file('a.jpg', phone, [1], taken: taken),
      ]);
      final shared = ((await share(id, 'copy', {'job': '1'}))['state'] as Map)['album'] as String;
      await share(shared, 'invite', {'email': 'a@example.org'});
      await share(shared, 'invite', {'email': 'b@example.org'});
      final all = await share(shared, 'permitAll', {'canEdit': true});
      expect([for (final person in all['people'] as List) person['canEdit']], [true, true]);
      expect((await share(shared, 'show'))['letsAdd'], true);
      await syncNow();
      expect((await share(shared, 'removable'))['ids'], await appAlbum(shared));

      final folder = drime.folder('Party');
      drime.sharedWithMe.add(folder.id);
      drime.file('theirs.jpg', folder, [5], taken: taken);
      await server.shared.refresh(force: true);
      final party = '00000000-0000-4000-8005-${folder.id.toRadixString(16).padLeft(12, '0')}';
      await letIn(folder);
      expect((await share(party, 'removable'))['ids'], isEmpty);
    });

    test('likes and comments are kept in Drime, and shown offline', () async {
      final photos = [
        for (var i = 0; i < 2; i++) drime.file('p$i.jpg', phone, [i, 9], taken: taken),
      ];
      final id = await album(photos);
      final shared = ((await share(id, 'copy', {'job': '1'}))['state'] as Map)['album'] as String;
      final copies = inFolder(drime.named('Goa').single).where((file) => file.name.endsWith('.jpg')).toList();
      final ids = [for (final copy in copies) DrimeServer.assetId(copy.id)];
      drime.say(copies.first, '👍🏽', user: 20);
      drime.say(copies.last, 'Nice', user: 20);

      final first = await share(shared, 'talk');
      expect(first['problem'], null);
      expect(
        [for (final comment in first['comments'] as List) (comment['who'], comment['text'], comment['isMe'])],
        [('Anna', null, false), ('Anna', 'Nice', false)],
      );

      List<Map> mine(Map answer) => [
        for (final comment in answer['comments'] as List)
          if (comment['isMe'] == true) comment as Map,
      ];
      final liked = mine(await share(shared, 'like', {'photos': ids, 'isOn': true}));
      expect([liked.single['photo'], liked.single['text']], [ids.first, null], reason: 'one thumb for all of them');
      expect(mine(await share(shared, 'like', {'photos': ids, 'isOn': true})), hasLength(1));
      expect(mine(await share(shared, 'like', {'photos': ids, 'isOn': false})), isEmpty);
      expect(drime.comments[copies.first.id], hasLength(1), reason: 'the thumb of somebody else stays');

      final said = mine(await share(shared, 'comment', {'photo': ids.last, 'text': ' Hello\n\n\n\nthere '}));
      expect(said.single['text'], 'Hello\n\nthere');
      final theirs = (first['comments'] as List).last['id'];
      await share(shared, 'uncomment', {'comment': theirs});
      expect(drime.comments[copies.last.id], hasLength(2), reason: 'only own ones can be deleted');
      expect(mine(await share(shared, 'uncomment', {'comment': said.single['id']})), isEmpty);

      drime.failures['file-activities/${drime.named('Goa').single.id}'] = [500, 500];
      expect((await share(shared, 'talk', {'force': true}))['comments'], hasLength(2));

      Future<Map> about(int comment) async =>
          jsonDecode(
                (await client.post(
                  uri('/api/drime/shared-hidden'),
                  body: jsonEncode({'action': 'about', 'album': shared, 'asset': ids.last, 'comment': comment}),
                )).body,
              )
              as Map;
      final other = await about(theirs as int);
      expect([other['person']['id'], other['person']['name'], other['isOwn']], [20, 'Anna', false]);
      await hidden('hide', [('comment', theirs, 'Nice')]);
      expect((await share(shared, 'talk'))['comments'], hasLength(1));
      await hidden('hide', [('person', 20, 'Anna')]);
      expect((await share(shared, 'talk'))['comments'], isEmpty);
    });

    test('who added what, by person and day', () async {
      final folder = drime.folder('Party');
      drime.sharedWithMe.add(folder.id);
      drime.file('one.jpg', folder, [5], taken: taken);
      drime.file('two.mp4', folder, [6], mime: 'video/mp4', taken: taken);
      final id = await album([
        drime.file('a.jpg', phone, [1], taken: taken),
      ]);
      final shared = ((await share(id, 'copy', {'job': '1'}))['state'] as Map)['album'] as String;
      await server.shared.refresh(force: true);
      await letIn(folder);
      final all = (await share('', 'activity'))['events'] as List;
      expect(all, hasLength(2));
      final own = all.singleWhere((event) => event['album'] == shared) as Map;
      expect([own['isMe'], own['photos'], own['videos']], [true, hasLength(1), 0]);
      final party = all.singleWhere((event) => event['album'] != shared) as Map;
      expect([party['isMe'], party['photos'], party['videos']], [false, hasLength(2), 1]);
      expect((await share(shared, 'activity'))['events'], hasLength(1));
    });

    test('a new shared album starts empty', () async {
      await syncNow();
      final made = await share('', 'create', {'name': 'Weekend'});
      expect(made['error'], null);
      expect(drime.path(drime.named('Weekend').single), 'Fotos/Shared/Weekend');
    });

    test('an album of somebody else: what they allow, and leaving it', () async {
      final own = drime.file('mine.jpg', phone, [1], taken: taken);
      final folder = drime.folder('Party');
      drime.sharedWithMe.add(folder.id);
      final theirs = drime.file('theirs.jpg', folder, [5], taken: taken);
      await syncNow();
      await server.shared.refresh(force: true);
      await letIn(folder);
      await syncNow();
      final id = '00000000-0000-4000-8005-${folder.id.toRadixString(16).padLeft(12, '0')}';
      expect(await appAlbum(id), [DrimeServer.assetId(theirs.id)]);
      expect(server.library.items, hasLength(1));

      // Drime does not copy into somebody else's folder: the file itself is sent
      drime.mayDuplicate = false;
      final added = await api.albumsApi.addAssetsToAlbum(id, BulkIdsDto(ids: [DrimeServer.assetId(own.id)]));
      expect(added!.single.success, true);
      final copy = inFolder(folder).firstWhere((file) => file.name.startsWith('mine'));
      expect((copy.name, copy.sha), ('mine-${own.sha.substring(0, 8)}.jpg', own.sha));

      final removed = await api.albumsApi.removeAssetFromAlbum(
        id,
        BulkIdsDto(ids: [DrimeServer.assetId(theirs.id), DrimeServer.assetId(copy.id)]),
      );
      expect([for (final answer in removed!) answer.success], [false, true]);
      expect([theirs.trashed, copy.trashed, own.trashed], [false, true, false]);

      // the app treats it as an album of another person
      final deleted = await client.delete(
        uri('/api/assets'),
        body: jsonEncode({
          'ids': [DrimeServer.assetId(theirs.id)],
          'force': true,
        }),
      );
      expect(deleted.statusCode, 204);
      expect(theirs.trashed, false);

      await api.albumsApi.removeUserFromAlbum(id, DrimeServer.userId(7));
      expect(drime.sharedWithMe, isEmpty);
      expect(folder.trashed, false);
      await syncNow();
      expect((await appAssets()).keys, ['mine.jpg']);
    });

    test('nothing can be added where the owner does not allow it', () async {
      final own = drime.file('mine.jpg', phone, [1], taken: taken);
      final folder = drime.folder('Party');
      drime.sharedWithMe.add(folder.id);
      drime.readOnly.add(folder.id);
      drime.file('theirs.jpg', folder, [5], taken: taken);
      await syncNow();
      await server.shared.refresh(force: true);
      await letIn(folder);
      final id = '00000000-0000-4000-8005-${folder.id.toRadixString(16).padLeft(12, '0')}';
      final path = uri('/api/albums/$id/assets');
      final body = jsonEncode({
        'ids': [DrimeServer.assetId(own.id)],
      });
      expect((await client.put(path, body: body)).statusCode, 403);
      expect(inFolder(folder), hasLength(1));
    });

    test('an album of somebody else shows after a yes, and what is hidden stays hidden on every device', () async {
      List<FakeFile> lists() => [
        for (final file in drime.files.values)
          if (file.name.startsWith('shared-hidden-') && !file.trashed) file,
      ];
      Map<String, dynamic> read(FakeFile file) => jsonDecode(utf8.decode(file.data)) as Map<String, dynamic>;

      /// (sending does not hold up the answer)
      Future<void> settled() async {
        for (var i = 0; i < 100 && lists().every((file) => read(file)['entries'].isEmpty == true); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await server.shared.refresh(force: true);
      }

      final folder = drime.folder('Party');
      drime.sharedWithMe.add(folder.id);
      final theirs = drime.file('theirs.jpg', folder, [5], taken: taken);
      final second = drime.file('second.jpg', folder, [6], taken: taken);
      final id = '00000000-0000-4000-8005-${folder.id.toRadixString(16).padLeft(12, '0')}';
      await syncNow();
      await server.shared.refresh(force: true);
      await syncNow();
      expect(await appAlbum(id), isEmpty);
      final photo = uri('/api/assets/${DrimeServer.assetId(theirs.id)}/original');
      expect((await client.get(photo)).statusCode, 404, reason: 'nothing of it before a yes');
      expect((await hidden())['invitations'], [
        {
          'folder': folder.id,
          'album': 'Party',
          'person': {'id': 9, 'name': 'Other', 'email': 'other@example.invalid'},
        },
      ]);

      await letIn(folder);
      await syncNow();
      expect(await appAlbum(id), hasLength(2));
      expect((await hidden())['invitations'], isEmpty);

      // who it is, before somebody is reported
      final about = jsonDecode(
        (await client.post(
          uri('/api/drime/shared-hidden'),
          body: jsonEncode({'action': 'about', 'album': id, 'asset': DrimeServer.assetId(theirs.id)}),
        )).body,
      );
      expect([about['person']['id'], about['photo'], about['isOwn']], [9, theirs.id, false]);

      await hidden('hide', [('photo', theirs.id, 'Party')]);
      await syncNow();
      expect(await appAlbum(id), [DrimeServer.assetId(second.id)]);
      expect((await client.get(photo)).statusCode, 404);
      await settled();
      final list = lists().single;
      expect(drime.path(list), startsWith('Fotos/Shared/shared-hidden-'));
      expect(read(list)['version'], 1);
      expect([
        for (final entry in read(list)['entries'] as List) (entry['kind'], entry['id'], entry['hidden']),
      ], unorderedEquals([('album', folder.id, false), ('photo', theirs.id, true)]));

      // another device blocks the person, a newer app knows a kind this one does not
      final later = now.millisecondsSinceEpoch / 1000 + 5;
      drime.file(
        'shared-hidden-other.json',
        drime.files[list.parent],
        utf8.encode(
          jsonEncode({
            'version': 1,
            'entries': [
              {'kind': 'person', 'id': 9, 'hidden': true, 'at': later, 'name': 'Other'},
              {'kind': 'story', 'id': 1, 'hidden': true, 'at': later},
            ],
          }),
        ),
      );
      await server.shared.refresh(force: true);
      await syncNow();
      expect(await appAlbum(id), isEmpty);
      final state = await hidden();
      expect(state['invitations'], isEmpty, reason: 'who is blocked does not invite');
      expect([for (final entry in state['hidden'] as List) entry['kind']], unorderedEquals(['person', 'photo']));

      // let in again here, although the clock of the other one is ahead
      await hidden('show', [('person', 9, 'Other')]);
      await syncNow();
      expect(await appAlbum(id), [DrimeServer.assetId(second.id)]);
      await settled();
      final mine = lists().firstWhere((file) => file.name != 'shared-hidden-other.json');
      expect([for (final entry in read(mine)['entries'] as List) entry['kind']], contains('story'));
      expect(lists(), hasLength(2), reason: 'only the own file is replaced');

      // it is still so after a restart
      await server.stop();
      await startServer();
      expect(server.shared.albums.single.photos, hasLength(1));
      expect(drime.files.values.where((file) => file.parent == folder.id && file.trashed), isEmpty);
    });

    test('two photos with the same motion keep their copies', () async {
      final mine = drime.folder('Summer', drime.folder('Shared', drime.folder('Fotos')));
      final motion = drime.file('IMG_1.MOV', phone, [9], mime: 'video/quicktime', taken: taken);
      final photos = [
        for (final (index, name) in ['IMG_1.HEIC', 'IMG_1.JPG'].indexed) drime.file(name, phone, [index], taken: taken),
      ];
      await syncNow();
      await server.shared.refresh(force: true);
      SharedSource source(FakeFile photo) => (
        main: server.library.entry(photo.id)!,
        motion: server.library.entry(motion.id),
        edited: null,
        taken: taken,
        offset: null,
        ratio: null,
        duration: null,
      );
      final result = await server.shared.add(mine.id, photos.map(source).toList());
      expect((result.done, result.failed), (2, 0));
      final copies = inFolder(mine).where((file) => !file.trashed && !file.name.endsWith('.json'));
      expect(copies.map((file) => file.name), unorderedEquals(['IMG_1.HEIC', 'IMG_1.JPG', 'IMG_1.MOV']));
      expect(drime.files.values.where((file) => file.trashed), isEmpty);
    });

    test('copies that Drime puts elsewhere are taken away again', () async {
      final photo = drime.file('a.jpg', phone, [1], taken: taken);
      final id = await album([photo]);
      drime.strayCopies = true;
      final copied = await share(id, 'copy', {'job': '1'});
      expect(copied['error'], isNotNull);
      final strays = drime.named('copy of a.jpg');
      expect(strays, isNotEmpty);
      expect(strays.every((file) => file.trashed), true);
      expect(photo.trashed, false);
    });
  });

  group('the editor', () {
    late FakeFile root;
    late FakeFile iPhone;
    late FakeFile photo;
    late List<({String? localId, List<int>? data})> made;
    const recipe = EditRecipe(right: 0.5, rotation: 90, look: EditLook.mono);

    setUp(() async {
      root = drime.folder('Camera uploads');
      iPhone = drime.folder('iPhone', root);
      photo = drime.file('IMG_1.JPG', iPhone, bytes(500));
      made = [];
      edit = (original, recipe, path) async {
        final data = original.path == null ? null : await File(original.path!).readAsBytes();
        made.add((localId: original.localId, data: data));
        await File(path).writeAsBytes([0xFF, 0xD8, recipe.rotation]);
        return true;
      };
      await syncNow();
    });

    Future<http.Response> call(Object body) => client.post(uri('/api/drime/edits'), body: jsonEncode(body));
    String id() => DrimeServer.assetId(photo.id);
    List<FakeFile> pictures() =>
        drime.files.values.where((file) => file.name.startsWith('IMG_E1') && !file.trashed).toList();

    /// The edited picture goes to Drime after the answer.
    Future<void> sent(int count, [bool Function()? when]) async {
      for (var i = 0; i < 200 && (pictures().length != count || !(when?.call() ?? true)); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(pictures(), hasLength(count));
    }

    Future<List<int>> original(String query) async =>
        (await client.get(uri('/api/assets/${id()}/original$query'))).bodyBytes;

    test('keeps what was done next to the photo, which stays as it is', () async {
      final before = drime.files.length;
      final reply = await call({'id': id(), 'recipe': recipe.toJson()});
      expect(reply.statusCode, 200);
      expect(EditRecipe.of(jsonDecode(reply.body)['recipe'])!.toJson(), recipe.toJson());
      expect(made.single.data, photo.data);
      expect(await original('?edited=true'), [0xFF, 0xD8, 90]);
      expect(await original('?edited=false'), photo.data);
      expect(await original(''), photo.data);
      expect(made, hasLength(1), reason: 'made once');
      await sent(1);
      await server.library.share();
      expect(photo.trashed, isFalse);
      expect(
        drime.files.values.where((file) => !file.trashed),
        hasLength(before + 4),
        reason: 'the notes, the list of devices, the edited picture and the folder of this phone',
      );
      final notes = drime.named('fotos-android.json').singleWhere((file) => !file.trashed);
      expect(utf8.decode(notes.data), contains('"look":"mono"'));

      await syncNow();
      final row = (await appAssets())['IMG_1.JPG'];
      expect(row.isEdited, isTrue);
      expect(row.thumbHash, SavedEdit.of(recipe.toJson())!.thumbHash());

      // back to the original
      expect((await call({'id': id(), 'recipe': const EditRecipe().toJson()})).statusCode, 200);
      await syncNow();
      expect((await appAssets())['IMG_1.JPG'].isEdited, isFalse);
      expect((await appAssets())['IMG_1.JPG'].thumbHash, isNull);
      expect(await original('?edited=true'), photo.data);
    });

    test('assistants get the edited picture, and hear while it is not there yet', () async {
      Future<Map<String, dynamic>> files() async {
        final catalog = (await server.agentHost.catalog(const AgentSharing(originals: true), {}))!;
        final draft = catalog.shard(catalog.slices.single, const {})['files']!;
        return (jsonDecode(utf8.decode(draft.json))['files'] as Map)['p${photo.id}'] as Map<String, dynamic>;
      }

      await call({'id': id(), 'recipe': recipe.toJson()});
      await sent(1);
      expect((await files())['current']['hash'], pictures().single.key);
      expect((await files()).containsKey('stale'), isFalse);

      // another edit, whose picture is not in Drime
      final entry = server.library.entry(photo.id)!;
      await server.library.edit(
        (now) => server.library.notes.setPhoto(entry, 'edits', const EditRecipe(rotation: 180).toJson(), now),
      );
      expect((await files()).containsKey('current'), isFalse);
      expect((await files())['stale'], isTrue);
    });

    test('the edited picture is a file in Drime, but no second photo', () async {
      photo = drime.file('IMG_1.HEIC', drime.folder('Galaxy S25', root), bytes(300, 2));
      await device('look');
      await device('answer', {'folder': '/Galaxy S25'});
      await server.library.refresh(force: true);
      await call({'id': id(), 'recipe': recipe.toJson()});
      await sent(1);
      final first = pictures().single;
      expect((first.name, first.parent), ('IMG_E1.jpg', photo.parent));
      expect(first.data, [0xFF, 0xD8, 90]);
      expect(server.library.items.map((item) => item.entry.name), unorderedEquals(['IMG_1.JPG', 'IMG_1.HEIC']));

      // a new edit takes its place
      await call({'id': id(), 'recipe': const EditRecipe(rotation: 180).toJson()});
      await sent(1, () => first.trashed);
      expect(pictures().single.data, [0xFF, 0xD8, 180]);
      expect((first.trashed, photo.trashed), (true, false));
      await syncNow();
      expect((await appAssets()).keys, unorderedEquals(['IMG_1.JPG', 'IMG_1.HEIC']));

      // it goes and comes with its photo
      await api.assetsApi.deleteAssets(AssetBulkDeleteDto(ids: [id()]));
      expect((photo.trashed, pictures().length), (true, 0));
      await client.post(
        uri('/api/trash/restore/assets'),
        body: jsonEncode({
          'ids': [id()],
        }),
      );
      expect((photo.trashed, pictures().length), (false, 1));

      // and is hidden with it
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(ids: [id()], visibility: const Optional.present(openapi.AssetVisibility.locked)),
      );
      expect(server.library.hidden.hides(server.library.entry(pictures().single.id)!), isTrue);
      await client.post(uri('/api/drime/unlock'));

      await call({'id': id(), 'recipe': const EditRecipe().toJson()});
      await sent(0);
      expect(photo.trashed, isFalse);
      await server.library.refresh(force: true);
      expect(server.library.items.where((item) => !item.isTrashed), hasLength(2));
    });

    test('edited, reverted and edited again: the pictures before are in the trash', () async {
      await call({'id': id(), 'recipe': recipe.toJson()});
      await sent(1);
      final first = pictures().single;
      await call({'id': id(), 'recipe': const EditRecipe().toJson()});
      await sent(0);
      await call({'id': id(), 'recipe': const EditRecipe(rotation: 180).toJson()});
      await sent(1);
      expect((first.trashed, photo.trashed), (true, false));
      expect(pictures().single.data, [0xFF, 0xD8, 180]);
      await server.library.refresh(force: true);
      expect(server.library.items.where((item) => !item.isTrashed), hasLength(1));
    });

    test('an edited picture that arrived without an answer goes with the next edit', () async {
      // Drime has the file, but the app never heard that it is all there
      drime.brokenNames.add('IMG_E1.jpg');
      await call({'id': id(), 'recipe': recipe.toJson()});
      await sent(1);
      final first = pictures().single;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.library.items.where((item) => !item.isTrashed), hasLength(1));
      drime.brokenNames.clear();
      await call({'id': id(), 'recipe': const EditRecipe(rotation: 180).toJson()});
      await sent(1, () => first.trashed);
      expect(photo.trashed, isFalse);
      await server.library.refresh(force: true);
      expect(server.library.items.where((item) => !item.isTrashed), hasLength(1));
    });

    test('an edited picture whose upload failed is sent later, one time', () async {
      await call({'id': id(), 'recipe': recipe.toJson()});
      await sent(1);
      // as an earlier version left it: only the recipe
      final old = drime.file('IMG_2.JPG', iPhone, bytes(100, 3));
      await server.library.refresh(force: true);
      await server.library.edit(
        (now) => server.library.notes.setPhoto(
          server.library.entry(old.id)!,
          'edits',
          recipe.toJson()..remove('version'),
          now,
        ),
      );
      isFree = true;
      for (var i = 0; i < 2; i++) {
        await client.post(uri('/api/drime/look'), body: '{"minutes":1}');
      }
      expect(drime.named('IMG_E2.jpg'), hasLength(1));
      expect(pictures(), hasLength(1));
    });

    test('a photo with the content of the edited picture is a photo of its own', () async {
      await call({'id': id(), 'recipe': recipe.toJson()});
      await sent(1);
      final lines = await backUp(phoneFile('downloaded.jpg', [0xFF, 0xD8, 90]));
      expect(lines.last['id'], isNotNull);
      expect(server.library.items.map((item) => item.entry.name), contains('downloaded.jpg'));
    });

    test('an edit of a later version is shown, and only replaced when asked to', () async {
      final finished = drime.file('IMG_E1.jpg', drime.folder('Galaxy S25', root), [7, 7, 7]);
      await server.library.refresh(force: true);
      final entry = server.library.entry(photo.id)!;
      await server.library.edit((now) {
        server.library.notes
          ..setPhoto(entry, 'edits', {'version': 9, 'grain': 0.5}, now)
          ..setPhoto(entry, 'editedFile', {
            'e': finished.id,
            's': server.library.entry(finished.id)!.fileHash,
            'k': 'theirs',
          }, now);
      });
      expect(jsonDecode((await call({'id': id()})).body), {'recipe': null, 'isUnknown': true});
      expect(await original('?edited=true'), [7, 7, 7]);
      expect(await original('?edited=false'), photo.data);
      await syncNow();
      expect((await appAssets()).keys, ['IMG_1.JPG']);
      expect((await appAssets())['IMG_1.JPG'].isEdited, isTrue);

      expect((await call({'id': id(), 'recipe': recipe.toJson()})).statusCode, 409);
      expect((await call({'id': id(), 'recipe': const EditRecipe().toJson()})).statusCode, 409);
      expect(server.library.notes.photo(entry, 'edits'), {'version': 9, 'grain': 0.5});
      expect((await call({'id': id(), 'recipe': recipe.toJson(), 'replace': true})).statusCode, 200);
      await sent(1, () => finished.trashed);
      expect(pictures().single.data, [0xFF, 0xD8, 90]);
    });

    test('an edit that can’t be made is not kept', () async {
      edit = (_, _, _) async => false;
      expect((await call({'id': id(), 'recipe': recipe.toJson()})).statusCode, 415);
      expect(jsonDecode((await call({'id': id()})).body)['recipe'], isNull);
      expect(Directory('${directory.path}/edited').listSync(), isEmpty);
    });

    test('two edits of the same photo at once both get their picture', () async {
      const other = EditRecipe(rotation: 180);
      final started = [Completer<void>(), Completer<void>()];
      final goOn = Completer<void>();
      edit = (original, recipe, path) async {
        await File(path).writeAsBytes([0xFF, 0xD8, recipe.rotation]);
        started[recipe.rotation == 90 ? 0 : 1].complete();
        await goOn.future;
        return true;
      };
      final first = call({'id': id(), 'recipe': recipe.toJson()});
      await started[0].future;
      final second = call({'id': id(), 'recipe': other.toJson()});
      await started[1].future;
      goOn.complete();
      expect([(await first).statusCode, (await second).statusCode], [200, 200]);
      expect(await original('?edited=true'), anyOf(equals([0xFF, 0xD8, 90]), equals([0xFF, 0xD8, 180])));
    });

    test('a hidden photo can’t be reached through it while the folder is closed', () async {
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(ids: [id()], visibility: const Optional.present(openapi.AssetVisibility.locked)),
      );
      expect((await call({'id': id()})).statusCode, 401);
      expect((await call({'id': id(), 'recipe': recipe.toJson()})).statusCode, 401);
      expect(made, isEmpty);
    });
  });

  group('what is on the pictures', () {
    late FakeLooker eyes;
    late SmartIndex index;

    PhonePhoto here(int first) => (
      id: '$first',
      checksum: base64Encode(sha256.convert([first, 9, 9]).bytes),
      name: 'here$first.jpg',
      size: 3,
      isVideo: false,
      taken: DateTime.utc(2026, 12, 20, first),
      latitude: null,
      longitude: null,
      folder: 'Camera',
      width: 300,
      height: 400,
      length: null,
      isFavorite: false,
      isLive: false,
      isExcluded: false,
      camera: null,
    );

    setUp(() async {
      eyes = looker = FakeLooker();
      isFree = true;
      final phoneFolder = drime.folder('iPhone', drime.folder('Camera uploads'));
      void photo(int first, String name) => drime.file(name, phoneFolder, [first, 9, 9], pictured: true)
        ..picture = Uint8List.fromList([first])
        ..metadata = null;
      for (var i = 1; i <= 6; i++) {
        photo(i, 'p$i.jpg');
      }
      eyes.pictures.addAll({
        for (var i = 1; i <= 4; i++)
          i: seen(
            kind: i,
            faces: [seenFace(1, seed: i)],
          ),
        5: seen(kind: 5, text: ['HOTEL SUNRISE', 'Total 184.50']),
        6: seen(kind: 5),
      });
      eyes.sentences['a photo of something red'] = direction(5);
      await server.stop();
      await startServer();
    });

    Future<void> look() async {
      await syncNow();
      index = server.index!;
      await index.run();
      await syncNow();
    }

    Future<List<String>> smart(Map<String, Object?> body) async {
      final response = await client.post(uri('/api/search/smart'), body: jsonEncode(body));
      return [
        for (final item in jsonDecode(response.body)['assets']['items'] as List) item['originalFileName'] as String,
      ];
    }

    test('people reach the app, get a name and a picture, and go when they are merged or hidden', () async {
      await look();
      expect((index.progress.all, index.progress.done), (6, 6));
      final people = await ctx.db.peopleDatabaseRepository.watchAll().first;
      expect(people, hasLength(1));
      final id = people.single.id;
      final picture = await client.get(uri('/api/people/$id/thumbnail'));
      expect((picture.statusCode, picture.headers['content-type']), (200, 'image/jpeg'));
      expect(phone.portraits.single, hasLength(4));
      final update = PersonUpdateDto(
        name: const Optional.present('Anna'),
        birthDate: Optional.present(DateTime.utc(1990, 5, 6)),
      );
      final person = await api.peopleApi.updatePerson(id, update);
      expect(person?.name, 'Anna');
      await syncNow();
      final anna = (await ctx.db.peopleDatabaseRepository.watchAll().first).single;
      expect((anna.name, anna.birthDate?.toUtc()), ('Anna', DateTime.utc(1990, 5, 6)));
      expect(await smart({'query': 'anna'}), hasLength(4));

      final first = DrimeServer.assetId(drime.files.values.firstWhere((file) => file.name == 'p1.jpg').id);
      await client.post(
        uri('/api/drime/people/$id/remove'),
        body: jsonEncode({
          'assetIds': [first],
        }),
      );
      await syncNow();
      expect(await ctx.db.peopleDatabaseRepository.watchPeopleForAsset(first).first, isEmpty);
      expect(await smart({'query': 'anna'}), hasLength(3));

      await api.peopleApi.updatePerson(id, PersonUpdateDto(isHidden: const Optional.present(true)));
      await syncNow();
      expect(await ctx.db.peopleDatabaseRepository.watchAll().first, isEmpty);
    });

    test('a person is a favorite, has a chosen picture that a hidden photo never is, and can be asked about', () async {
      // on one photo only: nobody yet
      eyes.pictures[6] = seen(kind: 6, faces: [seenFace(7, seed: 6)]);
      await look();
      final id = (await ctx.db.peopleDatabaseRepository.watchAll().first).single.id;
      String photo(String name) => DrimeServer.assetId(drime.files.values.firstWhere((file) => file.name == name).id);
      Future<Map<String, dynamic>> ask(String what, [Map<String, Object?> body = const {}]) async {
        final response = await client.post(uri('/api/drime/people/$what'), body: jsonEncode(body));
        expect(response.statusCode, 200);
        return jsonDecode(response.body);
      }

      int cover() => index.faceOf(id)!.photo;
      final before = cover();
      final other = ['p1.jpg', 'p2.jpg']
          .map((name) => drime.files.values.firstWhere((file) => file.name == name).id)
          .firstWhere((entry) => entry != before);
      final answer = await api.peopleApi.updatePerson(
        id,
        PersonUpdateDto(
          isFavorite: const Optional.present(true),
          featureFaceAssetId: Optional.present(DrimeServer.assetId(other)),
        ),
      );
      expect(answer!.isFavorite.orElse(null), true);
      expect(cover(), other);
      await syncNow();
      expect((await ctx.db.peopleDatabaseRepository.watchAll().first).single.isFavorite, true);
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(
          ids: [DrimeServer.assetId(other)],
          visibility: const Optional.present(openapi.AssetVisibility.locked),
        ),
      );
      expect(cover(), isNot(other));
      final hidden = index.store.faces(entry: other).firstOrNull;
      if (hidden != null) {
        expect((await client.get(uri('/api/drime/people/faces/${hidden.id}'))).statusCode, 404);
      }

      // somebody says that it is the same person after all
      final face = index.store.faces().singleWhere((face) => face.person == null);
      expect((await client.get(uri('/api/drime/people/faces/${face.id}'))).statusCode, 200);
      expect((await ask('$id/review'))['matches'], isEmpty);
      await ask('$id/answer', {
        'isThem': true,
        'faces': [face.id],
      });
      await syncNow();
      expect(await ctx.db.peopleDatabaseRepository.watchPeopleForAsset(photo('p6.jpg')).first, hasLength(1));
      expect((await ask('$id/alike'))['people'], isEmpty);
      expect((await ask('groups'))['groups'], isEmpty);
    });

    test('names, kinds and times that are typed become filters; text on pictures can be told apart', () async {
      await look();
      final id = (await ctx.db.peopleDatabaseRepository.watchAll().first).single.id;
      await api.peopleApi.updatePerson(id, PersonUpdateDto(name: const Optional.present('Anna')));
      Future<Map<String, dynamic>> offer(Map<String, Object?> body) async {
        final response = await client.post(uri('/api/drime/offer'), body: jsonEncode(body));
        return jsonDecode(response.body);
      }

      List<String> names(Object? list) => [for (final one in list! as List) '${one['type']} ${one['name']}'];

      // red is what 5 and 6 look like, and Anna is on neither
      expect(await smart({'query': 'something red'}), unorderedEquals(['p5.jpg', 'p6.jpg']));
      expect(await smart({'query': 'Anna something red'}), isEmpty);
      expect(await smart({'query': "Anna's photos"}), hasLength(4));
      expect(await smart({'query': 'anna ${DateTime.now().year + 5}'}), isEmpty);
      // the text is found first, and alone
      expect((await smart({'query': 'the sunrise'})).first, 'p5.jpg');
      expect(
        await smart({
          'query': 'the sunrise',
          'tagIds': ['text'],
        }),
        ['p5.jpg'],
      );
      final count = await client.post(uri('/api/drime/count-text'), body: jsonEncode({'query': 'sunrise'}));
      expect(jsonDecode(count.body), {'count': 1});
      expect(
        await smart({
          'query': 'sunrise',
          'tagIds': ['kind:screenshots'],
        }),
        isEmpty,
      );
      expect(
        await smart({
          'query': 'sunrise',
          'tagIds': ['some tag'],
        }),
        isEmpty,
      );
      expect(
        await smart({
          'query': 'sunrise',
          'tagIds': ['near:1,2,3'],
        }),
        isEmpty,
      );

      expect(names((await offer({}))['offers']), contains('person Anna'));
      final typed = await offer({'query': 'an'});
      expect(names(typed['offers']), contains('person Anna'));
      expect(names(typed['found']), ['person Anna']);
      final folder = await offer({'query': 'iph'});
      expect(names(folder['found']), contains('folder iPhone'));

      await api.peopleApi.updatePerson(id, PersonUpdateDto(isHidden: const Optional.present(true)));
      expect(names((await offer({'query': 'an'}))['offers']), isEmpty);
      expect(names((await offer({}))['offers']), isNot(contains('person Anna')));
    });

    test('the text of a picture on the screen is read, and nothing of it is kept', () async {
      Future<http.Response> read(int first, {int width = 2, int height = 1}) =>
          client.post(uri('/api/drime/text?width=$width&height=$height'), body: [first, ...List.filled(7, 0)]);
      await syncNow();
      final response = await read(5);
      expect(response.statusCode, 200);
      final lines = jsonDecode(response.body)['lines'] as List;
      expect([for (final line in lines) line['text']], ['HOTEL SUNRISE', 'Total 184.50']);
      expect(lines.first['corners'], hasLength(8));
      expect(server.index!.store.done(), isEmpty);
      expect((await read(5, width: 3)).statusCode, 400);
      expect((await read(5, width: 0)).statusCode, 400);
      // nothing can be read
      expect((await read(99)).statusCode, 500);
    });

    test('featured photos: nothing unwanted, hidden or not looked at yet', () async {
      Future<List<String>> featured([Map<String, Object?> body = const {}]) async {
        final response = await client.post(uri('/api/drime/featured'), body: jsonEncode(body));
        return [
          for (final id in jsonDecode(response.body)['ids'] as List? ?? const [])
            drime.files.values.firstWhere((file) => DrimeServer.assetId(file.id) == id).name,
        ]..sort();
      }

      String id(String name) => DrimeServer.assetId(drime.files.values.firstWhere((file) => file.name == name).id);

      eyes.sentences['a photo of a letter'] = direction(2);
      await syncNow();
      expect(await featured(), isEmpty);
      // 2 looks like a letter, and 5 is full of text
      eyes.pictures[5] = seen(kind: 5, text: [for (var i = 0; i < 6; i++) 'line $i']);
      await look();
      expect(await featured(), ['p1.jpg', 'p3.jpg', 'p4.jpg', 'p6.jpg']);
      // somebody the person doesn't want to be reminded of
      final person = (await ctx.db.peopleDatabaseRepository.watchAll().first).single.id;
      Future<List<dynamic>> quiet(bool isOn) async => jsonDecode(
        (await client.post(uri('/api/drime/quiet'), body: jsonEncode({'person': person, 'on': isOn}))).body,
      )['people'];
      expect(await quiet(true), [person]);
      expect(await featured(), ['p6.jpg']);
      expect(await quiet(false), isEmpty);
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(ids: [id('p1.jpg')], visibility: const Optional.present(openapi.AssetVisibility.locked)),
      );
      await featured({
        'remove': [id('p3.jpg')],
      });
      expect(await featured(), ['p4.jpg', 'p6.jpg']);
      final album = await api.albumsApi.createAlbum(
        CreateAlbumDto(albumName: 'Screens', assetIds: Optional.present([id('p6.jpg')])),
      );
      await api.albumsApi.updateAlbumInfo(album!.id, UpdateAlbumDto(isActivityEnabled: const Optional.present(true)));
      expect(await featured(), ['p4.jpg']);
      await server.stop();
      await startServer();
      await syncNow();
      expect(await featured(), ['p4.jpg']);
    });

    test('media types and utilities: only those that have photos, and none of what is hidden', () async {
      Future<Map<String, dynamic>> ask([Map<String, Object?> body = const {}]) async =>
          jsonDecode((await client.post(uri('/api/drime/categories'), body: jsonEncode(body))).body)
              as Map<String, dynamic>;
      Future<Map<String, dynamic>> kinds() async => (await ask())['kinds'] as Map<String, dynamic>;
      Future<List<String>> photos(String kind) async => [
        for (final id in (await ask({'kind': kind}))['ids'] as List)
          drime.files.values.firstWhere((file) => DrimeServer.assetId(file.id) == id).name,
      ]..sort();
      String id(String name) => DrimeServer.assetId(drime.files.values.firstWhere((file) => file.name == name).id);

      final phoneFolder = drime.files.values.firstWhere((file) => file.folder && file.name == 'iPhone');
      drime.file('Screenshot_1.png', phoneFolder, [7, 9, 9], pictured: true).metadata = null;
      eyes.sentences['a photo of a QR code'] = direction(2);
      eyes.pictures[3] = seen(kind: 3, text: ['Milk 2.50', 'Bread 1.20', 'Total 3.70', 'Cash 5.00']);
      await look();
      expect((await kinds())..remove('recentlySaved'), {'screenshots': 1, 'receipts': 1, 'qrCodes': 1});
      expect(await photos('screenshots'), ['Screenshot_1.png']);
      expect(await photos('receipts'), ['p3.jpg']);
      expect(await photos('qrCodes'), ['p2.jpg']);
      expect(await photos('selfies'), isEmpty);
      expect(await photos('nonsense'), isEmpty);

      // assistants hear the same of each photo
      final rows = (await server.agentHost.catalog(const AgentSharing(), {}))!.rows;
      List<String> kindsOf(String name) => rows.singleWhere((row) => row.name == name).kinds;
      expect(kindsOf('Screenshot_1.png'), contains('screenshot'));
      expect(kindsOf('p3.jpg'), contains('receipt'));
      expect(kindsOf('p2.jpg'), contains('qr code'));

      await ask({
        'viewed': [id('p1.jpg')],
      });
      await ask({
        'shared': [id('p4.jpg'), id('p3.jpg')],
      });
      await server.stop();
      await startServer();
      expect(await photos('recentlyViewed'), ['p1.jpg']);
      expect(await photos('recentlyShared'), ['p3.jpg', 'p4.jpg']);

      await ask({'clear': 'recentlyShared'});
      expect(await photos('recentlyShared'), isEmpty);
      await ask({
        'shared': [id('p4.jpg'), id('p3.jpg')],
      });

      await syncNow();
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(
          ids: [id('p1.jpg'), id('p3.jpg')],
          visibility: const Optional.present(openapi.AssetVisibility.locked),
        ),
      );
      expect((await kinds())..remove('recentlySaved'), {'screenshots': 1, 'qrCodes': 1, 'recentlyShared': 1});
    });

    test('search by a sentence, by text, by person and by another photo', () async {
      await look();
      expect(await smart({'query': 'something red'}), unorderedEquals(['p5.jpg', 'p6.jpg']));
      expect(await smart({'query': 'hotel 184'}), ['p5.jpg']);
      expect(await smart({'query': 'p3'}), ['p3.jpg']);
      final fifth = DrimeServer.assetId(drime.files.values.firstWhere((file) => file.name == 'p5.jpg').id);
      expect(await smart({'queryAssetId': fifth}), unorderedEquals(['p5.jpg', 'p6.jpg']));
      final person = (await ctx.db.peopleDatabaseRepository.watchAll().first).single.id;
      expect(
        await smart({
          'query': 'something red',
          'personIds': [person],
        }),
        isEmpty,
      );
      final byPerson = await api.searchApi.searchAssets(MetadataSearchDto(personIds: Optional.present([person])));
      expect(byPerson?.assets.items, hasLength(4));
      final byText = await api.searchApi.searchAssets(MetadataSearchDto(ocr: const Optional.present('sunrise')));
      expect(byText?.assets.items.single.originalFileName, 'p5.jpg');
      final lines = await ctx.db.ocrRepository.get(fifth);
      expect(lines.map((line) => line.text), ['HOTEL SUNRISE', 'Total 184.50']);
      final features = await api.serverInfoApi.getServerFeatures();
      expect((features?.smartSearch, features?.facialRecognition, features?.ocr), (true, true, true));
    });

    test('assistants see photos that are only on the phone, and are not told they are backed up', () async {
      final host = server.agentHost;
      Future<AgentCatalog> catalog() async => (await host.catalog(const AgentSharing(pictures: 100), {}))!;
      Future<(Object?, Object?)> totals() async {
        final all = await catalog();
        final index = all.index(generation: 1, now: now, app: 'test')['totals']! as Map;
        return (index['items'], index['backed_up']);
      }

      phone.only = [here(11)];
      await look();
      final name = 'l${sha256.convert([11, 9, 9])}';
      final row = (await catalog()).rows.singleWhere((row) => row.id == name);
      expect((row.isOnPhone, row.isBackedUp), (true, false));
      expect(await totals(), (7, 6));
      expect(host.visible, contains(name));
      expect(await host.picture(name), isNotNull);
      // nothing can be changed on it yet
      expect((host.current(name), host.isOnlyOnPhone(name)), (null, true));

      // backed up: it has the name of its file now, and the one from before still works
      final folder = drime.files.values.firstWhere((file) => file.folder && file.name == 'iPhone');
      final file = drime.file('here11.jpg', folder, [11, 9, 9], pictured: true)..metadata = null;
      now = now.add(const Duration(hours: 1));
      await look();
      final ids = (await catalog()).rows.map((row) => row.id);
      expect(ids, contains('p${file.id}'));
      expect(ids, isNot(contains(name)));
      expect(await totals(), (7, 7));
      expect(host.visible, contains(name));
      expect((host.current(name), host.isOnlyOnPhone(name)), ('p${file.id}', false));

      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(
          ids: [DrimeServer.assetId(file.id)],
          visibility: const Optional.present(openapi.AssetVisibility.locked),
        ),
      );
      expect(host.visible, isNot(contains(name)));
      expect((host.current(name), host.isOnlyOnPhone(name)), (null, false));
    });

    test('photos that are only on the phone are found too, and not looked at again once they are backed up', () async {
      eyes.pictures[11] = seen(kind: 11, faces: [seenFace(1, seed: 11)], text: ['Parking level 7']);
      eyes.pictures[12] = seen(kind: 5);
      phone.only = [here(11), here(12)];
      await look();
      expect(eyes.looked, containsAll([11, 12]));
      expect((index.progress.all, index.progress.done), (8, 8));
      expect(await smart({'query': 'something red'}), unorderedEquals(['p5.jpg', 'p6.jpg', 'here12.jpg']));
      expect(await smart({'query': 'parking'}), ['here11.jpg']);
      // before the app knows what Drime has, a photo hidden there would look the same
      await client.delete(uri('/api/sync/ack'));
      expect(await smart({'query': 'parking'}), isEmpty);
      await look();
      expect(await smart({'query': 'parking'}), ['here11.jpg']);

      final faces = ctx.db.select(ctx.db.assetFaceEntity);
      expect((await faces.get()).where((face) => face.assetId == SmartIndex.phoneId(here(11).checksum)), hasLength(1));
      final person = (await ctx.db.peopleDatabaseRepository.watchAll().first).single.id;
      expect(
        await smart({
          'query': 'parking',
          'personIds': [person],
        }),
        ['here11.jpg'],
      );

      // backed up: the same photo, now in Drime
      eyes.looked.clear();
      final folder = drime.files.values.firstWhere((file) => file.folder && file.name == 'iPhone');
      final file = drime.file('here11.jpg', folder, [11, 9, 9], pictured: true)..metadata = null;
      now = now.add(const Duration(hours: 1));
      await look();
      expect(eyes.looked, isEmpty);
      expect(await smart({'query': 'parking'}), ['here11.jpg']);
      final found = (await faces.get()).where((face) => face.personId == person);
      expect(found.map((face) => face.assetId), contains(DrimeServer.assetId(file.id)));
      expect(found.where((face) => SmartIndex.isPhoneId(face.assetId)), isEmpty);

      // hidden, while its file is still on the phone
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(
          ids: [DrimeServer.assetId(file.id)],
          visibility: const Optional.present(openapi.AssetVisibility.locked),
        ),
      );
      expect(await smart({'query': 'parking'}), isEmpty);
      // gone from the phone: nothing stays of it
      phone.only = [];
      await client.post(uri('/api/drime/phone'));
      expect(await smart({'query': 'something red'}), unorderedEquals(['p5.jpg', 'p6.jpg']));
      phone.photos['another'] = 1;
      await index.run();
      expect(index.store.phonePhotos(), isEmpty);
    });

    test('faces are looked for only with a yes, and everything about people can be deleted', () async {
      Future<Map<String, dynamic>> people([String action = 'state', bool isKept = false]) async =>
          jsonDecode(
                (await client.post(
                  uri('/api/drime/people-copy'),
                  body: jsonEncode({'action': action, 'isKept': isKept}),
                )).body,
              )
              as Map<String, dynamic>;
      Future<int> known() async {
        await syncNow();
        return (await ctx.db.select(ctx.db.personEntity).get()).length;
      }

      await server.stop();
      mayFindPeople = null;
      await File('${directory.path}/smart-7.sqlite').delete().catchError((_) => File(''));
      await startServer();
      await look();
      expect(await people(), containsPair('isAllowed', null));
      expect(index.store.faces(), isEmpty);
      expect(await known(), 0);
      expect(await smart({'query': 'hotel'}), ['p5.jpg'], reason: 'everything else is found');
      expect(index.progress.done, 6);

      // a yes: they are looked at again, and nothing goes to Drime
      eyes.looked.clear();
      expect(await people('allow'), allOf(containsPair('isAllowed', true), containsPair('isKept', false)));
      await index.run();
      expect(eyes.looked, hasLength(6));
      expect(await known(), 1);

      // a no: who is known stays, and new photos are looked at without faces
      expect(await people('refuse'), allOf(containsPair('isAllowed', false), containsPair('isAnyoneKnown', true)));
      await index.run();
      expect(eyes.looked, hasLength(6));
      expect(await known(), 1);

      expect(await people('forget'), allOf(containsPair('isAllowed', false), containsPair('isAnyoneKnown', false)));
      await index.run();
      expect(await known(), 0);
      expect(index.store.faces(), isEmpty);
      expect(await smart({'query': 'hotel'}), ['p5.jpg']);
      expect(eyes.looked, hasLength(6));

      // and from the start once more
      await people('allow');
      await index.run();
      expect(await known(), 1);
    });

    test('hidden photos are not looked at, and leave no people or text behind', () async {
      await look();
      final ids = [
        for (final file in drime.files.values)
          if (!file.folder && file.name != 'p6.jpg') DrimeServer.assetId(file.id),
      ];
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(ids: ids, visibility: const Optional.present(openapi.AssetVisibility.locked)),
      );
      await syncNow();
      expect(await ctx.db.select(ctx.db.personEntity).get(), isEmpty);
      expect(await ctx.db.select(ctx.db.assetFaceEntity).get(), isEmpty);
      expect(await ctx.db.select(ctx.db.assetOcrEntity).get(), isEmpty);
      expect(await smart({'query': 'hotel'}), isEmpty);
      eyes.looked.clear();
      await server.stop();
      await File('${directory.path}/smart-7.sqlite').delete().catchError((e) => File(''));
      await startServer();
      await server.index?.run();
      expect(eyes.looked.where((first) => first != 6), isEmpty);
    });

    test('on battery only some a day, and never when hot or saving; without Wi-Fi only photos of the phone', () async {
      now = DateTime.utc(2026, 6, 10);
      phone.isHot = true;
      await look();
      expect(eyes.looked, isEmpty);
      phone
        ..isHot = false
        ..isSaving = true;
      await index.run();
      expect(eyes.looked, isEmpty);
      phone.isSaving = false;
      isFree = false;
      final third = server.library.items.firstWhere((item) => item.entry.name == 'p3.jpg');
      phone.photos[third.checksum] = 3;
      await index.run();
      expect(eyes.looked, [3]);
      isFree = true;
      phone.isCharging = false;
      File('${directory.path}/smart-day.json').writeAsStringSync(jsonEncode({'day': '2026-06-10', 'count': 198}));
      await index.run();
      expect(eyes.looked, hasLength(3));
      expect(index.progress.wait, SmartWait.charger, reason: 'enough for one day');
      now = DateTime.utc(2026, 7, 10);
      await index.run();
      expect(eyes.looked, hasLength(3), reason: 'on battery only photos of the last weeks');
      now = DateTime.utc(2026, 6, 11);
      phone.isOpen = false;
      await index.run();
      expect(eyes.looked, hasLength(3), reason: 'on battery only with the app open');
      phone.isOpen = true;
      await index.run();
      expect(eyes.looked, hasLength(6));
      // seen small before, now the photo itself is on the phone
      phone.photos[server.library.items.firstWhere((item) => item.entry.name == 'p6.jpg').checksum] = 6;
      await index.run();
      await index.run();
      expect(eyes.looked, hasLength(7));
    });

    group('the copy in Drime', () {
      const one = '0b7c1c0e-6f0e-8a53-aa55-6c1f0e6f5a11';
      const two = '1b7c1c0e-6f0e-8a53-aa55-6c1f0e6f5a22';

      Future<Map<String, dynamic>> people([String action = 'state']) async =>
          jsonDecode((await client.post(uri('/api/drime/people-copy'), body: jsonEncode({'action': action}))).body)
              as Map<String, dynamic>;
      List<FakeFile> parts([String device = one]) => [
        for (final file in drime.files.values)
          if (!file.trashed && AnalysisParts.parse(file.name)?.device == device) file,
      ];
      String sha(int first) => sha256.convert([first, 9, 9]).toString();

      /// The app on [device], installed just now
      Future<void> install(String device) async {
        await server.stop();
        for (final file in directory.listSync().whereType<File>()) {
          if (file.path.contains('smart-') || file.path.contains('analysis-')) {
            await file.delete();
          }
        }
        deviceId = device;
        eyes.looked.clear();
        await startServer();
        index = server.index!;
      }

      setUp(() async {
        await syncNow();
        await install(one);
      });

      test('without a yes nothing about people goes there; the rest is found again at once', () async {
        await look();
        expect(await index.copy!.write(), true);
        final file = parts().single;
        expect(file.name, 'analysis-v2-$one-0001.deflate');
        expect(drime.path(file), 'Fotos/${file.name}');
        final part = AnalysisParts.unpack(file.data)!;
        expect((part['version'], part['part'], part['base']), (2, 1, true));
        expect(part['finds'], ['text']);
        expect(part['clipModel'], isNot('mobileclip'));
        expect(part.keys, isNot(contains('faceAlignment')));
        expect(AnalysisParts.hasPeople(part), false);
        final item = (part['items'] as Map)[sha(5)] as Map;
        expect(item, {
          'labels': isEmpty,
          'text': 'HOTEL SUNRISE\nTotal 184.50',
          'categories': isEmpty,
          'faces': 0,
          'version': 1,
          'boxes': hasLength(2),
          'edge': 500,
        });
        // nothing new: no other one
        expect(await index.copy!.write(), true);
        expect(parts(), hasLength(1));

        await install(one);
        phone.isHot = true;
        await look();
        expect(eyes.looked, isEmpty);
        expect(await smart({'query': 'something red'}), unorderedEquals(['p5.jpg', 'p6.jpg']));
        expect(await smart({'query': 'hotel 184'}), ['p5.jpg']);
        expect(index.progress.done, 0, reason: 'nobody has looked for faces yet');
        phone.isHot = false;
        await look();
        expect(eyes.looked, hasLength(6));
      });

      test('names and corrections are there again after a reinstall, and on another phone', () async {
        await look();
        await people('keep');
        final person = (await ctx.db.peopleDatabaseRepository.watchAll().first).single.id;
        await api.peopleApi.updatePerson(
          person,
          PersonUpdateDto(name: const Optional.present('Anna'), birthDate: Optional.present(DateTime.utc(1990, 5, 6))),
        );
        final fourth = server.library.items.firstWhere((item) => item.entry.name == 'p4.jpg').entry.id;
        await client.post(
          uri('/api/drime/people/$person/remove'),
          body: jsonEncode({
            'assetIds': [DrimeServer.assetId(fourth)],
          }),
        );
        expect(await index.copy!.write(), true);
        final part = AnalysisParts.unpack(parts().last.data)!;
        expect(part['finds'], ['text', 'faces']);
        final [said as Map] = part['people'] as List;
        expect((said['id'], said['name'], said['birthDate']), (person, 'Anna', '1990-05-06'));
        final time = DateTime.now().millisecondsSinceEpoch / 1000 - 978307200;
        expect(said['created'], closeTo(time, 400000000));

        for (final device in [one, two]) {
          await install(device);
          await look();
          await people('keep');
          await look();
          expect((await ctx.db.peopleDatabaseRepository.watchAll().first).single.name, 'Anna');
          final faces = index.store.faces(entry: fourth);
          expect(faces.single.person, null);
          expect(faces.single.notPeople, {person});
          expect(index.store.faces(person: person), hasLength(3));
        }
        // the other phone writes its own, and leaves those of the first one alone
        final before = parts().map((file) => file.id).toList();
        expect(await index.copy!.write(), true);
        expect(parts(two), isNotEmpty);
        expect(parts().map((file) => file.id), before);
      });

      test('a merged person and a name that was taken away do not come back', () async {
        eyes.pictures[4] = seen(kind: 4, faces: [seenFace(1, seed: 4), seenFace(2, seed: 4, x: 0.05)]);
        eyes.pictures[5] = seen(kind: 5, faces: [seenFace(2, seed: 5)]);
        eyes.pictures[6] = seen(kind: 5, faces: [seenFace(2, seed: 6)]);
        await look();
        await people('keep');
        final [first, second] = index.store.people().map((person) => person.id).toList();
        index.store
          ..change(first, now, name: 'Anna')
          ..change(second, now, name: 'Berta');
        expect(await index.copy!.write(), true);
        index.store
          ..merge(first, [second], now)
          ..change(first, now, name: '');
        // as if another device had written it
        final file = parts().last;
        drime.file(AnalysisParts.name(two, 1), drime.named('Fotos').single, file.data);
        now = now.add(const Duration(days: 2));
        await index.run();
        expect(index.store.people().single.name, '');
        expect(index.store.people().single.id, first);
      });

      test('after 20 parts there is one with everything, which keeps what only the parts know', () async {
        await look();
        await people('keep');
        for (var i = 0; i < 21; i++) {
          index.store.change(index.store.people().single.id, now, name: 'Name $i');
          expect(await index.copy!.write(), true);
          if (i == 5) {
            // gone from the library, and in the parts only
            index.store.forget([server.library.items.firstWhere((item) => item.entry.name == 'p6.jpg').entry.id]);
          }
        }
        final all = [for (final file in parts()) AnalysisParts.unpack(file.data)!];
        final base = all.where((part) => part['base'] == true).single;
        expect(all, hasLength(lessThan(5)));
        expect((base['items'] as Map).keys, containsAll([for (var i = 1; i <= 6; i++) sha(i)]));
        expect(((base['people'] as List).single as Map)['name'], startsWith('Name'));
      });

      test('a part that can’t be loaded or read is not replaced', () async {
        await look();
        expect(await index.copy!.write(), true);
        final folder = drime.named('Fotos').single;
        final broken = drime.file(AnalysisParts.name(one, 2), folder, [1, 2, 3]);
        File('${directory.path}/analysis-sent-7.json').deleteSync();
        drime.failures['file-entries/download/${parts().first.key}'] = List.filled(9, 500, growable: true);
        final count = drime.files.length;
        expect(await index.copy!.write(), false);
        expect(drime.files.length, count);
        drime.failures.clear();
        expect(await index.copy!.write(), true);
        expect(broken.trashed, false);
        expect(parts().map((file) => AnalysisParts.parse(file.name)!.part), unorderedEquals([2, 3]));
      });

      test('the newest list of people of a device counts, also when only an older part is read again', () async {
        final folder = drime.folder('Fotos');
        void part(int number, {required int photo, required List<String> names}) => drime.file(
          AnalysisParts.name(two, number),
          folder,
          AnalysisParts.pack({
            'version': 2,
            'device': two,
            'part': number,
            'base': number == 1,
            'items': {
              sha(photo): {
                'labels': <String, Object?>{},
                'text': '',
                'categories': <String>[],
                'faces': 0,
                'version': 1,
              },
            },
            'people': [
              for (final name in names) {'id': 'person-$name', 'name': name, 'created': 820000000.5},
            ],
          }),
        );
        part(1, photo: 1, names: ['Anna', 'Berta']);
        part(2, photo: 2, names: ['Anna']);
        drime.folder('Shared', folder);
        Iterable<String> named() => [
          for (final person in index.store.people())
            if (person.name.isNotEmpty) person.name,
        ];
        await people('keep');
        await look();
        expect(named(), ['Anna']);

        // one of the older part is looked for again, as a photo that was just added to the phone is
        index.store.forget([server.library.items.firstWhere((item) => item.entry.name == 'p1.jpg').entry.id]);
        now = now.add(const Duration(days: 2));
        await index.run();

        expect(named(), ['Anna']);
      });

      test('from an iPhone comes who is on a photo, not what its models see', () async {
        final face = seenFace(1);
        drime.file(
          AnalysisParts.name(two, 1),
          drime.folder('Fotos'),
          AnalysisParts.pack({
            'version': 2,
            'device': two,
            'part': 1,
            'base': true,
            'items': {
              for (final first in [1, 2])
                sha(first): {
                  'labels': {'beach': 0.8},
                  'text': 'from the iPhone',
                  'categories': <String>[],
                  'faces': 1,
                  'version': 1,
                },
            },
            'faces': {
              for (final first in [1, 2])
                sha(first): [
                  {
                    'x': face.x,
                    'y': face.y,
                    'w': face.width,
                    'h': face.height,
                    'q': 0.9,
                    'v': 'AAAA',
                    'k': 'ghostface1',
                    'p': 'person-$two',
                    'm': true,
                  },
                ],
            },
            'clip': {sha(1): 'AACAPwEC'},
            'people': [
              {'id': 'person-$two', 'name': 'Carla', 'hidden': false, 'favorite': false, 'created': 820000000.5},
            ],
            'faceAlignment': 3,
          }),
        );
        drime.folder('Shared', drime.folder('Fotos'));
        await people('keep');
        await look();
        expect(eyes.looked, hasLength(6));
        expect(await smart({'query': 'from the iPhone'}), isEmpty);
        expect(index.store.people().single.name, 'Carla');
        expect(index.store.faces(person: 'person-$two'), hasLength(4), reason: 'the others look like these two');
        final update = PersonUpdateDto(name: const Optional.present('Carla B'));
        expect((await api.peopleApi.updatePerson('person-$two', update))?.name, 'Carla B');
      });

      test('people are taken out of everything in Drime, for good, when somebody asks for it', () async {
        mayErase = true;
        await look();
        await people('keep');
        expect(await index.copy!.write(), true);
        expect((await people())['isThere'], true);
        final folder = drime.named('Fotos').single;
        drime.file(AnalysisParts.name(two, 3), folder, parts().last.data, mime: 'application/octet-stream');
        final older = drime.file('analysis-v1.lzfse', folder, [1, 2, 3]);
        final state = await people('erase');
        expect(state, {
          'isAllowed': true,
          'canFind': true,
          'isAnyoneKnown': true,
          'isPossible': true,
          'isKept': false,
          'isErasing': false,
          'isThere': false,
          'isOlderThere': true,
        });
        for (final device in [one, two]) {
          expect(parts(device), isNotEmpty);
          for (final file in parts(device)) {
            final part = AnalysisParts.unpack(file.data)!;
            expect(AnalysisParts.hasPeople(part), false);
            expect(part['items'], isNotEmpty);
          }
        }
        expect(drime.files.values.where((file) => file.trashed && AnalysisParts.parse(file.name) != null), isEmpty);
        expect(older.trashed, false);
        expect(index.store.people(), isNotEmpty, reason: 'those on this phone stay');
      });

      test('nothing is sent without Wi-Fi', () async {
        await look();
        isFree = false;
        expect(await index.copy!.write(), false);
        expect(parts().where((file) => AnalysisParts.unpack(file.data)!['part'] != 1), isEmpty);
      });
    });

    test('names stay when somebody signs out and in again', () async {
      await look();
      final id = (await ctx.db.peopleDatabaseRepository.watchAll().first).single.id;
      await api.peopleApi.updatePerson(id, PersonUpdateDto(name: const Optional.present('Anna')));
      await client.post(uri('/api/auth/logout'));
      expect((await api.serverInfoApi.getServerFeatures())?.smartSearch, false);
      await client.post(uri('/api/drime/token'), body: jsonEncode({'token': drime.access}));
      eyes.looked.clear();
      await look();
      expect((await ctx.db.peopleDatabaseRepository.watchAll().first).single.name, 'Anna');
      expect(eyes.looked, isEmpty);
    });
  });

  group('backup', () {
    test('a photo goes into the folder of this phone, with its date and place', () async {
      drime.folder('iPhone', drime.folder('Camera uploads'));
      final file = phoneFile('IMG_1.jpg', bytes(20000));
      final lines = await backUp(file);
      final stored = drime.named('IMG_1.jpg').single;
      expect(drime.path(stored), 'Camera uploads/Galaxy S25/IMG_1.jpg');
      expect(stored.data, file.readAsBytesSync());
      expect(stored.metadata?['exifData'], {
        'DateTimeOriginal': '2026-07-04T09:30:00.000Z',
        'latitude': 30.7,
        'longitude': 76.8,
        'ImageWidth': 4000,
        'ImageHeight': 3000,
      });
      expect(lines.last, {'id': DrimeServer.assetId(stored.id)});
      expect(lines.first, {'sent': 20000, 'total': 20000});

      await syncNow();
      expect((await appAssets())['IMG_1.jpg'].checksum, DrimeItem.toBase64(stored.sha));
    });

    test('a large video goes in parts, and arrives whole', () async {
      final file = phoneFile('VID.mp4', bytes(20 << 20));
      final lines = await backUp(file, album: 'Trip/2026');
      final stored = drime.named('VID.mp4').single;
      expect(drime.path(stored), 'Camera uploads/Galaxy S25/Trip-2026/VID.mp4');
      expect(listEquals(stored.data, file.readAsBytesSync()), true);
      expect(drime.asked('PUT storage/part'), 3);
      final sent = lines.where((line) => line['sent'] != null).map((line) => line['sent'] as int).toList();
      expect(sent, orderedEquals([...sent]..sort()));
      expect(sent.last, 20 << 20);
    });

    test('content that Drime has is not sent again', () async {
      final elsewhere = drime.file('old name.jpg', drime.folder('My pictures'), [1, 2, 3]);
      final lines = await backUp(phoneFile('IMG_1.jpg', [1, 2, 3]));
      expect(lines.last, {'id': DrimeServer.assetId(elsewhere.id)});
      expect(drime.asked('s3/'), 0);
      await syncNow();
      expect((await appAssets()).keys, ['old name.jpg']);

      now = now.add(const Duration(hours: 1));
      await syncNow();
      expect((await appAssets()).keys, ['old name.jpg'], reason: 'still known after the next listing');
      elsewhere.trashed = true;
      now = now.add(const Duration(hours: 1));
      await syncNow();
      final trashed = (await appAssets()).values.single;
      expect(trashed.deletedAt, isNot(null));
      expect(trashed.checksum, isNot(DrimeItem.toBase64(elsewhere.sha)), reason: 'in the trash it is no backup');
    });

    test('a hidden photo whose copy in Drime is damaged or gone is sent once more, and is hidden again', () async {
      final folder = drime.folder('Camera uploads');
      final damaged = drime.file('1.jpg', folder, [1]);
      final gone = drime.file('2.jpg', folder, [2]);
      final unhashed = drime.file('3.jpg', folder, [3])..hashed = false;
      final trashed = drime.file('4.jpg', folder, [4]);
      final fine = drime.file('5.jpg', folder, [5]);
      final all = [damaged, gone, unhashed, trashed, fine];
      await syncNow();
      await api.assetsApi.updateAssets(
        AssetBulkUpdateDto(
          ids: [for (final file in all) DrimeServer.assetId(file.id)],
          visibility: const Optional.present(openapi.AssetVisibility.locked),
        ),
      );
      drime.broken.addAll([damaged.id, unhashed.id]);
      drime.files.remove(gone.id);
      trashed.trashed = true;

      for (final (index, file) in all.indexed) {
        final lines = await backUp(phoneFile(file.name, [index + 1]), instead: DrimeServer.assetId(file.id));
        if (file == trashed) {
          expect(lines.last['status'], 410, reason: 'somebody deleted it');
        } else if (file == fine) {
          expect(lines.last['id'], DrimeServer.assetId(fine.id));
        } else {
          expect(lines.last['id'], isNot(DrimeServer.assetId(file.id)));
          final id = int.parse('${lines.last['id']}'.substring(24), radix: 16);
          expect(drime.files[id]!.data, [index + 1]);
          expect(server.library.item(id)!.isHidden, isTrue);
        }
      }
    });

    test('a file without a hash is compared by Drime', () async {
      final root = drime.folder('Camera uploads');
      drime.file('IMG_1.jpg', root, [1, 2, 3], hashed: false);
      drime.file('IMG_2.jpg', root, [4, 5, 6], hashed: false);
      await backUp(phoneFile('IMG_1.jpg', [1, 2, 3]));
      expect(drime.asked('s3/'), 0);
      await backUp(phoneFile('IMG_2.jpg', [9, 9, 9]));
      expect(drime.named('IMG_2.jpg'), hasLength(2));
    });

    test('an app that is killed right after the backup still knows what it sent', () async {
      await syncNow();
      await backUp(phoneFile('new.jpg', [1, 2, 3]));
      await sync.sync();
      expect(await appAssets(), contains('new.jpg'));
      // as the phone finds it after that: stopping in order would still write everything
      final left = {for (final file in directory.listSync().whereType<File>()) file.path: file.readAsBytesSync()};
      await server.stop();
      for (final file in directory.listSync().whereType<File>()) {
        file.deleteSync();
      }
      left.forEach((path, data) => File(path).writeAsBytesSync(data));
      await startServer();

      expect(await sync.sync(), isTrue);
      expect(await appAssets(), contains('new.jpg'));
    });

    test('what went to the trash elsewhere a moment ago, alone or with its folder, is no backup', () async {
      final month = drime.folder('2026-05', drime.folder('iPhone', drime.folder('Camera uploads')));
      final alone = drime.file('alone.jpg', month, [1]);
      drime.file('within.jpg', month, [2]);
      await server.library.refresh();
      alone.trashed = true;
      await backUp(phoneFile('alone.jpg', [1]));
      expect(drime.named('alone.jpg'), hasLength(2));

      now = now.add(const Duration(minutes: 3));
      expect(server.library.isFresh, isTrue);
      month.trashed = true;
      await backUp(phoneFile('within.jpg', [2]));
      expect(drime.named('within.jpg'), hasLength(2));

      // one that was never listed here
      final old = drime.folder('Old', drime.folder('Mine'));
      drime.file('old.jpg', old, [3]);
      old.trashed = true;
      now = now.add(const Duration(minutes: 3));
      await backUp(phoneFile('old.jpg', [3]));
      expect(drime.named('old.jpg'), hasLength(2));
    });

    test('copies in the trash and in shared albums are no backup', () async {
      drime.file('a.jpg', null, [1]).trashed = true;
      drime.file('b.jpg', drime.folder('Summer', drime.folder('Shared', drime.folder('Fotos'))), [2]);
      // in a folder of somebody else, before the app has read the shared albums
      await api.usersApi.getMyUser();
      final theirs = drime.folder('Party');
      drime.sharedWithMe.add(theirs.id);
      drime.file('c.jpg', theirs, [3]);
      for (final (index, name) in ['a.jpg', 'b.jpg', 'c.jpg'].indexed) {
        await backUp(phoneFile(name, [index + 1]));
        expect(drime.named(name), hasLength(2));
      }
    });

    group('hearts of the gallery', () {
      Future<Map<String, dynamic>> ask([Map<String, Object?> body = const {}]) async =>
          jsonDecode((await client.post(uri('/api/drime/hearts'), body: jsonEncode(body))).body)
              as Map<String, dynamic>;

      /// Tells what the gallery says; what it answers has to be changed there.
      Future<Object?> look(Map<String, bool> gallery, FakeFile file) async => (await ask({
        'hearts': [
          for (final MapEntry(:key, :value) in gallery.entries) [key, server.library.item(file.id)!.checksum, value],
        ],
      }))['wrong'];

      Object? word(FakeFile file) => server.library.notes.photo(server.library.item(file.id)!.entry, 'favorite');

      Future<void> tap(FakeFile file, {required bool isFavorite}) => api.assetsApi.updateAssets(
        AssetBulkUpdateDto(ids: [DrimeServer.assetId(file.id)], isFavorite: Optional.present(isFavorite)),
      );

      late FakeFile photo;

      setUp(() async {
        photo = drime.file('a.jpg', drime.folder('Galaxy S25', drime.folder('Camera uploads')), [1]);
        await syncNow();
      });

      test('go with the backup, and are in Drime with it', () async {
        final file = phoneFile('b.jpg', [2]);
        final checksum = base64Encode(sha256.convert([2]).bytes);
        final sent = await backUp(file, checksum: checksum, localId: '5', isFavorite: true);
        final entry = drime.files[int.parse((sent.last['id'] as String).substring(24), radix: 16)]!;
        expect(word(entry), true);
        await server.library.share();
        expect(server.library.hasUnsent, false);
        expect(
          utf8.decode(drime.named('fotos-android.json').singleWhere((file) => !file.trashed).data),
          contains('"favorite":[true,'),
        );
        // taken away in the gallery before the first look
        expect(await look({'5': false}, entry), isEmpty);
        expect(word(entry), false);
      });

      test('one that is there before the first look is taken over; none takes nothing away', () async {
        expect(await look({'1': false}, photo), isEmpty);
        expect(word(photo), null);
        expect(await look({'1': true}, photo), isEmpty);
        expect(word(photo), true);

        final other = drime.file('b.jpg', drime.named('Galaxy S25').single, [2]);
        now = now.add(const Duration(hours: 1));
        await server.library.refresh(force: true);
        await tap(other, isFavorite: true);
        expect(await look({'2': false}, other), {'2': true}, reason: 'set in the app');
        expect(word(other), true);
      });

      test('a later change in the gallery counts, also after a restart', () async {
        await look({'1': true}, photo);
        await server.stop();
        await startServer();
        expect(await look({'1': false}, photo), isEmpty);
        expect(word(photo), false);
        expect(await look({'1': true}, photo), isEmpty);
        expect(word(photo), true);
      });

      test('a later change in the app counts, and goes into the gallery once', () async {
        await look({'1': true}, photo);
        await tap(photo, isFavorite: false);
        expect((await ask())['checksums'], [server.library.item(photo.id)!.checksum]);
        expect(await look({'1': true}, photo), {'1': false});
        await ask({
          'wrote': {'1': false},
        });
        // the phone's own listing is behind
        expect(await look({'1': true}, photo), isEmpty);
        expect(word(photo), false);
        await tap(photo, isFavorite: true);
        expect(await look({'1': true}, photo), {'1': true});
        await ask({
          'wrote': {'1': true},
        });
        expect(await look({'1': true}, photo), isEmpty);
        expect(word(photo), true);
      });

      test('a copy of the photo without a heart takes none away', () async {
        expect(await look({'1': true, '2': false}, photo), {'2': true});
        expect(await look({'1': false, '2': true}, photo), {'1': true});
        expect(word(photo), true);
      });

      test('signing out forgets them', () async {
        await look({'1': true}, photo);
        await api.authenticationApi.logout();
        expect((await ask())['ids'], isEmpty);
      });
    });

    test('a taken name gets a number instead of replacing the other file', () async {
      final folder = drime.folder('Galaxy S25', drime.folder('Camera uploads'));
      final other = drime.file('IMG_1.jpg', folder, [1]);
      await device('look');
      await device('answer', {'folder': '/Galaxy S25'});
      await backUp(phoneFile('IMG_1.jpg', [2]));
      expect(other.data, [1]);
      expect(drime.named('IMG_1 (1).jpg').single.data, [2]);
    });

    test('a name that another device took after the folder was first used is seen by the next run', () async {
      await backUp(phoneFile('IMG_1.jpg', [1]));
      final other = drime.file('IMG_2.jpg', drime.named('Galaxy S25').single, [2]);
      now = now.add(const Duration(minutes: 2));
      await backUp(phoneFile('IMG_2.jpg', [3]));
      expect(other.data, [2]);
      expect(drime.named('IMG_2 (1).jpg').single.data, [3]);
    });

    test('a shared file: the day and the place are from the file, and without them nothing is made up', () async {
      Future<FakeFile> share(String fixture) async {
        final file = File('test/drime/fixtures/$fixture').copySync('${directory.path}/shared-$fixture');
        final modified = DateTime.utc(2026, 7, 4).millisecondsSinceEpoch;
        final body = jsonEncode({
          'path': file.path,
          'name': fixture,
          'album': 'Shared',
          'modified': modified,
          'job': '1',
        });
        final answer = await client.post(uri('/api/drime/backup'), body: body);
        expect(answer.body, contains('"id"'));
        return drime.named(fixture).single;
      }

      final plain = await share('plain.jpg');
      expect(drime.path(plain), endsWith('/Shared/plain.jpg'));
      expect(plain.metadata?['exifData'], {'ImageWidth': 120, 'ImageHeight': 80});
      expect(plain.metadata?['lastModified'], DateTime.utc(2026, 7, 4).millisecondsSinceEpoch);
      final photo = await share('photo.jpg');
      final exif = photo.metadata?['exifData'] as Map;
      expect(exif['latitude'], closeTo(30.7046, 0.001));
      final taken = (await DrimeDetailsStore.readFile(File('test/drime/fixtures/photo.jpg'))).taken;
      expect(exif['DateTimeOriginal'], taken?.toUtc().toIso8601String());
    });

    test('a newer edit takes the place of the last one, the first version stays', () async {
      String id(FakeFile file) => DrimeServer.assetId(file.id);
      Future<List<String>> appAlbum(String album) async => [
        for (final row in await ctx.db.select(ctx.db.remoteAlbumAssetEntity).get())
          if (row.albumId == album) row.assetId,
      ];
      Future<FakeFile> version(int content, {Object? of, bool isUsed = false}) async {
        final sent = await backUp(
          phoneFile('IMG_1.jpg', [content]),
          album: 'Trip',
          editOf: of as String?,
          isPreviousUsed: isUsed,
        );
        return drime.files.values.firstWhere((file) => id(file) == sent.last['id']);
      }

      final first = await version(1);
      await syncNow();
      await api.assetsApi.updateAsset(id(first), UpdateAssetDto(isFavorite: const Optional.present(true)));
      final album = (await api.albumsApi.createAlbum(
        CreateAlbumDto(albumName: 'A', assetIds: Optional.present([id(first)])),
      ))!.id;

      final edit = await version(2, of: id(first));
      expect(drime.path(edit), endsWith('/Trip/IMG_E1.jpg'));
      expect(first.trashed, isFalse);
      await syncNow();
      expect(await appAlbum(album), [id(edit)]);
      expect((await ctx.db.select(ctx.db.stackEntity).getSingle()).primaryAssetId, id(edit));
      expect((await appAssets())['IMG_E1.jpg'].isFavorite, isTrue);

      final again = await version(3, of: id(edit));
      expect(again.name, startsWith('IMG_E1'));
      expect((first.trashed, edit.trashed, again.trashed), (false, true, false));
      await syncNow();
      expect(await appAlbum(album), [id(again)]);
      expect((await ctx.db.select(ctx.db.stackEntity).getSingle()).primaryAssetId, id(again));

      // another photo on the phone is still the same as this version
      final third = await version(4, of: id(again), isUsed: true);
      expect((again.trashed, third.trashed), (false, false));

      // the first version came back: it is there already and shows again
      expect(await version(1, of: id(third)), first);
      await syncNow();
      expect((await ctx.db.select(ctx.db.stackEntity).getSingle()).primaryAssetId, id(first));
      expect(third.trashed, isFalse);
    });

    test('an edit of a photo that was deleted in Drime is a photo of its own', () async {
      final sent = await backUp(phoneFile('IMG_1.jpg', [1]));
      drime.named('IMG_1.jpg').single.trashed = true;
      now = now.add(const Duration(hours: 1));
      await syncNow();
      await backUp(phoneFile('IMG_1.jpg', [2]), editOf: sent.last['id'] as String);
      expect(drime.named('IMG_1.jpg').where((file) => !file.trashed), hasLength(1));
    });

    test('a run does not wait for all of Drime to be listed again', () async {
      await backUp(phoneFile('IMG_1.jpg', [1]));
      now = now.add(const Duration(hours: 1));
      drime.calls.clear();
      await backUp(phoneFile('IMG_2.jpg', [2]));
      expect(drime.named('IMG_2.jpg'), hasLength(1));
      expect(drime.calls.where((call) => call.contains('deletedOnly')), isEmpty);
    });

    test('many at once: every folder once, every file once', () async {
      await Future.wait([
        for (var i = 0; i < 20; i++) backUp(phoneFile('$i.jpg', [i ~/ 2, 7]), album: 'A${i % 3}', name: 'same.jpg'),
      ]);
      expect(
        drime.files.values.where((file) => file.folder).map(drime.path),
        unorderedEquals([
          'Camera uploads',
          'Camera uploads/Galaxy S25',
          'Camera uploads/Galaxy S25/A0',
          'Camera uploads/Galaxy S25/A1',
          'Camera uploads/Galaxy S25/A2',
        ]),
      );
      expect(
        drime.named('same.jpg').length + drime.files.values.where((file) => file.name.startsWith('same (')).length,
        10,
      );
      expect(drime.named('fotos-android.json'), hasLength(1));
    });

    test('an iPhone can tell that there is an Android phone before its folder is there', () async {
      // the file can't be sent: no folder either, and the next try makes both
      drime.failures['s3/simple/presign'] = List.filled(5, 500, growable: true);
      expect((await backUp(phoneFile('a.jpg', [1]))).last['error'], isNotEmpty);
      expect(drime.named('Galaxy S25'), isEmpty);
      expect((await backUp(phoneFile('a.jpg', [1]))).last['id'], isNotNull);
      expect(drime.path(drime.named('fotos-android.json').single), 'Camera uploads/fotos-android.json');
      expect(jsonDecode(utf8.decode(drime.named('fotos-android.json').single.data)), isA<Map<String, dynamic>>());

      // a phone whose folder is older than the file
      drime.files.remove(drime.named('fotos-android.json').single.id);
      await server.library.refresh(force: true);
      expect(drime.named('fotos-android.json'), hasLength(1));
    });

    test('a file that changed since it was checked is not sent', () async {
      final lines = await backUp(phoneFile('a.jpg', [1]), checksum: 'something else');
      expect(lines.last['status'], 409);
      expect(drime.asked('s3/'), 0);
    });

    test('a failed upload is said, and the next try works', () async {
      drime.failures['s3/entries'] = List.filled(5, 500, growable: true);
      final file = phoneFile('a.jpg', [1]);
      expect((await backUp(file)).last['error'], isNotEmpty);
      expect(drime.named('a.jpg'), isEmpty);
      expect((await backUp(file)).last['id'], isNotNull);
      expect(drime.named('a.jpg'), hasLength(1));
    });

    test('a full Drive is said', () async {
      drime.failures['s3/simple/presign'] = [507, 507, 507, 507, 507];
      expect((await backUp(phoneFile('a.jpg', [1]))).last['status'], 507);
    });
  });

  group('what the files say', () {
    List<int> fixture(String name) => File('test/drime/fixtures/$name').readAsBytesSync();

    late FakeFile photo;
    late FakeFile video;

    setUp(() {
      final phone = drime.folder('iPhone', drime.folder('Camera uploads'));
      photo = drime.file('a.jpg', phone, fixture('photo.jpg'), taken: DateTime.utc(2026, 5, 2));
      video = drime.file('b.mov', phone, fixture('iphone.mov'), mime: 'video/quicktime', taken: DateTime.utc(2026, 5));
      drime.file('c.jpg', phone, bytes(500), taken: DateTime.utc(2026, 4));
    });

    int read() => drime.calls.where((call) => call.contains('download')).length;

    test('a motion photo of Android is known as one, and only its video is loaded to play it', () async {
      final clip = [0, 0, 0, 16, ...'ftypmp42'.codeUnits, 0, 0, 0, 0, ...List.generate(2000, (i) => i % 251)];
      final xmp = [
        ...'http://ns.adobe.com/xap/1.0/'.codeUnits,
        0,
        ...'<x MicroVideoOffset="${clip.length}"/>'.codeUnits,
      ];
      final data = [
        0xFF, 0xD8, 0xFF, 0xE1, 0, xmp.length + 2, ...xmp, 0xFF, 0xC0, 0, 11, 8, 0, 80, 0, 120, 1, 1, 0x11, 0, //
        0xFF, 0xD9, ...List.filled(5000, 1), ...clip,
      ];
      final motion = drime.file('m.jpg', drime.named('iPhone').single, data, taken: DateTime.utc(2026, 6));
      isFree = true;
      await syncNow();
      await server.details.run();
      await syncNow();
      final assets = await appAssets();
      expect(assets['m.jpg'].livePhotoVideoId, assets['m.jpg'].id);
      expect(assets['a.jpg'].livePhotoVideoId, isNull);

      Future<http.Response> get(String what, [String? range]) =>
          client.get(uri('/api/assets/${DrimeServer.assetId(motion.id)}/$what'), headers: {'range': ?range});
      final all = await get('video/playback');
      expect(all.statusCode, 200);
      expect(all.bodyBytes, clip);
      expect(all.headers['content-type'], 'video/mp4');
      final part = await get('video/playback', 'bytes=100-199');
      expect(part.statusCode, 206);
      expect(part.bodyBytes, clip.sublist(100, 200));
      expect(part.headers['content-range'], 'bytes 100-199/${clip.length}');
      expect((await get('video/playback', 'bytes=2000-')).bodyBytes, clip.sublist(2000));
      expect((await get('video/playback', 'bytes=-10')).bodyBytes, clip.sublist(clip.length - 10));
      // the photo itself is the whole file, as it was sent
      expect((await get('original')).bodyBytes, data);
    });

    test('is not read while data costs something', () async {
      await syncNow();
      await server.details.run();
      expect(read(), 0);
      expect((await appAssets())['a.jpg'].width, isNull);
    });

    test('reaches the app: camera, size, length, town and country', () async {
      isFree = true;
      await syncNow();
      await server.details.run();
      await syncNow();
      final assets = await appAssets();
      expect((assets['a.jpg'].width, assets['a.jpg'].height), (80, 120));
      expect((assets['b.mov'].width, assets['b.mov'].durationMs), (64, 1000));
      final exif = {for (final row in await ctx.db.select(ctx.db.remoteExifEntity).get()) row.assetId: row};
      final a = exif[assets['a.jpg'].id]!;
      expect((a.make, a.model, a.iso, a.exposureTime, a.country), ('Samsung', 'Galaxy S25', 50, '1/125', 'India'));
      expect(a.city, isNotNull);
      expect((exif[assets['b.mov'].id]!.city, exif[assets['b.mov'].id]!.country), ('Sydney', 'Australia'));

      // nothing is read twice, also after a restart
      final before = read();
      await server.stop();
      await startServer();
      await syncNow();
      await server.details.run();
      expect(read(), before);
      expect(server.details.of(server.library.items.first.entry), isNotNull);

      Future<List<String>> find(Map<String, Object?> what) async {
        final response = await client.post(uri('/api/search/metadata'), body: jsonEncode(what));
        return [for (final item in jsonDecode(response.body)['assets']['items'] as List) item['originalFileName']];
      }

      expect(await find({'country': 'Australia'}), ['b.mov']);
      expect(await find({'make': 'Samsung'}), ['a.jpg']);
      expect(await find({'make': 'Nobody'}), isEmpty);

      // the rules of a smart album: all of them
      Future<List<String>> fitting(List<SmartRule> rules) async {
        final filters = SmartAlbum(id: '1', rules: rules).filters(DateTime(2026, 5, 10));
        final response = await client.post(uri('/api/drime/find'), body: jsonEncode({'all': filters}));
        final ids = (jsonDecode(response.body)['ids'] as List).toSet();
        return [
          for (final file in drime.files.values)
            if (ids.contains(DrimeServer.assetId(file.id))) file.name,
        ];
      }

      expect(await fitting(const [SmartRule(field: .photo)]), ['a.jpg', 'c.jpg']);
      expect(await fitting(const [SmartRule(field: .video), SmartRule(field: .country, text: 'Australia')]), ['b.mov']);
      expect(await fitting(const [SmartRule(field: .photo), SmartRule(field: .video)]), isEmpty);
      expect(await fitting(const [SmartRule(field: .lastDays, days: 15)]), ['a.jpg', 'b.mov']);
      expect(await fitting([SmartRule(field: .between, to: DateTime(2026, 4, 2))]), ['c.jpg']);
      expect(await fitting(const [SmartRule(field: .filename, text: ' A.JP ')]), ['a.jpg']);
      expect(await fitting(const [SmartRule(field: .kind, text: 'videos')]), ['b.mov']);
      expect(await fitting(const [SmartRule(field: .live, isOn: false), SmartRule(field: .photo)]), ['a.jpg', 'c.jpg']);
      expect(await fitting(const [SmartRule(isOn: false)]), hasLength(3));
      expect(await fitting(const [SmartRule()]), isEmpty);
      expect(await fitting(const [SmartRule(field: .city)]), isEmpty, reason: 'a rule left empty is none');
      final countries = await client.get(uri('/api/search/suggestions?type=country'));
      expect(jsonDecode(countries.body), ['Australia', 'India']);
      final cities = await client.get(uri('/api/search/suggestions?type=city&country=Australia'));
      expect(jsonDecode(cities.body), ['Sydney']);
    });

    test('one that is opened is read at once', () async {
      await syncNow();
      final id = DrimeServer.assetId(photo.id);
      await client.get(uri('/api/assets/$id/original'));
      final entry = server.library.entry(photo.id)!;
      while (server.details.of(entry) == null) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(server.details.of(entry)!.model, 'Galaxy S25');
    });

    test('a new version of a file is read again, a place the person set stays', () async {
      isFree = true;
      await syncNow();
      await server.details.run();
      await client.patch(
        uri('/api/assets/${DrimeServer.assetId(photo.id)}'),
        body: jsonEncode({'latitude': 48.8584, 'longitude': 2.2945}),
      );
      await syncNow();
      final exif = await ctx.db.select(ctx.db.remoteExifEntity).get();
      final a = exif.singleWhere((row) => row.assetId == DrimeServer.assetId(photo.id));
      expect((a.city, a.country), ('Paris', 'France'));
      photo.data = Uint8List.fromList(fixture('plain.jpg'));
      await server.library.refresh(force: true);
      await server.details.run();
      expect(server.details.of(server.library.entry(photo.id)!)!.model, isNull);
    });

    test('goes with the account', () async {
      isFree = true;
      await syncNow();
      await server.details.run();
      final entry = server.library.entry(photo.id)!;
      expect(server.details.of(entry), isNotNull);
      await client.post(uri('/api/auth/logout'));
      expect(server.details.of(entry), isNull);
      expect(File('${directory.path}/details.json').existsSync(), isFalse);
      expect(Directory('${directory.path}/video-pictures').existsSync(), isFalse);
    });

    test('a video gets a picture of its own, made once', () async {
      await syncNow();
      final address = uri('/api/assets/${DrimeServer.assetId(video.id)}/thumbnail?size=thumbnail');
      expect((await client.get(address)).statusCode, 404, reason: 'nothing can make one');
      await server.stop();
      final asked = <Uri>[];
      videoPicture = (address) async {
        asked.add(address);
        final part = await client.get(address, headers: {'range': 'bytes=0-15'});
        expect((part.statusCode, part.bodyBytes.length), (206, 16));
        return Uint8List.fromList([1, 2, 3]);
      };
      await startServer();
      await syncNow();
      final again = uri('/api/assets/${DrimeServer.assetId(video.id)}/thumbnail?size=thumbnail');
      final both = await Future.wait([client.get(again), client.get(again)]);
      for (final picture in both) {
        expect(picture.statusCode, 200);
        expect(picture.bodyBytes, [1, 2, 3]);
      }
      expect(asked, hasLength(1));
      // hidden: not without the PIN
      await client.put(
        uri('/api/assets'),
        body: jsonEncode({
          'ids': [DrimeServer.assetId(video.id)],
          'visibility': 'locked',
        }),
      );
      expect((await client.get(again)).statusCode, 401);
    });
  });

  test('the app hears of a new photo over its web socket', () async {
    final socket = await WebSocket.connect(
      uri('/api/socket.io/?EIO=4&transport=websocket').replace(scheme: 'ws').toString(),
      headers: {'cookie': 'immich_access_token=secret'},
    );
    // OkHttp, which the app uses on the phone, hangs up if it is told a window size
    expect(socket.extensions, isEmpty);
    final messages = StreamIterator(socket.cast<String>());
    await messages.moveNext();
    expect(messages.current, startsWith('0{'));
    socket.add('40');
    await messages.moveNext();
    expect(messages.current, startsWith('40{'));
    await backUp(phoneFile('new.jpg', bytes(10)));
    await messages.moveNext();
    expect(messages.current, '42["on_asset_update",{}]');
    await socket.close();
  });

  test('the app’s own Socket.IO client connects once and stays', () async {
    final events = <String>[];
    final socket = io(
      uri('').origin,
      OptionBuilder()
          .setPath('/api/socket.io')
          .setTransports(['websocket'])
          .setWebSocketConnector(
            (address, {headers, protocols}) async => IOWebSocket.fromWebSocket(
              await WebSocket.connect('$address', headers: {'cookie': 'immich_access_token=secret'}),
            ),
          )
          .enableReconnection()
          .enableForceNew()
          .build(),
    );
    socket
      ..onConnect((_) => events.add('connected'))
      ..onDisconnect((_) => events.add('gone'))
      ..on('on_asset_update', (_) => events.add('news'));
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(events, ['connected']);
    await backUp(phoneFile('new.jpg', bytes(10)));
    await Future<void>.delayed(const Duration(seconds: 5));
    expect(events.toSet(), {'connected', 'news'});
    socket.dispose();
  });

  test('a cancelled upload leaves nothing in Drime', () async {
    drime.partDelay = const Duration(milliseconds: 300);
    final service = DrimeService(uri(''), 'secret');
    final cancel = Completer<void>();
    final upload = service.backUp(
      {'path': phoneFile('long.mp4', bytes(40 << 20)).path, 'name': 'long.mp4', 'taken': 0},
      cancel: cancel.future,
      progress: (sent, _) => cancel.isCompleted ? null : cancel.complete(),
    );
    await expectLater(
      upload,
      throwsA(isA<DrimeException>().having((error) => error.status, 'status', DrimeService.cancelled)),
    );
    expect(drime.named('long.mp4'), isEmpty);
  });

  test('whoever waits for the same file sends it when the other one gives up', () async {
    drime.partDelay = const Duration(milliseconds: 300);
    final service = DrimeService(uri(''), 'secret');
    final file = {'path': phoneFile('long.mp4', bytes(40 << 20)).path, 'name': 'long.mp4', 'taken': 0};
    final cancel = Completer<void>();
    Future<String>? second;
    final first = service.backUp(
      file,
      cancel: cancel.future,
      progress: (sent, _) {
        second ??= service.backUp(file);
        Timer(const Duration(milliseconds: 100), () => cancel.isCompleted ? null : cancel.complete());
      },
    );
    await expectLater(first, throwsA(isA<DrimeException>()));
    expect(await second, isNotEmpty);
    expect(drime.named('long.mp4'), hasLength(1));
  });

  group('two engines of the app', () {
    late DrimeInstallation installation;
    setUp(() async => installation = await DrimeInstallation.open(directory, () async => 'Galaxy/S25'));

    DrimeKeeper keeper() => DrimeKeeper(installation, () {
      final drimeApi = DrimeApi(store, site: drime.site);
      return DrimeServer(
        api: drimeApi,
        library: DrimeLibrary(drimeApi, device: installation.device, directory: directory),
        secret: installation.secret,
        directory: directory,
      );
    }, pause: const Duration(milliseconds: 50));

    test('share one server, and the other takes over when it goes', () async {
      final first = keeper();
      final second = keeper();
      final a = Completer<int>();
      final b = Completer<int>();
      unawaited(first.run(a.complete));
      final port = await a.future;
      var over = false;
      final waiting = second.run(b.complete).then((_) => over = true);
      expect(await b.future, port);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(over, isFalse, reason: 'there must never be two');
      await first.stop();
      await waiting.timeout(const Duration(seconds: 5));
      expect(await DrimeKeeper.isOurs(port, installation.secret), isTrue);
      expect(await DrimeKeeper.isOurs(port, 'another'), isFalse);
      await second.stop();
    });

    test('a port that another app has taken is left to it', () async {
      final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final asked = <String>[];
      other.listen((request) {
        asked.add('${request.uri} ${request.headers}');
        unawaited((request.response..write('{}')).close());
      });
      installation.port = other.port;
      final port = Completer<int>();
      final own = keeper();
      await own.run(port.complete);
      expect(await port.future, isNot(other.port));
      expect(asked.join(), isNot(contains(installation.secret)));
      await own.stop();
      await other.close(force: true);
    });

    test('the secret and the name of the phone stay', () async {
      final again = await DrimeInstallation.open(directory, () async => 'Another');
      expect(again.secret, installation.secret);
      expect(again.secret.length, greaterThan(40));
      expect(again.device, 'Galaxy-S25');
    });
  });
}
