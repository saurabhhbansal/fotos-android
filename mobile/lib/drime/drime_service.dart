import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:collection/collection.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:immich_mobile/domain/models/picture_text.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/drime/agents/agent_center.dart';
import 'package:immich_mobile/drime/agents/cloudflare.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/drime_place_names.dart';
import 'package:immich_mobile/drime/drime_server.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';
import 'package:immich_mobile/drime/gallery_hearts.dart';
import 'package:immich_mobile/drime/memory_rules.dart';
import 'package:immich_mobile/drime/restore_originals.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/drime/shared_hidden.dart';
import 'package:immich_mobile/drime/smart/analysis_copy.dart';
import 'package:immich_mobile/drime/smart/people_more.dart';
import 'package:immich_mobile/drime/smart/search_offer.dart';
import 'package:immich_mobile/drime/smart/smart_brain.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/drime/smart/smart_phone.dart';
import 'package:immich_mobile/drime/smart/smart_store.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/network_capability_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/services/api.service.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

/// `isAllowed`: may faces be looked for; null: nobody has answered yet. `canFind`: this phone can look for them.
/// The rest is about the copy in Drime.
typedef PeopleState = ({
  bool? isAllowed,
  bool canFind,
  bool isAnyoneKnown,
  bool isPossible,
  bool isKept,
  bool isErasing,
  bool isThere,
  bool isOlderThere,
});

/// The tokens for Drime, encrypted with a key of the phone's keystore
class DrimeSecureStore implements DrimeTokenStore {
  final String _key;
  final FlutterSecureStorage _storage;

  const DrimeSecureStore([this._storage = const FlutterSecureStorage()]) : _key = 'drime.tokens';

  /// See [DrimeApi.endAccess]
  const DrimeSecureStore.ending([this._storage = const FlutterSecureStorage()]) : _key = 'drime.ending';

  @override
  Future<DrimeTokens?> read() async {
    final text = await _storage.read(key: _key);
    return text == null ? null : DrimeTokens.fromJson(jsonDecode(text) as Map<String, dynamic>);
  }

  @override
  Future<void> write(DrimeTokens? tokens) =>
      tokens == null ? _storage.delete(key: _key) : _storage.write(key: _key, value: jsonEncode(tokens.toJson()));
}

/// The keys of the server for AI assistants, kept like the tokens
class AgentSecureVault implements AgentVault {
  static const _key = 'drime.agents';
  final FlutterSecureStorage _storage;

  const AgentSecureVault([this._storage = const FlutterSecureStorage()]);

  @override
  Future<String?> read() => _storage.read(key: _key);

  @override
  Future<void> write(String? text) =>
      text == null ? _storage.delete(key: _key) : _storage.write(key: _key, value: text);
}

/// What stays the same for this installation: the secret of the server, its port and what this phone calls itself. Before
/// devices were told apart, that was also the name of its folder in Drime.
class DrimeInstallation {
  final Directory directory;
  final String secret;
  final String device;

  const DrimeInstallation._(this.directory, this.secret, this.device);

  static Future<DrimeInstallation> open(Directory directory, Future<String> Function() deviceName) async {
    await directory.create(recursive: true);
    return DrimeInstallation._(
      directory,
      await _once(File('${directory.path}/secret'), () async => DrimeOAuth.random()),
      await _once(File('${directory.path}/device'), () async => DrimeLibrary.folderName(await deviceName())),
    );
  }

  /// The content of [file], made the first time. The app and its background work may both be the first: a link is made
  /// only once, so both read the same afterwards.
  static Future<String> _once(File file, Future<String> Function() make) async {
    if (!file.existsSync()) {
      final own = File('${file.path}.$pid.${identityHashCode(file)}.new');
      await own.writeAsString(await make(), flush: true);
      try {
        await file.create(exclusive: true);
        await own.rename(file.path);
      } on PathExistsException {
        await own.delete();
      }
    }
    for (var i = 0; i < 100; i++) {
      final text = await file.readAsString();
      if (text.isNotEmpty) {
        return text;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // the app ended between making the file and filling it
    await file.delete();
    return _once(file, make);
  }

  File get _port => File('${directory.path}/port');

  int? get port {
    try {
      return int.tryParse(_port.readAsStringSync());
    } on FileSystemException {
      return null;
    }
  }

  set port(int? value) => _port.writeAsStringSync('$value', flush: true);
}

/// Keeps one [DrimeServer] running for the app and its background work, which are separate Flutter engines of the same
/// process and come and go. Each has a [run] of its own; the one that gets the port serves both, the other one waits
/// for the port to become free. There must never be two, because Drime takes a repeated refresh token for a stolen one.
class DrimeKeeper {
  final DrimeInstallation installation;
  final DrimeServer Function() make;
  final Duration pause;

  bool _stopped = false;
  DrimeServer? _server;

  DrimeKeeper(this.installation, this.make, {this.pause = const Duration(seconds: 1)});

  /// Tells the port once a server answers there, its own or that of the other engine.
  Future<void> run(void Function(int port) ready) async {
    int? told;
    void tell(int port) {
      if (told != port) {
        told = port;
        ready(port);
      }
    }

    while (!_stopped) {
      final wanted = installation.port;
      final server = make();
      try {
        await server.start(wanted ?? 0);
        if (_stopped) {
          await server.stop();
          return;
        }
        _server = server;
        installation.port = server.port;
        tell(server.port);
        return;
      } on SocketException {
        await server.stop();
      }
      if (wanted != null && await isOurs(wanted, installation.secret)) {
        tell(wanted);
      } else if (wanted != null && installation.port == wanted) {
        // another app has the port: another one from now on
        installation.port = 0;
        continue;
      }
      await Future<void>.delayed(pause);
    }
  }

  Future<void> stop() async {
    _stopped = true;
    await _server?.stop();
  }

  /// Whether the server at [port] knows the [secret], without telling it.
  static Future<bool> isOurs(int port, String secret) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    try {
      final nonce = DrimeOAuth.random();
      final request = await client.getUrl(Uri.parse('http://127.0.0.1:$port/api/drime/hello?nonce=$nonce'));
      final response = await request.close().timeout(const Duration(seconds: 5));
      final proof = (jsonDecode(await utf8.decodeStream(response)) as Map)['proof'];
      return proof is String && DrimeOAuth.same(proof, DrimeServer.prove(secret, nonce));
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }
}

/// A log line of the server's isolate, on its way to the app's log
typedef _LogLine = ({int level, String logger, String message, String? error, String? stack});

typedef _Start = ({
  SendPort log,
  SendPort waiting,
  SendPort ready,
  RootIsolateToken token,
  String directory,
  String database,
  Uint8List places,
  Uint8List agents,
  String app,
  String model,
  bool isInBackground,
});

/// One of several files with the same content; the folder is below "Camera uploads".
typedef DrimeFileCopy = ({String id, String folder, int size});

/// `number`: of the account at Drime, by which somebody is blocked; null: Drime did not say
typedef AlbumMember = ({String id, int? number, String email, String name, bool? canEdit});

/// How far the pictures are looked at for the search and people
typedef LookingState = ({
  bool isPossible,
  bool isOn,
  bool isOnlyCharging,
  int all,
  int done,
  int failed,
  bool isWorking,
  SmartWait? wait,
  Duration? perPicture,
  int people,
});

/// Somebody else in shared albums. Without an `id` they can't be blocked, only their album hidden.
typedef SharedWho = ({int? id, String? name, String? email});

SharedWho? _who(Object? json) =>
    json is Map ? (id: json['id'] as int?, name: json['name'] as String?, email: json['email'] as String?) : null;

/// The album somebody is invited to
typedef AlbumInvitation = ({int folder, String album, SharedWho? person});

/// `kind`, `id` and `name` as in [HiddenEntry]
typedef HiddenThing = ({HiddenKind kind, int id, String? name});

typedef SharedHiddenState = ({List<AlbumInvitation> invitations, List<HiddenThing> hidden});
typedef AlbumLink = ({String? url, bool? download, DateTime? expires, bool? isLocked});

/// Who else can see an album. For one of the library it is about the shared album with its copies.
class AlbumSharing {
  /// The shared album; null: there is none yet
  final String? album;
  final bool isMine;
  final bool arePeopleKnown;
  final List<AlbumMember> people;
  final AlbumLink? link;

  /// How many are in the shared album; null: not known
  final int? photos;

  /// Photos of the album in the library that are not in the shared one, and their size
  final int missing;
  final int bytes;

  /// false: Drime took an invitation but does not list the person
  final bool isListed;

  /// Whether the people in it may add photos: the first choice for the next invitation
  final bool letsAdd;

  /// The copying of this album that is going on
  final String? copying;

  const AlbumSharing({
    this.album,
    this.isMine = true,
    this.arePeopleKnown = true,
    this.people = const [],
    this.link,
    this.photos,
    this.missing = 0,
    this.bytes = 0,
    this.isListed = true,
    this.letsAdd = false,
    this.copying,
  });

  factory AlbumSharing.fromJson(Map<String, dynamic> json) => AlbumSharing(
    album: json['album'] as String?,
    isMine: json['isMine'] as bool,
    arePeopleKnown: json['arePeopleKnown'] as bool,
    people: [
      for (final person in json['people'] as List)
        (
          id: person['id'] as String,
          number: person['number'] as int?,
          email: person['email'] as String,
          name: person['name'] as String,
          canEdit: person['canEdit'] as bool?,
        ),
    ],
    link: switch (json['link']) {
      final Map link => (
        url: link['url'] as String?,
        download: link['download'] as bool?,
        expires: DateTime.tryParse('${link['expires']}')?.toLocal(),
        isLocked: link['isLocked'] as bool?,
      ),
      _ => null,
    },
    photos: json['photos'] as int?,
    missing: json['missing'] as int,
    bytes: json['bytes'] as int,
    isListed: json['isListed'] as bool? ?? true,
    letsAdd: json['letsAdd'] == true,
    copying: json['copying'] as String?,
  );
}

/// A memory as the server in the app knows it, with the names of its photos
typedef FoundMemory = ({
  String id,
  MemoryKind kind,
  int? year,
  String? name,
  String? person,
  String? title,
  DateTime date,
  bool isFavorite,
  List<String> photos,
  String cover,
});

/// How the sign-in may see Drime's storage, and what is in it. null: not known.
typedef AccountStorage = ({bool isToken, bool mayReadStorage, int? used, int? total, int? photoBytes});

/// The connection of this engine to the server.
class DrimeService {
  static DrimeService? _instance;
  static DrimeService get instance => _instance!;
  static bool get isRunning => _instance != null;

  @visibleForTesting
  static set instance(DrimeService service) => _instance = service;

  final Uri site;
  final String secret;

  static const cancelled = DrimeException.cancelled;

  const DrimeService(this.site, this.secret);

  String get endpoint => '$site/api';

  /// How many proposals of AI assistants wait for the person, as the server tells it
  static final waitingProposals = ValueNotifier<int>(0);
  static final _waiting = ReceivePort()..listen((count) => waitingProposals.value = count as int);

  /// Lines of the server wait here until the app's log takes them
  static final _logLines = ReceivePort();
  static bool _isForwardingLogs = false;

  /// The server runs in an isolate of its own, whose log lines go nowhere by themselves. Comes after the log started.
  void forwardLogs() {
    if (_isForwardingLogs) {
      return;
    }
    _isForwardingLogs = true;
    _logLines.cast<_LogLine>().listen((line) {
      Logger(line.logger).log(
        Level.LEVELS.firstWhere((level) => level.value == line.level, orElse: () => Level.INFO),
        line.message,
        line.error,
        line.stack == null ? null : StackTrace.fromString(line.stack!),
      );
    });
  }

  static void _sendLogs(SendPort app) {
    Logger.root.level = Level.INFO;
    Logger.root.onRecord.listen(
      (record) => app.send((
        level: record.level.value,
        logger: record.loggerName,
        message: record.message,
        error: record.error?.toString(),
        stack: record.stackTrace?.toString(),
      )),
    );
    // what nothing catches, in work that nobody waits for
    final errors = RawReceivePort((dynamic pair) {
      final [error, stack] = pair as List;
      Logger('Drime').severe('Not caught', error, stack == null ? null : StackTrace.fromString('$stack'));
    });
    Isolate.current.addErrorListener(errors.sendPort);
  }

  /// Starts the server in an isolate of its own, so that reading and sending never hold up the screen.
  /// [isInBackground]: nobody looks, so Drime is listed less often
  static Future<DrimeService> start({bool isInBackground = false}) async {
    final running = _instance;
    if (running != null) {
      return running;
    }
    final support = await getApplicationSupportDirectory();
    final directory = Directory('${support.path}/drime');
    final installation = await DrimeInstallation.open(directory, _deviceName);
    final places = await rootBundle.load('assets/places.bin');
    final agents = await rootBundle.load('assets/agent-server.js');
    final package = await PackageInfo.fromPlatform();
    final ready = ReceivePort();
    await Isolate.spawn<_Start>(
      _serve,
      (
        log: _logLines.sendPort,
        waiting: _waiting.sendPort,
        ready: ready.sendPort,
        token: RootIsolateToken.instance!,
        directory: directory.path,
        database: '${(await getApplicationDocumentsDirectory()).path}/immich.sqlite',
        places: Uint8List.sublistView(places),
        agents: Uint8List.sublistView(agents),
        app: '${package.version} (${package.buildNumber}, Android)',
        model: await _deviceModel(),
        isInBackground: isInBackground,
      ),
      debugName: 'drime',
      errorsAreFatal: false,
    );
    final port = await ready.first.timeout(const Duration(seconds: 30)) as int;
    return _instance = DrimeService(Uri.parse('http://127.0.0.1:$port'), installation.secret);
  }

  static Future<String> _deviceName() async {
    final info = await DeviceInfoPlugin().androidInfo;
    final name = info.name.trim();
    return name.isNotEmpty ? name : '${info.manufacturer} ${info.model}'.trim();
  }

  static Future<String> _deviceModel() async {
    final info = await DeviceInfoPlugin().androidInfo;
    return '${info.manufacturer} ${info.model}'.trim();
  }

  static Future<void> _serve(_Start start) async {
    BackgroundIsolateBinaryMessenger.ensureInitialized(start.token);
    DartPluginRegistrant.ensureInitialized();
    _sendLogs(start.log);
    final directory = Directory(start.directory);
    final installation = await DrimeInstallation.open(directory, () async => throw StateError('already named'));
    final places = DrimePlaceNames(start.places);
    final agentServer = AgentServerCode(start.agents);
    final connectivity = ConnectivityApi();
    final phone = AndroidSmartPhone(
      database: start.database,
      headers: {HttpHeaders.authorizationHeader: 'Bearer ${installation.secret}'},
    );
    final models = await phone.models();
    Future<bool> isFree() async => (await connectivity.getCapabilities()).contains(NetworkCapability.unmetered);
    final keeper = DrimeKeeper(installation, () {
      final api = DrimeApi(const DrimeSecureStore(), ending: const DrimeSecureStore.ending());
      return DrimeServer(
        api: api,
        library: DrimeLibrary(
          api,
          device: installation.device,
          model: start.model,
          deviceId: phone.deviceId,
          hashes: () => phone.localIds().keys,
          phoneDates: phone.dates,
          isBackupOn: phone.isBackupOn,
          directory: directory,
          maxAge: start.isInBackground ? DrimeLibrary.inBackground : DrimeLibrary.inFront,
        ),
        secret: installation.secret,
        directory: directory,
        places: places,
        videoPicture: phone.videoPicture,
        edit: phone.edit,
        shrink: phone.shrink,
        isFree: isFree,
        agents: (server, host) => AgentCenter(
          api: server.api.personal,
          host: host,
          vault: const AgentSecureVault(),
          directory: directory,
          mayUseNetwork: () async {
            final network = await connectivity.getCapabilities();
            return network.isUnmetered || server.usesMobileData && !network.isSavingData;
          },
          isSaving: () async => (await connectivity.getLimits()).isPowerSaving,
          onWaiting: start.waiting.send,
          code: agentServer,
          app: start.app,
        ),
        smart: models == null
            ? null
            : (server, account) {
                final store = SmartStore('${directory.path}/smart-$account.sqlite');
                return SmartIndex(
                  store: store,
                  looker: SmartBrain(library: 'libonnxruntime.so', models: models),
                  phone: phone,
                  api: server.api,
                  library: server.library,
                  isFree: isFree,
                  isSettled: () => server.isSettled,
                  isResting: () => server.isResting,
                  original: server.originalOf,
                  directory: directory,
                  copy: (photos) => AnalysisCopy(
                    store: store,
                    api: server.api,
                    folder: ({required bool create}) => SharedAlbums.folderIn(server.api, create: create),
                    device: () async => server.library.devices.id,
                    isFree: isFree,
                    photos: photos,
                    directory: directory,
                    account: account,
                  ),
                );
              },
      );
    });
    await keeper.run(start.ready.send);
  }

  /// Points the app to the server, whose port can be another one than last time.
  Future<void> attach(ApiService api) async {
    await Store.put(StoreKey.serverEndpoint, endpoint);
    await Store.put(StoreKey.serverUrl, endpoint);
    api.setEndpoint(endpoint);
    await NetworkRepository.setHeaders(const {}, [
      endpoint,
    ], token: Store.tryGet(StoreKey.accessToken) == null ? null : secret);
  }

  /// A call to the part of the server that Immich's does not have. Throws a [DrimeException] with what to tell the person.
  Future<Map<String, dynamic>> call(String path, [Map<String, Object?> body = const {}]) async {
    final client = HttpClient();
    try {
      final request = await _post(client, path, body);
      final response = await request.close();
      final json = jsonDecode(await utf8.decodeStream(response)) as Map<String, dynamic>;
      if (response.statusCode != HttpStatus.ok) {
        throw DrimeException(response.statusCode, '${json['message']}');
      }
      return json;
    } finally {
      client.close(force: true);
    }
  }

  /// Pictures a second of a video in Drime. null: not known
  Future<double?> frameRate(String asset) async => ((await call('frames', {'id': asset}))['fps'] as num?)?.toDouble();

  /// The lines of text on a picture, from its red, green, blue and alpha
  Future<List<PictureMark>> readText(({int width, int height, Uint8List bytes}) picture) async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(
        site.resolve('/api/drime/text?width=${picture.width}&height=${picture.height}'),
      );
      request.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $secret')
        ..contentType = ContentType.binary;
      request
        ..contentLength = picture.bytes.length
        ..add(picture.bytes);
      final response = await request.close();
      final json = jsonDecode(await utf8.decodeStream(response)) as Map<String, dynamic>;
      if (response.statusCode != HttpStatus.ok) {
        throw DrimeException(response.statusCode, '${json['message']}');
      }
      return [
        for (final line in json['lines'] as List)
          (
            text: line['text'] as String,
            corners: [
              for (final [x, y] in (line['corners'] as List).cast<num>().slices(2)) Offset(x.toDouble(), y.toDouble()),
            ],
          ),
      ];
    } finally {
      client.close(force: true);
    }
  }

  /// What the editor did to a photo; no recipe: nothing. `isUnknown`: a later version of the app edited it, and this one
  /// can't tell how.
  Future<({EditRecipe? recipe, bool isUnknown})> recipe(String asset) async {
    final reply = await call('edits', {'id': asset});
    return (recipe: EditRecipe.of(reply['recipe']), isUnknown: reply['isUnknown'] == true);
  }

  /// Returns once the edited picture is there. With a recipe that does nothing the photo is the original again.
  /// [replace]: the person wants to save over an edit this version can't read.
  Future<void> edit(String asset, EditRecipe recipe, {bool replace = false}) =>
      call('edits', {'id': asset, 'recipe': recipe.toJson(), if (replace) 'replace': true});

  /// What the page for sharing an album shows, after `action` was done (see `DrimeServer`).
  Future<AlbumSharing> share(String album, [String action = 'show', Map<String, Object?> how = const {}]) async =>
      AlbumSharing.fromJson(await call('share', {...how, 'album': album, 'action': action}));

  /// Copies what is missing of an album of the library into the shared album that belongs to it. `problem`: why some are
  /// not in it.
  Future<({AlbumSharing sharing, String? problem})> copyAlbum(
    String album, {
    required bool isPlain,
    required String job,
    void Function(int done, int total)? progress,
  }) async {
    await for (final line in _follow('share', {'album': album, 'action': 'copy', 'isPlain': isPlain, 'job': job})) {
      switch (line) {
        case {'state': final Map<String, dynamic> state, 'error': final Object? error}:
          return (sharing: AlbumSharing.fromJson(state), problem: '$error');
        case {'state': final Map<String, dynamic> state}:
          return (sharing: AlbumSharing.fromJson(state), problem: null);
        case {'done': final int done, 'total': final int total}:
          progress?.call(done, total);
      }
    }
    throw const DrimeException(0, 'Drime could not be reached.');
  }

  /// Puts copies of photos that are in Drime into a shared album. `reason`: why some are not in it
  Future<({int added, int failed, String? reason})> addShared(
    String album,
    List<String> ids, {
    void Function(int done, int total)? progress,
  }) async {
    await for (final line in _follow('share', {'album': album, 'action': 'add', 'ids': ids})) {
      switch (line) {
        case {'added': final int added, 'failed': final int failed}:
          return (added: added, failed: failed, reason: line['reason'] as String?);
        case {'done': final int done, 'total': final int total}:
          progress?.call(done, total);
      }
    }
    throw const DrimeException(0, 'Drime could not be reached.');
  }

  /// The lines of an answer that tells how far it is. One that says what went wrong is thrown.
  Stream<Map<String, dynamic>> _follow(String path, Map<String, Object?> body) async* {
    final client = HttpClient();
    try {
      final response = await (await _post(client, path, body)).close();
      if (response.statusCode != HttpStatus.ok) {
        final json = jsonDecode(await utf8.decodeStream(response)) as Map<String, dynamic>;
        throw DrimeException(response.statusCode, '${json['message']}');
      }
      final lines = response
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .timeout(const Duration(minutes: 2));
      await for (final text in lines) {
        final line = jsonDecode(text) as Map<String, dynamic>;
        if (line case {'error': final String error, 'status': final int status}) {
          throw DrimeException(status, error);
        }
        yield line;
      }
    } finally {
      client.close(force: true);
    }
  }

  /// What the page "AI assistants" shows, after `action` was done (see [AgentCenter.act]).
  Future<Map<String, dynamic>> agents([String action = 'state', Map<String, Object?> how = const {}]) =>
      call('agents', {...how, 'action': action});

  /// Files in Drime with the same content; the one to keep comes first.
  /// Photos worth another look, other ones each day
  Future<List<String>> featured() async => ((await call('featured'))['ids'] as List).cast<String>();

  /// What fits every one of these searches (`SmartAlbum.filters`)
  Future<List<String>> fitting(List<Map<String, Object?>> filters) async =>
      filters.isEmpty ? const [] : ((await call('find', {'all': filters}))['ids'] as List).cast<String>();

  /// What the library has that fits what is typed; without anything, what to begin with
  Future<SearchOffers> searchOffers(String query, List<String> words) async =>
      readOffers(await call('offer', {'query': query, 'words': words}));

  Future<int> countText(Map<String, Object?> search) async => (await call('count-text', search))['count'] as int;

  /// Which of these may be shown without anybody asking for them, such as on the Home Screen
  Future<Set<String>> featurable(Iterable<String> ids) async => {
    ...((await call('featured', {'of': ids.toList()}))['ids'] as List).cast<String>(),
  };

  /// These don't come up there any more.
  Future<void> removeFromFeatured(List<String> ids) => call('featured', {'remove': ids});

  Future<List<FoundMemory>> memories() async => [
    for (final memory in ((await call('memories'))['memories'] as List).cast<Map<String, dynamic>>())
      if (MemoryKind.values.asNameMap()[memory['kind']] case final kind?)
        (
          id: memory['id'] as String,
          kind: kind,
          year: memory['year'] as int?,
          name: memory['name'] as String?,
          person: memory['person'] as String?,
          title: memory['title'] as String?,
          date: DateTime.parse(memory['date'] as String),
          isFavorite: memory['isFavorite'] == true,
          photos: (memory['ids'] as List).cast<String>(),
          cover: memory['cover'] as String,
        ),
  ];

  /// `action`: favorite, delete, rename, less, remove, add, cover or make (see `drime_server_memories.dart`). None of them
  /// touches a photo.
  Future<void> changeMemory(String action, {String? id, Map<String, Object?> how = const {}}) =>
      call('memories', {...how, 'action': action, 'id': ?id});

  /// Newest first
  Future<List<({String? title, List<String> photos})>> trips() async => [
    for (final trip in ((await call('trips'))['trips'] as List).cast<Map<String, dynamic>>())
      (title: trip['title'] as String?, photos: (trip['ids'] as List).cast<String>()),
  ];

  /// The people who don't come up in memories and Featured Photos. The photos stay everywhere else.
  Future<Set<String>> quietPeople() async => {...((await call('quiet'))['people'] as List).cast<String>()};

  Future<void> setQuiet(String person, bool isQuiet) => call('quiet', {'person': person, 'on': isQuiet});

  /// The kinds of photos there are, with their number: only those that have any
  Future<Map<PhotoKind, int>> photoKinds() async {
    final kinds = (await call('categories'))['kinds'] as Map;
    return {
      for (final kind in PhotoKind.values)
        if (kinds[kind.name] case final int count) kind: count,
    };
  }

  /// This phone among the devices of the library. For [action] see `drime_server_devices.dart`.
  Future<Map<String, dynamic>> device([String action = 'state', Map<String, Object?> how = const {}]) =>
      call('device', {...how, 'action': action});

  Future<List<String>> photosOfKind(PhotoKind kind) async =>
      ((await call('categories', {'kind': kind.name}))['ids'] as List).cast<String>();

  /// For "Recently Viewed" and "Recently Shared". Nothing waits for it, and nothing fails without it.
  Future<void> noteViewed(String id) => call('categories', {
    'viewed': [id],
  }).then<void>((_) {}, onError: (_) {});

  Future<void> clearRecent(PhotoKind kind) => call('categories', {'clear': kind.name});

  Future<void> noteShared(List<String> ids) => call('categories', {'shared': ids}).then<void>((_) {}, onError: (_) {});

  Future<List<List<DrimeFileCopy>>> duplicates() async => [
    for (final group in (await call('duplicates'))['groups'] as List)
      [
        for (final item in group as List)
          (id: item['id'] as String, folder: item['folder'] as String, size: item['size'] as int),
      ],
  ];

  /// [remove] go to Drime's trash, after Drime confirmed the copy that stays.
  Future<void> merge(String keep, List<String> remove) => call('duplicates', {'keep': keep, 'remove': remove});

  /// Tells Drime's library which photos left this phone (null: the same as last time), so that they stay in it wherever
  /// their file is moved. Returns those that Drime no longer has.
  /// [isSeen]: the person took note of them.
  Future<Set<String>> freed(Set<String>? ids, {bool isSeen = false}) async => (await _freed(ids, isSeen: isSeen)).lost;

  /// Those [ids] that Drime has nothing of any more. [knowsAll]: every hidden photo is known, so that a picture nobody
  /// knows is none.
  Future<({Set<String> gone, bool knowsAll})> goneFromDrime(Set<String> ids) async {
    final (lost: _, :gone, :knowsAll) = await _freed(ids);
    return (gone: gone, knowsAll: knowsAll);
  }

  Future<({Set<String> lost, Set<String> gone, bool knowsAll})> _freed(Set<String>? ids, {bool isSeen = false}) async {
    final answer = await call('freed', {'ids': ?ids?.toList(), 'isSeen': isSeen});
    return (
      lost: (answer['lost'] as List).cast<String>().toSet(),
      gone: (answer['gone'] as List).cast<String>().toSet(),
      knowsAll: answer['knowsAll'] as bool,
    );
  }

  /// See [RestorePlace.inDrime].
  Future<({String own, Map<String, String> names, int hidden, List<RestoreItem> items})> originals() async {
    final reply = await call('originals');
    return (
      own: reply['own'] as String,
      names: (reply['names'] as Map).cast<String, String>(),
      hidden: reply['hidden'] as int,
      items: [
        for (final item in reply['items'] as List)
          (
            id: item['id'] as String,
            name: item['name'] as String,
            device: item['device'] as String,
            size: item['size'] as int,
            taken: DateTime.fromMillisecondsSinceEpoch(item['taken'] as int),
            sha256: item['sha256'] as String?,
            isEdited: item['edited'] == true,
            album: item['album'] as String?,
            motion: switch (item['motion']) {
              final Map motion => (
                id: motion['id'] as String,
                name: motion['name'] as String,
                size: motion['size'] as int,
                sha256: motion['sha256'] as String?,
              ),
              _ => null,
            },
          ),
      ],
    );
  }

  /// Whether people are kept in Drime as well, after `action` was done: `keep`, `stop`, or `erase` what is there.
  /// `isOlderThere`: the file of an older iPhone version may hold people too, which only an iPhone can take out.
  Future<PeopleState> peopleCopy([String action = 'state', bool isKept = false]) async {
    final reply = await call('people-copy', {'action': action, 'isKept': isKept});
    return (
      isAllowed: reply['isAllowed'] as bool?,
      canFind: reply['canFind'] as bool,
      isAnyoneKnown: reply['isAnyoneKnown'] as bool,
      isPossible: reply['isPossible'] as bool,
      isKept: reply['isKept'] as bool,
      isErasing: reply['isErasing'] as bool,
      isThere: reply['isThere'] as bool,
      isOlderThere: reply['isOlderThere'] as bool,
    );
  }

  /// Who invites, and what is hidden in shared albums
  Future<SharedHiddenState> sharedHidden() async => _sharedHidden(await call('shared-hidden'));

  /// Hides them on all devices of the person, or shows them (again)
  Future<SharedHiddenState> hideShared(List<HiddenThing> things, {required bool isHidden}) async => _sharedHidden(
    await call('shared-hidden', {
      'action': isHidden ? 'hide' : 'show',
      'entries': [
        for (final thing in things) {'kind': thing.kind.name, 'id': thing.id, 'name': thing.name},
      ],
    }),
  );

  static SharedHiddenState _sharedHidden(Map<String, dynamic> reply) => (
    invitations: [
      for (final album in reply['invitations'] as List)
        (folder: album['folder'] as int, album: album['album'] as String, person: _who(album['person'])),
    ],
    hidden: [
      for (final entry in reply['hidden'] as List)
        (
          kind: HiddenKind.values.byName(entry['kind'] as String),
          id: entry['id'] as int,
          name: entry['name'] as String?,
        ),
    ],
  );

  /// Whose a shared album is, or a photo or [comment] in it. `isOwn`: this account's
  Future<({int folder, String album, int? photo, bool isOwn, SharedWho? person})> aboutShared(
    String album, [
    String? asset,
    int? comment,
  ]) async {
    final reply = await call('shared-hidden', {'action': 'about', 'album': album, 'asset': asset, 'comment': ?comment});
    return (
      folder: reply['folder'] as int,
      album: reply['album'] as String,
      photo: reply['photo'] as int?,
      isOwn: reply['isOwn'] as bool,
      person: _who(reply['person']),
    );
  }

  /// The content of photos of this phone was read, or some are gone: search and people look at them. Nothing waits for it.
  Future<void> phoneChanged() => call('phone').then<void>((_) {}, onError: (_) {});

  Future<AccountStorage> accountStorage() async {
    final json = await call('account');
    return (
      isToken: json['isToken'] as bool,
      mayReadStorage: json['mayReadStorage'] as bool,
      used: json['used'] as int?,
      total: json['total'] as int?,
      photoBytes: json['photoBytes'] as int?,
    );
  }

  /// Whether the backup may send over mobile data: what else goes to Drime by itself keeps to the same
  Future<void> useMobileData(bool isAllowed) =>
      call('network', {'mobileData': isAllowed}).then<void>((_) {}, onError: (_) {});

  /// From the work in the background, and when the app is left: the assistants' changes are taken, and their list is
  /// written if it is due
  Future<void> wakeAgents({bool isLeaving = false}) =>
      agents('wake', {'isLeaving': isLeaving}).then<void>((_) {}, onError: (_) {});

  /// Changes that are not in Drime yet, after one more try to send them
  Future<bool> hasUnsent() async => (await call('unsent'))['unsent'] == true;

  /// The photos whose heart in the phone's gallery is asked for, besides its favorites
  Future<({List<String> ids, List<String> checksums})> wantedHearts() async {
    final json = await call('hearts');
    return (ids: (json['ids'] as List).cast<String>(), checksums: (json['checksums'] as List).cast<String>());
  }

  /// Tells what the gallery says. Returns the photos whose heart there has to become another one.
  Future<Map<String, bool>> tellHearts(List<GalleryHeart> hearts) async {
    final json = await call('hearts', {
      'hearts': [
        for (final heart in hearts) [heart.id, heart.checksum, heart.isFavorite],
      ],
    });
    return (json['wrong'] as Map).cast<String, bool>();
  }

  /// Originals are coming back to the phone, or no longer. Nothing waits for it, and nothing fails without it.
  Future<void> rest(bool isOn) => call('rest', {'on': isOn}).then<void>((_) {}, onError: (_) {});

  /// The gallery has these now.
  Future<void> wroteHearts(Map<String, bool> hearts) => call('hearts', {'wrote': hearts});

  /// Does Drime answer?
  Future<bool> isReachable() async {
    try {
      await call('reach');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Before photos are deleted: throws a [DrimeException] when Drime can't be asked now, or when one of them is not in the
  /// library any more.
  Future<void> checkKnown(List<String> ids) async {
    await call('reach');
    await call('known', {'ids': ids});
  }

  /// Hides photos by their [checksums], or shows them again, also before Drime has them.
  Future<void> hideContents(Set<String> checksums, {required bool isHidden}) =>
      call('hide', {'checksums': checksums.toList(), 'hidden': isHidden});

  /// Takes over a picture of a hidden photo, so that the locked folder can show it without a connection. Only this app can
  /// read it there, and it goes when the photo is shown again, is deleted for good, or somebody signs out.
  Future<void> keepPicture(String asset, File picture) => call('hidden-picture', {'id': asset, 'path': picture.path});

  /// Which of these photos in Drime have their small picture kept on this phone, and how much room all kept ones take.
  /// With [keep] they are kept first, as far as that works.
  Future<({Set<String> kept, int bytes})> offlinePictures(List<String> ids, {bool keep = false}) async {
    final json = await call('offline', {'ids': ids, 'keep': keep});
    return (kept: (json['ids'] as List).cast<String>().toSet(), bytes: json['bytes'] as int);
  }

  /// Removes all small pictures that are kept for when there is no connection.
  Future<void> clearOfflinePictures() => call('offline', {'clear': true});

  /// The file as it is in Drime, or a small picture of it, or the photo as the editor left it
  /// With [resume] it goes on after what is in the file already, which an interrupted download left there.
  Future<void> download(
    String asset,
    File file, {
    bool isSmall = false,
    bool isEdited = false,
    bool resume = false,
  }) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(
        site.resolve('/api/assets/$asset/${isSmall ? 'thumbnail?size=thumbnail' : 'original?edited=$isEdited'}'),
      );
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $secret');
      final before = resume && file.existsSync() ? await file.length() : 0;
      if (before > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$before-');
      }
      final response = await request.close();
      final isRest = response.statusCode == HttpStatus.partialContent;
      if (!isRest && response.statusCode != HttpStatus.ok) {
        throw DrimeException(response.statusCode, 'Not downloaded.');
      }
      await response
          .timeout(const Duration(minutes: 2))
          .pipe(file.openWrite(mode: isRest ? FileMode.append : FileMode.write));
    } finally {
      client.close(force: true);
    }
  }

  /// Waits while the server looks at pictures, which it does as long as the phone allows it, but at most [minutes].
  /// true: there is more to look at, and it could go on right away.
  Future<bool> look(int minutes) async => (await call('look', {'minutes': minutes}))['isMore'] == true;

  /// How far that is. `choose` with `isOn` or `isOnlyCharging`, `retry` those that failed, `regroup` people without a name
  Future<LookingState> looking([String action = 'state', Map<String, Object?> how = const {}]) async {
    final reply = await call('looking', {...how, 'action': action});
    return (
      isPossible: reply['isPossible'] == true,
      isOn: reply['isOn'] == true,
      isOnlyCharging: reply['isOnlyCharging'] == true,
      all: reply['all'] as int,
      done: reply['done'] as int,
      failed: reply['failed'] as int,
      isWorking: reply['isWorking'] == true,
      wait: SmartWait.values.asNameMap()[reply['wait']],
      perPicture: switch (reply['perPicture']) {
        final int time => Duration(milliseconds: time),
        _ => null,
      },
      people: reply['people'] as int,
    );
  }

  /// Says that somebody is not on these photos, which Immich can't be told in one call.
  /// Faces and whole groups that may be the person too, most alike first
  Future<List<({int face, String? person, int photos})>> reviewPerson(String person) async => [
    for (final match in ((await call('people/$person/review'))['matches'] as List).cast<Map<String, dynamic>>())
      (face: match['face'] as int, person: match['person'] as String?, photos: match['photos'] as int),
  ];

  /// The answer to that. A no is kept, and not asked about again.
  Future<void> answerPerson(
    String person, {
    required bool isThem,
    required List<int> faces,
    required List<String> people,
  }) => call('people/$person/answer', {'isThem': isThem, 'faces': faces, 'people': people});

  /// Everybody with a face that can be compared, most alike first
  Future<List<String>> alikePeople(String person) async =>
      ((await call('people/$person/alike'))['people'] as List).cast<String>();

  /// People who are often together in photos. With [people], a group of them is made, named or removed before.
  Future<List<PeopleGroup>> peopleGroups({List<String>? people, String? name, bool isRemoved = false}) async => [
    for (final group
        in ((await call('people/groups', {'people': ?people, 'name': ?name, 'isRemoved': isRemoved}))['groups'] as List)
            .cast<Map<String, dynamic>>())
      (id: group['id'] as String, people: (group['people'] as List).cast<String>(), name: group['name'] as String?),
  ];

  Future<void> removePerson(String person, List<String> assets) => call('people/$person/remove', {'assetIds': assets});

  Future<HttpClientRequest> _post(HttpClient client, String path, Map<String, Object?> body) async {
    final request = await client.postUrl(site.resolve('/api/drime/$path'));
    request.headers
      ..set(HttpHeaders.authorizationHeader, 'Bearer $secret')
      ..contentType = ContentType.json;
    request.write(jsonEncode(body));
    return request;
  }

  /// Lets Drime compare files of this phone with its own (`paths`: by item, see [DrimeServer]). Answers as they come.
  /// `sha256` is that of the file, and null when Drime does not hold it.
  Stream<({String id, String? sha256})> prove(Map<String, String> paths, {bool readBack = false}) async* {
    if (paths.isEmpty) {
      return;
    }
    final client = HttpClient();
    try {
      final response = await (await _post(client, 'prove', {'files': paths, 'readBack': readBack})).close();
      if (response.statusCode != HttpStatus.ok) {
        final json = jsonDecode(await utf8.decodeStream(response)) as Map<String, dynamic>;
        throw DrimeException(response.statusCode, '${json['message']}');
      }
      final lines = response
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .timeout(const Duration(minutes: 2));
      await for (final line in lines) {
        if (jsonDecode(line) case {'id': final String id, 'proven': final bool isProven} && final answer) {
          yield (id: id, sha256: isProven ? answer['sha256'] as String? : null);
        }
      }
    } finally {
      client.close(force: true);
    }
  }

  /// Those of these items, each with the SHA-256 of its proof, that Drime holds at this moment. Throws a [DrimeException]
  /// if Drime can't be asked.
  Future<Set<String>> stillHolds(Map<String, String> hashes) async => hashes.isEmpty
      ? const {}
      : {
          ...((await call('still', {'files': hashes}))['ids'] as List).cast<String>(),
        };

  /// Sends a file of this phone to Drime. The ID of its item, once Drime holds it. After [cancel] nothing more is sent.
  Future<String> backUp(
    Map<String, Object?> file, {
    void Function(int sent, int total)? progress,
    Future<void>? cancel,
  }) async {
    final client = HttpClient();
    final job = DrimeOAuth.random();
    var done = false;
    unawaited(
      cancel?.then((_) async {
        if (!done) {
          await call('backup/cancel', {'job': job}).then((_) {}, onError: (_) {});
        }
      }),
    );
    try {
      final request = await _post(client, 'backup', {...file, 'job': job});
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        final json = jsonDecode(await utf8.decodeStream(response)) as Map<String, dynamic>;
        throw DrimeException(response.statusCode, '${json['message']}');
      }
      // Drime shows a sign of life every ten seconds
      final lines = response
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .timeout(const Duration(minutes: 2));
      await for (final line in lines) {
        switch (jsonDecode(line)) {
          case {'id': final String id}:
            return id;
          case {'error': final String error, 'status': final int status}:
            throw DrimeException(status, error);
          case {'sent': final int sent, 'total': final int total}:
            progress?.call(sent, total);
        }
      }
      throw const DrimeException(0, 'The upload was interrupted.');
    } finally {
      done = true;
      client.close(force: true);
    }
  }
}
