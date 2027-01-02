import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/agents/agent_center.dart';
import 'package:immich_mobile/drime/agents/agent_format.dart';
import 'package:immich_mobile/drime/agents/agent_phones.dart';
import 'package:immich_mobile/drime/agents/cloudflare.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/drime_server.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/drime/smart/smart_store.dart';

import 'fake_cloudflare.dart';
import 'fake_drime.dart';
import 'fake_smart.dart';
import 'memory_store.dart';

class _Vault implements AgentVault {
  String? text;

  @override
  Future<String?> read() async => text;

  @override
  Future<void> write(String? text) async => this.text = text;
}

/// An answer of the server to an assistant
Future<dynamic> _tool(FakeCloudflare cloudflare, Map<String, dynamic> link, String name, [Map? how]) async {
  final (status, body) = await cloudflare.send(
    'POST',
    Uri.parse(link['url'] as String),
    {
      'Content-Type': 'application/json',
      'Accept': 'application/json, text/event-stream',
      'Authorization': 'Bearer ${link['key']}',
      'MCP-Protocol-Version': '2026-07-28',
      'Mcp-Method': 'tools/call',
      'Mcp-Name': name,
    },
    utf8.encode(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': name,
          'arguments': how ?? const {},
          '_meta': {
            'io.modelcontextprotocol/protocolVersion': '2026-07-28',
            'io.modelcontextprotocol/clientCapabilities': const {},
            'io.modelcontextprotocol/clientInfo': {'name': 'test', 'version': '1'},
          },
        },
      }),
    ),
  );
  final json = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
  final result = json['result'] as Map<String, dynamic>? ?? (throw StateError('$status $json'));
  final text = (result['content'] as List).first['text'] as String;
  return result['isError'] == true ? throw StateError('$name: $text') : jsonDecode(text);
}

void main() {
  late FakeDrime drime;
  late FakeCloudflare cloudflare;
  late Directory directory;
  late DrimeServer server;
  late DrimeService service;
  late MemoryStore tokens;
  late _Vault vault;
  late FakeLooker looker;
  late DateTime now;
  late List<FakeFile> photos;
  final code = File('assets/agent-server.js').readAsBytesSync();
  late bool isNetworkFree;
  late List<int> waiting;

  DrimeServer makeServer({
    required MemoryStore tokens,
    required Directory directory,
    required _Vault vault,
    required String device,
  }) {
    final api = DrimeApi(tokens, site: drime.site, backoff: (_) => Duration.zero);
    late final DrimeServer server;
    return server = DrimeServer(
      api: api,
      library: DrimeLibrary(api, device: device, directory: directory, now: () => now),
      secret: 'secret',
      directory: directory,
      isFree: () async => true,
      agents: (server, host) => AgentCenter(
        api: api,
        host: host,
        vault: vault,
        directory: directory,
        mayUseNetwork: () async => isNetworkFree,
        onWaiting: waiting.add,
        code: AgentServerCode(code),
        app: '1.0 (test)',
        send: cloudflare.send,
        pause: (_) async {},
        now: () => now,
      ),
      smart: (server, account) => SmartIndex(
        store: SmartStore('${directory.path}/smart-$account.sqlite')..setMayFindPeople(true),
        looker: looker,
        phone: FakePhone(),
        api: api,
        library: server.library,
        isFree: () async => true,
        original: server.originalOf,
        directory: directory,
        now: () => now,
      ),
    );
  }

  Future<void> startServer() async {
    server = makeServer(tokens: tokens, directory: directory, vault: vault, device: 'Galaxy S25');
    await server.start(0);
    service = DrimeService(Uri.parse('http://127.0.0.1:${server.port}'), 'secret');
  }

  /// Lets a server read the library, as the app does when it opens
  Future<void> read(DrimeServer server, DrimeService service) async {
    final client = HttpClient();
    final request = await client.getUrl(service.site.resolve('/api/users/me'));
    request.headers.set('Authorization', 'Bearer secret');
    await (await request.close()).drain<void>();
    client.close();
    await server.library.refresh();
  }

  Future<void> open() async {
    await startServer();
    await read(server, service);
  }

  setUp(() async {
    now = DateTime.utc(2026, 12, 26, 12);
    isNetworkFree = true;
    waiting = [];
    drime = FakeDrime();
    await drime.start();
    cloudflare = FakeCloudflare();
    vault = _Vault();
    looker = FakeLooker();
    directory = await Directory.systemTemp.createTemp('agents-test');
    tokens = MemoryStore(
      DrimeTokens(
        access: drime.access,
        refresh: drime.refresh,
        expires: DateTime.now().add(const Duration(hours: 1)),
        scope: 'files.write folders.write analytics.read',
      ),
    );
    final phone = drime.folder('Galaxy S25', drime.folder('Camera uploads'));
    photos = [
      for (var i = 0; i < 6; i++)
        drime.file('IMG_$i.jpg', phone, [i, 9, 9], taken: DateTime.utc(2024 + i ~/ 3, 5, 1 + i, 10), pictured: true)
          ..picture = Uint8List.fromList([i]),
    ];
    for (var i = 0; i < 6; i++) {
      looker.pictures[i] = seen(
        kind: i,
        faces: [if (i < 4) seenFace(i < 3 ? 1 : 2, seed: i)],
        text: [if (i == 5) 'Invoice from the bakery'],
      );
    }
    await open();
    await service.look(1);
  });

  tearDown(() async {
    await server.stop();
    await drime.stop();
    await cloudflare.stop();
    await directory.delete(recursive: true);
    expect(drime.refused, isEmpty);
  });

  String id(int photo) => 'p${photos[photo].id}';

  Future<Map<String, dynamic>> settled([DrimeService? phone]) async {
    for (var i = 0; i < 1000; i++) {
      final state = await (phone ?? service).agents();
      if (state['doing'] == null) {
        return state;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('It never came to an end.');
  }

  /// The browser comes back with [code].
  Future<int> browser(String url, String code, {bool isWrong = false}) async {
    final query = Uri.parse(url).queryParameters;
    final client = HttpClient();
    try {
      final request = await client.getUrl(
        Uri.parse(
          query['redirect_uri']!,
        ).replace(queryParameters: {'code': code, 'state': isWrong ? 'wrong' : '${query['state']}'}),
      );
      request.followRedirects = false;
      return (await request.close()).statusCode;
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> signIn([String purpose = 'setUp']) async {
    final url = (await service.agents('signIn', {'purpose': purpose}))['url'] as String;
    cloudflare.challenge = Uri.parse(url).queryParameters['code_challenge'];
    expect(await browser(url, 'good', isWrong: true), 400);
    expect(await browser(url, 'good'), 302);
    return settled();
  }

  Future<Map<String, dynamic>> connect() async {
    expect((await signIn())['setup'], containsPair('step', 'drime'));
    final url = (await service.agents('allow'))['url'] as String;
    final query = Uri.parse(url).queryParameters;
    expect(query['client_id'], AgentCenter.drimeClient);
    expect(query['scope'], 'files.write');
    drime.serverChallenge = query['code_challenge'];
    expect(await browser(url, 'for-server'), 302);
    final state = await settled();
    expect(state['said'], isNull);
    expect(state['link'], isNotNull);
    return state;
  }

  FakeFile agentFolder() => drime.named(AgentCenter.folderName).single;
  List<String> lists() => [
    for (final file in drime.files.values)
      if (file.parent == agentFolder().id && !file.folder && !file.trashed) file.name,
  ]..sort();
  Map<String, dynamic> readList(String start) {
    final file = drime.files.values.where((file) => file.name.startsWith(start) && !file.trashed).last;
    return jsonDecode(utf8.decode(ZLibCodec(raw: true).decode(file.data))) as Map<String, dynamic>;
  }

  test('a server connected with a token gets a sign-in of its own', () async {
    expect((await signIn())['setup'], containsPair('step', 'drime'));
    await service.agents('token', {'token': 'made in Drime'});
    expect((await settled())['link'], containsPair('hasSignIn', false));

    final url = (await service.agents('allow'))['url'] as String;
    drime.serverChallenge = Uri.parse(url).queryParameters['code_challenge'];
    expect(await browser(url, 'for-server'), 302);
    final state = await settled();
    expect(state['said'], contains('delete the token'));
    // the assistants keep their address and key
    expect(state['link'], allOf(containsPair('hasSignIn', true), containsPair('key', FakeCloudflare.accessKey(1))));
  });

  test('sets up a server, connects it and gives it a list', () async {
    cloudflare.scripts['something'] = FakeScript(code: 'not ours');
    // a Worker of somebody else that has our name
    cloudflare.scripts['fotos-agents'] = FakeScript(code: 'not ours either')..isOpen = true;
    final state = await signIn();
    expect(state['said'], isNull);
    expect(state['setup'], containsPair('step', 'drime'));
    expect(cloudflare.scripts['something']!.code, 'not ours');
    expect(cloudflare.scripts['fotos-agents']!.code, 'not ours either');
    final made = cloudflare.scripts.entries.last;
    expect(made.key, startsWith('fotos-agents-'));
    expect(utf8.encode(made.value.code), code);
    // the access has ended, and the setup secret is gone from the phone
    expect(cloudflare.revoked, hasLength(1));
    expect(vault.text, isNot(contains('${made.value.bindings['SETUP_SECRET']}')));

    cloudflare.scripts
      ..clear()
      ..addEntries([made]);
    await service.agents('token', {'token': 'made in Drime'});
    final connected = await settled();
    expect(connected['said'], isNull);
    expect(connected['link'], containsPair('key', FakeCloudflare.accessKey(1)));
    expect(cloudflare.credential, 'made in Drime');
    expect(cloudflare.folder, agentFolder().id);
    // nothing secret lies in a file
    final stored = File('${directory.path}/agents.json').readAsStringSync();
    expect(stored, isNot(contains(FakeCloudflare.accessKey(1))));
    expect(stored, isNot(contains(FakeCloudflare.manageKey)));

    await service.agents('sync');
    final index = readList('agent-index-v1');
    expect(index['totals'], containsPair('items', 6));
    expect([for (final shard in index['shards'] as List) shard['key']], ['2024', '2025']);
    expect(index['allow_changes'], isFalse);
    expect(index['people'], isEmpty);
    final items = readList('agent-items-v1-2025')['items'] as List;
    expect(items.first, containsPair('id', id(3)));
    expect(items.first, isNot(contains('unknown_faces')));
    expect(readList('agent-text-v1-2025')['text'], {id(5): 'Invoice from the bakery'});

    // the same again is not written again
    final before = drime.files.length;
    now = now.add(const Duration(hours: 4));
    await service.agents('sync');
    expect(drime.files.length, before);

    // people, once they are shared
    await service.agents('sharing', {'people': true, 'changes': true, 'pictures': 2});
    now = now.add(const Duration(minutes: 3));
    await service.agents('sync');
    final people = readList('agent-index-v1')['people'] as List;
    expect(people, hasLength(1));
    expect(people.single, containsPair('photos', 3));
    expect(people.single, containsPair('fit', '1'));
    expect((readList('agent-fits-v1')['people'] as Map).values.single['inside'], hasLength(3));
    expect((readList('agent-items-v1-2025')['items'] as List).first, containsPair('unknown_faces', 1));
    expect(readList('agent-pictures-v1-2025')['pictures'], hasLength(2));
    // the lists they replaced are deleted for good, nothing else is
    expect(drime.erased, isNotEmpty);
    expect(photos.every((photo) => drime.files.containsKey(photo.id) && !photo.trashed), isTrue);
    expect(lists().where((name) => name.startsWith('agent-index')), hasLength(1));

    // a hidden photo leaves the list at once
    await service.agents('sharing', {'people': true, 'changes': true, 'originals': true});
    now = now.add(const Duration(minutes: 3));
    await service.agents('sync');
    expect((readList('agent-files-v1-2025')['files'] as Map).keys, contains(id(5)));
    final links = cloudflare.linksEnded;
    await server.library.edit((now) => server.library.hidden.set(server.library.entry(photos[5].id)!, true, now));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await service.agents('sync');
    expect(readList('agent-index-v1')['totals'], containsPair('items', 5));
    expect((readList('agent-files-v1-2025')['files'] as Map).keys, isNot(contains(id(5))));
    expect(cloudflare.linksEnded, links + 1);

    // disconnecting takes everything away but the server
    final end = await service.agents('disconnect');
    expect(end['link'], isNull);
    expect(end['said'], contains('delete the token'));
    expect(cloudflare.key, isNull);
    expect(lists(), isEmpty);
    expect(vault.text, isNull);
    expect(photos.every((photo) => !photo.trashed), isTrue);
  });

  /// A change an assistant left in Drime
  /// [base]: the generation of the list the assistant saw
  void leave(String change, List<Map<String, Object?>> ops, {int? base}) => drime.file(
    '$change.json',
    drime.named(AgentFormat.changesFolder).single,
    utf8.encode(
      jsonEncode({
        'format': 'homeroll-agent-change',
        'version': AgentFormat.version,
        'id': change,
        'base': ?base,
        'ops': ops,
      }),
    ),
  );

  List<String> pictureNames() {
    final folder = drime.named(AgentFormat.picturesFolder).single;
    return [
      for (final file in drime.files.values)
        if (file.parent == folder.id && !file.trashed) file.name,
    ];
  }

  Future<void> later([Duration passed = const Duration(minutes: 3)]) async {
    now = now.add(passed);
    expect((await service.agents('sync'))['syncProblem'], isNull);
  }

  test('a picture that cannot be sent does not hold back the others', () async {
    await connect();
    await later();
    await service.agents('sharing', {'pictures': 6});
    drime.failures['s3/simple/presign'] = [422];
    await later();
    expect(pictureNames(), hasLength(5));
    expect(pictureNames(), everyElement(endsWith('.1.bin')));
    expect(readList('agent-pictures-v1-2025')['pictures'], hasLength(2));

    // the missing one follows
    await later();
    expect(pictureNames(), hasLength(6));
    expect(readList('agent-pictures-v1-2025')['pictures'], hasLength(3));
  });

  test('on a network the backup may not use, only what has to leave the list is sent', () async {
    await connect();
    await service.agents('sharing', {'originals': true});
    await later();
    isNetworkFree = false;
    await server.library.edit(
      (now) => server.library.notes.setPhoto(server.library.entry(photos[0].id)!, 'favorite', true, now),
    );
    final sent = drime.files.keys.toSet();
    await later(const Duration(hours: 4));
    expect(drime.files.keys.toSet(), sent);

    await service.agents('sharing', {'originals': false});
    await later();
    expect(readList('agent-index-v1'), containsPair('shares_originals', false));
  });

  test('brings the list up to date when the app is left', () async {
    await connect();
    await later();
    await server.library.edit(
      (now) => server.library.notes.setPhoto(server.library.entry(photos[0].id)!, 'favorite', true, now),
    );
    now = now.add(const Duration(minutes: 40));
    final sent = drime.files.keys.toSet();
    await service.agents('wake');
    expect(drime.files.keys.toSet(), sent);
    await service.agents('wake', {'isLeaving': true});
    expect(drime.files.keys.toSet(), isNot(sent));
  });

  test('tells how many proposals wait for the person', () async {
    await connect();
    await service.agents('sharing', {'changes': true});
    await later();
    leave('chg_delete000000000001', [
      {
        'op': 'delete_items',
        'items': [id(4)],
      },
    ]);
    await later();
    expect(waiting, [1]);

    final request = ((await service.agents())['requests'] as List).single as Map;
    await service.agents('resolve', {'id': request['id'], 'isDeclined': true});
    expect(waiting, [1, 0]);
  });

  test('makes an album once, also when the app ended before it could note that', () async {
    await connect();
    await service.agents('sharing', {'changes': true});
    await later();
    final stored = File('${directory.path}/agents.json');
    final before = stored.readAsStringSync();
    void ask() => leave('chg_album0000000000001', [
      {
        'op': 'create_album',
        'album': 'new-beach',
        'name': 'Beach',
        'items': [id(0)],
      },
    ]);
    ask();
    await later();

    // the album is there, but what was done is not noted
    await server.stop();
    stored.writeAsStringSync(before);
    await open();
    ask();
    await later();
    expect(server.library.notes.sets('albums').single['name'], 'Beach');

    final change = ((await service.agents())['history'] as List).single as Map;
    await service.agents('undo', {'id': change['id']});
    expect(server.library.notes.sets('albums'), isEmpty);
  });

  test('goes on with a set-up after the app was closed', () async {
    cloudflare.unknown = 1000;
    var state = await signIn();
    expect(state['said'], contains('does not answer yet'));
    expect(state['setup'], containsPair('step', 'address'));
    await server.stop();
    cloudflare.unknown = 0;
    await startServer();
    await service.agents('resume');
    state = await settled();
    expect(state['said'], isNull);
    expect(state['setup'], containsPair('step', 'drime'));
  });

  test('asks which account, and before it replaces a server that is there', () async {
    cloudflare.accounts['b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2'] = 'Work';
    cloudflare
      ..subdomain = 'somebody'
      ..scripts['homeroll-agents'] = (FakeScript(tags: ['homeroll-agents'], migration: 'v1')..isOpen = true);
    await expectLater(service.agents('paste', {'token': 'short'}), throwsA(isA<DrimeException>()));
    await service.agents('paste', {'token': FakeCloudflare.pasted});
    var state = await settled();
    expect(state['ask'], containsPair('kind', 'account'));
    await service.agents('choose', {'account': FakeCloudflare.account});
    state = await settled();
    expect(state['ask'], {'kind': 'existing', 'name': 'homeroll-agents'});
    expect(cloudflare.scripts['homeroll-agents']!.code, isEmpty);
    await service.agents('confirm');
    state = await settled();
    expect(state['setup'], containsPair('step', 'drime'));
    expect(state['said'], contains('delete the Cloudflare token'));
    // a migration that was done is not sent again
    expect(cloudflare.scripts['homeroll-agents']!.code, isNotEmpty);
    expect(cloudflare.scripts, hasLength(1));
  });

  test('updates and removes the server', () async {
    final state = await connect();
    final script = cloudflare.scripts['fotos-agents']!;
    final secret = script.bindings['SETUP_SECRET'];
    expect(cloudflare.credential, isA<Map>());
    expect((await signIn('update'))['said'], contains('up to date'));
    expect(cloudflare.scripts['fotos-agents']!.bindings['SETUP_SECRET'], secret);
    expect((await service.agents('rotate'))['link'], containsPair('key', FakeCloudflare.accessKey(2)));
    expect((await service.agents('look'))['hasUpdate'], isFalse);

    expect((await signIn('remove'))['ask'], {'kind': 'remove', 'name': 'fotos-agents'});
    expect(cloudflare.scripts, isNotEmpty);
    await service.agents('confirm');
    final end = await settled();
    expect(end['link'], isNull);
    expect(end['said'], 'The server is removed.');
    expect(cloudflare.scripts, isEmpty);
    expect(state['link'], isNotNull);
  });

  test('a server another phone has set up anew is left to it, and no list is written any more', () async {
    await connect();
    final script = cloudflare.scripts['fotos-agents']!;
    final code = script.code;
    // what the set-up of another phone does to the keys
    cloudflare
      ..key = 'key-of-another-phone'
      ..manage = 'manage-of-another-phone';
    expect((await service.agents('look'))['problem'], isNull);
    var state = await service.agents();
    expect(state['isTakenOver'], isTrue);
    final written = state['lastExport'];
    now = now.add(const Duration(days: 1));
    expect((await service.agents('sync'))['lastExport'], written);

    expect((await signIn('remove'))['said'], contains('Another phone uses this server'));
    expect(cloudflare.scripts['fotos-agents']!.code, code);

    final files = drime.files.values.where((file) => !file.trashed).length;
    await service.agents('disconnect');
    state = await settled();
    expect(state['link'], isNull);
    expect(state['isTakenOver'], isFalse);
    expect(drime.files.values.where((file) => !file.trashed), hasLength(files));
    expect(cloudflare.scripts, isNotEmpty);
  });

  test('never touches a server the app did not make', () async {
    await connect();
    final host = cloudflare.scripts.keys.single;
    cloudflare.scripts[host] = FakeScript(code: 'somebody else’s')..isOpen = true;
    expect((await signIn('remove'))['said'], contains('does not touch it'));
    expect(cloudflare.scripts[host]!.code, 'somebody else’s');
  });

  group('two phones on one server', () {
    late DrimeServer other;
    late DrimeService second;
    late Directory otherDirectory;

    setUp(() async {
      otherDirectory = await Directory.systemTemp.createTemp('agents-second');
      other = makeServer(
        tokens: MemoryStore(
          DrimeTokens(
            access: drime.access,
            refresh: drime.refresh,
            expires: DateTime.now().add(const Duration(hours: 1)),
            scope: 'files.write folders.write analytics.read',
          ),
        ),
        directory: otherDirectory,
        vault: _Vault(),
        device: 'Pixel 9',
      );
      await other.start(0);
      second = DrimeService(Uri.parse('http://127.0.0.1:${other.port}'), 'secret');
      await read(other, second);
    });

    tearDown(() async {
      await other.stop();
      await otherDirectory.delete(recursive: true);
    });

    Iterable<FakeFile> inAgentFolder(String start) => drime.files.values.where(
      (file) => file.parent == agentFolder().id && file.name.startsWith(start) && !file.trashed,
    );
    String writerFile() => utf8.decode(inAgentFolder(AgentWriter.prefix).single.data);

    Future<String> code() async => (await service.agents('joinCode'))['code'] as String;

    Future<Map<String, dynamic>> join(String code) async {
      await second.agents('join', {'code': code});
      return settled(second);
    }

    Future<void> connectBoth() async {
      await connect();
      await later();
      expect((await join(await code()))['said'], isNull);
    }

    const favorite = 'chg_favorite0000000001';
    const deletion = 'chg_delete000000000001';

    test('a second phone joins with the code, and the first one goes on writing', () async {
      await connect();
      await later();
      await service.agents('sharing', {'changes': true});
      final copied = await code();
      expect(copied, startsWith(AgentJoinCode.prefix));
      expect(await service.agents(), allOf(containsPair('turn', 'mine'), containsPair('isShared', false)));

      final calls = cloudflare.calls.length;
      final joined = await join(copied);
      expect(joined['said'], isNull);
      expect(joined['link'], containsPair('key', FakeCloudflare.accessKey(1)));
      expect(
        joined,
        allOf(
          containsPair('turn', 'another'),
          containsPair('writerName', 'Galaxy S25'),
          containsPair('isShared', true),
        ),
      );
      // joining sets nothing up anew
      expect(
        cloudflare.calls.skip(calls).where((call) => call.contains('/api/setup') || call.contains('/api/connect')),
        isEmpty,
      );
      // the code holds the keys: neither is written to Drime
      expect(writerFile(), allOf(isNot(contains('hrk_')), isNot(contains('hrm_'))));

      // only the first phone writes the list and takes the changes
      leave(favorite, [
        {
          'op': 'set_favorite',
          'items': [id(0)],
          'value': true,
        },
      ]);
      final list = inAgentFolder(AgentFormat.index).single.id;
      await second.agents('sharing', {'changes': true});
      now = now.add(const Duration(hours: 4));
      expect((await second.agents('sync'))['syncProblem'], isNull);
      expect(inAgentFolder(AgentFormat.index).single.id, list);
      expect(drime.named('$favorite.json').single.trashed, isFalse);

      await later();
      final first = await service.agents();
      expect(first, allOf(containsPair('turn', 'mine'), containsPair('isShared', true)));
      expect((first['history'] as List).single['status'], 'applied');
      expect((await second.agents())['history'], isEmpty);
    });

    test('another phone takes over only when asked, and the first one stands down', () async {
      await connect();
      await service.agents('sharing', {'changes': true});
      await later();
      leave(deletion, [
        {
          'op': 'delete_items',
          'items': [id(4)],
        },
      ]);
      await later();
      expect((await service.agents())['requests'], hasLength(1));
      await join(await code());
      await second.agents('sharing', {'changes': true});

      now = now.add(const Duration(minutes: 3));
      expect(await second.agents('takeOver'), containsPair('turn', 'mine'));
      expect(writerFile(), allOf(contains('"name":"Pixel 9"'), contains('"since":')));
      final taken = await second.agents('sync');
      expect(taken['syncProblem'], isNull);
      expect(taken['lastExport'], isNotNull);

      // what waited on the first phone is withdrawn
      final first = await service.agents('sync');
      expect(first, allOf(containsPair('turn', 'another'), containsPair('writerName', 'Pixel 9')));
      expect(first['lastExport'], isNull);
      expect(first['requests'], isEmpty);
      expect((first['history'] as List).single['status'], 'cancelled');
      expect(waiting, [1, 0]);

      // made looking at the first phone's list
      leave(favorite, [
        {
          'op': 'set_favorite',
          'items': [id(0)],
          'value': true,
        },
      ], base: 1);
      final history = (await second.agents('sync'))['history'] as List;
      expect(history.single['status'], 'rejected');
      expect(history.single['results'].single['reasons'], ['The list now comes from another phone. Ask again.']);
    });

    test('removing the server from one phone leaves it to the others', () async {
      await connectBoth();
      final gone = await second.agents('leave');
      expect(gone['link'], isNull);
      expect(gone['said'], contains('forgot the server'));
      expect(cloudflare.credential, isNotNull);
      expect(inAgentFolder(AgentFormat.index), hasLength(1));

      // the phone that writes takes its list along, and then nobody is named
      final left = await service.agents('leave');
      expect(left['link'], isNull);
      expect(cloudflare.credential, isNotNull);
      expect(lists(), [AgentWriter.fileName]);
      expect(writerFile(), allOf(isNot(contains('"writer":')), contains('"shared":true')));

      // who joins then takes over only when asked
      final again = AgentJoinCode(
        url: 'https://fotos-agents.${cloudflare.subdomain}.workers.dev/mcp',
        access: FakeCloudflare.accessKey(1),
        manage: FakeCloudflare.manageKey,
        folder: agentFolder().id,
      );
      expect(await join(again.text), allOf(containsPair('turn', 'another'), containsPair('writerName', null)));
      expect(lists(), [AgentWriter.fileName]);
    });

    test('signing out of a phone keeps a shared server', () async {
      await connectBoth();
      await later();
      final client = HttpClient();
      final request = await client.postUrl(service.site.resolve('/api/auth/logout'));
      request.headers.set('Authorization', 'Bearer secret');
      await (await request.close()).drain<void>();
      client.close();
      expect(cloudflare.credential, isNotNull);
      expect((await second.agents('sync'))['isTakenOver'], isFalse);
    });

    test('disconnecting all phones ends the server for the other one too', () async {
      await connectBoth();
      await service.agents('disconnect');
      await settled();
      expect(cloudflare.credential, isNull);
      expect(lists(), isEmpty);

      final refused = await second.agents('sync');
      expect(refused['isTakenOver'], isTrue);
      expect(lists(), isEmpty);
      expect((await second.agents('leave'))['link'], isNull);
    });

    test('refuses a code that is wrong, old or for another folder', () async {
      await connect();
      await later();
      await expectLater(second.agents('join', {'code': 'fotos-join-1:nonsense'}), throwsA(isA<DrimeException>()));
      final old = await code();
      await service.agents('rotate');
      expect((await join(old))['said'], 'This code no longer works. Show a new one on the other phone.');

      for (final folder in [drime.folder('Elsewhere').id, 999999]) {
        final foreign = AgentJoinCode(
          url: 'https://fotos-agents.${cloudflare.subdomain}.workers.dev/mcp',
          access: FakeCloudflare.accessKey(2),
          manage: FakeCloudflare.manageKey,
          folder: folder,
        );
        expect((await join(foreign.text))['said'], contains('another Drime account'));
      }
      expect((await second.agents())['link'], isNull);
    });

    test('the real server takes the keys of a code, and its assistants see the library of whoever writes', () async {
      await cloudflare.useReal(drime.site, drime.storage);
      await connectBoth();
      now = now.add(const Duration(minutes: 3));
      expect(await second.agents('takeOver'), containsPair('turn', 'mine'));
      final state = await second.agents('sync');
      expect(state['syncProblem'], isNull);
      final link = state['link'] as Map<String, dynamic>;
      expect(await _tool(cloudflare, link, 'library_stats'), containsPair('items', 6));
      expect(await service.agents('sync'), allOf(containsPair('turn', 'another'), containsPair('isTakenOver', false)));
    }, skip: FakeCloudflare.packages == null ? 'FOTOS_WORKER is not set' : false);

    test('a connection from before there was a writer file names its phone', () async {
      await connect();
      await later();
      inAgentFolder(AgentWriter.prefix).single.trashed = true;
      await later();
      expect(writerFile(), allOf(contains('"name":"Galaxy S25"'), isNot(contains('"since"'))));
    });
  });

  test(
    'an assistant works with the library through the real server',
    () async {
      await cloudflare.useReal(drime.site, drime.storage);
      final link = (await connect())['link'] as Map<String, dynamic>;
      await service.agents('sharing', {'people': true, 'changes': true, 'pictures': 6, 'originals': true});
      now = now.add(const Duration(minutes: 3));
      expect((await service.agents('sync'))['syncProblem'], isNull);
      Future<dynamic> ask(String name, [Map? how]) => _tool(cloudflare, link, name, how);

      expect(await ask('library_stats'), containsPair('items', 6));
      final found = await ask('search_photos', {'text': 'bakery'});
      expect([for (final item in found['items'] as List) item['id']], ['${id(5)}~2025']);
      final person = ((await ask('list_people'))['people'] as List).single as Map;
      expect(person['photos'], 3);
      expect((await ask('review_person', {'person': person['id']}))['looks'], hasLength(1));
      final picture = await ask('get_photo_image', {
        'ids': [id(5)],
      });
      expect((picture['items'] as List).single['image'], 1);

      // changes
      await ask('set_favorite', {
        'ids': [id(0), id(1)],
        'favorite': true,
      });
      final album = (await ask('create_album', {
        'name': 'From the assistant',
        'ids': [id(2)],
      }))['album_id'];
      await ask('add_to_album', {
        'album': album,
        'ids': [id(3)],
      });
      await ask('name_person', {'person': person['id'], 'name': 'Asha'});
      final made = await ask('create_person', {
        'name': 'Ravi',
        'ids': [id(3)],
      });
      expect(made['status'], 'queued');
      await ask('propose_delete', {
        'ids': [id(4)],
        'note': 'Blurred',
      });
      var state = await service.agents('sync');
      expect(state['syncProblem'], isNull);
      final entry = server.library.entry(photos[0].id)!;
      expect(server.library.notes.photo(entry, 'favorite'), isTrue);
      final albums = server.library.notes.sets('albums');
      expect(albums.single['name'], 'From the assistant');
      expect(server.library.membersOf(albums.single), {photos[2].id, photos[3].id});
      final people = server.index!.store.people();
      expect({for (final person in people) person.name}, {'Asha', 'Ravi'});

      // deleting is only asked for
      final request = (state['requests'] as List).single as Map;
      expect(request['items'], [id(4)]);
      expect(photos[4].trashed, isFalse);
      await service.agents('resolve', {'id': request['id'], 'isDeclined': true});

      // the server hears what became of it
      now = now.add(const Duration(minutes: 3));
      await service.agents('sync');
      // it looks at the folder every 15 seconds
      await Future<void>.delayed(const Duration(seconds: 16));
      final said = [for (final change in (await ask('list_changes'))['changes'] as List) change['status']];
      expect(said, hasLength(6), reason: '$said');
      expect(said, isNot(contains('queued')), reason: '$said');
      expect(said.where((status) => status == 'applied'), hasLength(5));
      expect(said, contains('declined'));
      expect(
        ((await ask('list_people'))['people'] as List).map((person) => person['name']),
        containsAll(['Asha', 'Ravi']),
      );

      // and each can be taken back
      state = await service.agents();
      for (final change in state['history'] as List) {
        if (change['canUndo'] == true) {
          await service.agents('undo', {'id': change['id']});
        }
      }
      expect(server.library.notes.photo(entry, 'favorite'), isFalse);
      expect(server.library.notes.sets('albums'), isEmpty);
      expect({for (final person in server.index!.store.people()) person.name}, {''});
    },
    skip: FakeCloudflare.packages == null ? 'needs FOTOS_WORKER, the packages of the server' : false,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
