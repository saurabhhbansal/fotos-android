import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart' show mergeSort;
import 'package:crypto/crypto.dart';
import 'package:immich_mobile/drime/agents/agent_applier.dart';
import 'package:immich_mobile/drime/agents/agent_catalog.dart';
import 'package:immich_mobile/drime/agents/agent_center.dart';
import 'package:immich_mobile/drime/agents/agent_format.dart';
import 'package:immich_mobile/drime/agents/agent_labels.dart';
import 'package:immich_mobile/drime/album_talk.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/drime/device_list.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_details.dart';
import 'package:immich_mobile/drime/drime_devices.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/drime_media_details.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/drime_place_names.dart';
import 'package:immich_mobile/drime/drime_records.dart';
import 'package:immich_mobile/drime/drime_sharing.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';
import 'package:immich_mobile/drime/featured_rules.dart';
import 'package:immich_mobile/drime/gallery_hearts.dart';
import 'package:immich_mobile/drime/memory_rules.dart';
import 'package:immich_mobile/drime/preview_cache.dart';
import 'package:immich_mobile/drime/shared_albums.dart';
import 'package:immich_mobile/drime/shared_hidden.dart';
import 'package:immich_mobile/drime/shared_notes.dart';
import 'package:immich_mobile/drime/smart/face_groups.dart';
import 'package:immich_mobile/drime/smart/fold.dart';
import 'package:immich_mobile/drime/smart/people.dart';
import 'package:immich_mobile/drime/smart/people_edits.dart';
import 'package:immich_mobile/drime/smart/people_fit.dart';
import 'package:immich_mobile/drime/smart/pixels.dart';
import 'package:immich_mobile/drime/smart/search_plan.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/drime/smart/smart_reader.dart';
import 'package:immich_mobile/drime/smart/smart_store.dart';
import 'package:immich_mobile/drime/trip_rules.dart';
import 'package:logging/logging.dart';

part 'drime_server_agents.dart';
part 'drime_server_categories.dart';
part 'drime_server_devices.dart';
part 'drime_server_duplicates.dart';
part 'drime_server_edits.dart';
part 'drime_server_featured.dart';
part 'drime_server_library.dart';
part 'drime_server_memories.dart';
part 'drime_server_offline.dart';
part 'drime_server_search.dart';
part 'drime_server_shared.dart';
part 'drime_server_smart.dart';
part 'drime_server_talk.dart';

final _log = Logger('Drime');

/// Work that nobody waits for: what goes wrong is only noted
void _later(String what, Future<Object?> work) {
  unawaited(
    work.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) => _log.warning('$what: ${errorKind(error)}', null, stack),
    ),
  );
}

/// Answers the calls the app makes to an Immich server from Drime, on 127.0.0.1 inside the app. The iPhone app does the
/// same in `LocalServer.swift`.
///
/// Every app on the phone can reach 127.0.0.1, so all calls but the first few in `_answer` need the [secret] that only
/// this app knows. Photos leave Drime only through its trash.
class DrimeServer {
  static const _json = 'application/json; charset=utf-8';

  /// An acknowledgement of this kind names something the app could not store (`SyncStreamService`)
  static const _failedAck = 'Failed|';

  /// How often a sync that waits for Drime shows that it is alive (the app gives up after 60 seconds of silence)
  final Duration heartbeat;
  final DrimeApi api;
  final DrimeLibrary library;
  final DrimeDetailsStore details;
  final SharedAlbums shared;
  final GalleryHearts hearts;

  /// null: places have no names
  final DrimePlaceNames? places;

  /// Makes a picture of the video at an address of this server, which needs the [secret]
  final Future<Uint8List?> Function(Uri video)? videoPicture;

  /// Writes a photo as the editor left it to a file; `original` is on this phone (its ID there) or a file.
  final Future<bool> Function(({String? localId, String? path}) original, EditRecipe recipe, String path)? edit;

  /// Looks at the pictures of an account; null: this phone can't
  final SmartIndex? Function(DrimeServer server, int account)? smart;

  /// Keeps the connection to AI assistants; null: there is none
  final AgentCenter Function(DrimeServer server, AgentHost host)? agents;
  final String secret;
  final Directory directory;

  HttpServer? _server;
  DrimeAccount? _account;
  _SignIn? _signIn;
  SmartIndex? _smart;
  late final _agentSide = _AgentSide(this);

  /// The library as assistants get it; for the tests
  AgentHost get agentHost => _agentSide;
  AgentCenter? _agents;

  /// What the app holds since its last completed sync: item → fingerprint. null: unknown, it has to start from nothing.
  Map<String, String>? _synced;
  final Map<String, Map<String, String>> _offered = {};

  /// What the app could not store of what it was sent, by its key in [_synced]: it is sent again the next time
  final Set<String> _failed = {};
  int _streams = 0;

  /// The person was told that the sign-in has ended
  bool _wasTold = false;

  final Set<WebSocket> _sockets = {};
  final Set<String> _cancelled = {};
  _CopyingAlbum? _copying;
  Timer? _telling;

  final Set<int> _notFeatured = {};

  /// What the person changed about memories; read when it is needed
  Map<String, dynamic>? _changedMemories;

  /// What the sentences mean that are asked for again and again
  final Map<String, Float32List> _sentences = {};

  /// What was looked at and shared here, by its kind, the latest first; read when it is needed
  Map<PhotoKind, List<String>>? _recently;
  Timer? _writingRecent;

  /// What the text on a picture says it is
  final Map<int, (String, Set<PhotoKind>)> _said = {};
  ({DateTime at, List<DrimeItem> items, Map<PhotoKind, List<int>> found})? _sorted;
  _Where? _places;

  /// The PIN that earlier versions had for the locked folder, salted and hashed. Now the phone's own lock opens it.
  String? _pin;
  bool _isUnlocked = false;
  int _wrongPins = 0;
  DateTime? _pinAgain;

  DrimeServer({
    required this.api,
    required this.library,
    required this.secret,
    required this.directory,
    this.places,
    this.videoPicture,
    this.edit,
    this.shrink,
    this.smart,
    this.agents,
    this.isFree = _never,
    this.heartbeat = const Duration(seconds: 10),
    this.retryPause = const Duration(seconds: 2),
  }) : details = DrimeDetailsStore(api, library, directory: directory, isFree: isFree),
       shared = SharedAlbums(api.personal, library, directory: directory),
       hearts = GalleryHearts(library, directory);

  /// Writes a JPEG of the picture file [original] to [path], no larger than [edge] on either side. null: the phone can't.
  final Future<bool> Function(String original, String path, int edge)? shrink;

  /// The longer side of the picture that the large view shows of a photo that is only in Drime
  static const previewEdge = 2048;

  /// Originals up to this size are as good as a preview
  static const _smallOriginal = 1 << 20;

  late final PreviewCache previews = PreviewCache(Directory('${directory.path}/previews'));

  /// Small pictures of photos that are only in Drime (see `_Offline`). Never removed for room.
  late final PreviewCache offlinePictures = PreviewCache(Directory('${directory.path}/offline'), limit: null);
  final Map<int, Future<File?>> _shrinking = {};

  /// Those no picture can be made of, so that they are not loaded for it again
  final Set<int> _unshrinkable = {};

  /// Whether the connection costs nothing (Wi-Fi)
  final Future<bool> Function() isFree;

  static Future<bool> _never() async => false;

  /// Between two tries to trade the code of a sign-in for the tokens
  final Duration retryPause;

  /// Likes and comments in shared albums
  late final AlbumTalk talk = AlbumTalk(shared, directory: directory);

  int get port => _server!.port;

  SmartIndex? get index => _smart;

  /// The app has read the whole library at least once.
  bool get isSettled => _synced?.isNotEmpty ?? false;

  /// Originals are being restored to the phone
  bool isResting = false;

  /// The backup may send over mobile data; the app says so
  bool usesMobileData = false;

  File get _stateFile => File('${directory.path}/state.json');

  /// Throws a [SocketException] when [port] is taken.
  Future<void> start(int port) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    server.autoCompress = false;
    server.idleTimeout = const Duration(minutes: 2);
    await directory.create(recursive: true);
    await _load();
    await library.load(_account?.id);
    await shared.load(_account);
    await talk.load(_account);
    await details.load();
    await hearts.load();
    _server = server;
    api.tokens
      ..ended = _signInEnded
      ..refused = _tellChange;
    unawaited(api.finishEnding());
    details.changed = _tellChange;
    library
      ..changed = _libraryChanged
      ..isShared = shared.holds
      ..sharedKnown = shared.known;
    shared.changed = _tellChange;
    _openSmart();
    if (_account != null) {
      unawaited(_read());
    }
    _agents = agents?.call(this, _agentSide);
    await _agents?.load();
    server.listen((request) => unawaited(_serve(request)));
  }

  Future<void> stop() async {
    _telling?.cancel();
    if (_writingRecent != null) {
      await _writeRecent();
    }
    for (final socket in _sockets.toList()) {
      await socket.close();
    }
    await _server?.close(force: true);
    _reading?.cancel();
    await _agents?.close();
    await shared.close();
    await _smart?.close();
    await details.close();
    // (what is cut off goes on with the next start)
    await Future.wait([
      for (final sending in _sendingEdits.values) sending.catchError((_) {}),
    ]).timeout(const Duration(seconds: 2), onTimeout: () => const []);
    await library.close();
    api.close();
  }

  Future<void> _load() async {
    try {
      final json = jsonDecode(await _stateFile.readAsString()) as Map<String, dynamic>;
      _synced = (json['synced'] as Map?)?.cast<String, String>();
      _wasTold = json['told'] == true;
      usesMobileData = json['mobileData'] == true;
      _pin = json['pin'] as String?;
      _wrongPins = json['wrongPins'] as int? ?? 0;
      _pinAgain = DateTime.tryParse('${json['pinAgain']}');
      _notFeatured.addAll((json['notFeatured'] as List? ?? const []).cast<int>());
      if (json['account'] case final Map account) {
        _account = (id: account['id'] as int, email: account['email'] as String, name: account['name'] as String);
      }
    } catch (_) {
      _synced = null;
    }
  }

  Future<void> _save() async {
    final account = _account;
    final partial = File('${_stateFile.path}.new');
    await partial.writeAsString(
      jsonEncode({
        'synced': _synced,
        'told': _wasTold,
        'mobileData': usesMobileData,
        'pin': _pin,
        'wrongPins': _wrongPins,
        'pinAgain': _pinAgain?.toIso8601String(),
        'notFeatured': _notFeatured.toList(),
        'account': account == null ? null : {'id': account.id, 'email': account.email, 'name': account.name},
      }),
      flush: true,
    );
    await partial.rename(_stateFile.path);
  }

  // Requests

  Future<void> _serve(HttpRequest request) async {
    try {
      await _answer(request);
    } on DrimeException catch (error) {
      // the rest are answers like any other: not there, a wrong PIN
      if (const {0, 401, 429}.contains(error.status) || error.status >= 500) {
        _log.warning('${request.method} ${request.uri.path}: ${errorKind(error)}');
      }
      await _fail(request, error.status >= 400 ? error.status : HttpStatus.badGateway, error.message);
    } on DrimeSignInException catch (error) {
      _log.warning('Signing in did not work');
      await _fail(request, HttpStatus.badGateway, _explain(error));
    } on HttpException {
      await _fail(request, HttpStatus.badGateway, 'The connection to Drime was lost.');
    } on SocketException {
      await _fail(request, HttpStatus.badGateway, 'The connection to Drime was lost.');
    } on TimeoutException {
      await _fail(request, HttpStatus.gatewayTimeout, 'Drime did not answer in time.');
    } catch (error, stack) {
      _log.severe('${request.method} ${request.uri.path}: ${errorKind(error)}', null, stack);
      await _fail(request, HttpStatus.internalServerError, '${error.runtimeType}');
    }
  }

  static Future<void> _fail(HttpRequest request, int status, String message) async {
    try {
      final response = request.response;
      try {
        response
          ..statusCode = status
          ..headers.set(HttpHeaders.contentTypeHeader, _json)
          ..headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      } on StateError {
        // part of the answer is already on its way: breaks it off, so that nobody takes it for whole
        await response.addStream(Stream.error(HttpException(message)));
        return;
      }
      response.write(jsonEncode({'message': message, 'error': message, 'statusCode': status}));
      await response.close();
    } catch (_) {
      return;
    }
  }

  static Future<void> _reply(HttpRequest request, Object? body, {int status = HttpStatus.ok}) async {
    request.response
      ..statusCode = status
      ..headers.set(HttpHeaders.contentTypeHeader, _json)
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..write(jsonEncode(body));
    await request.response.close();
  }

  /// Shows that this server knows the [secret], without telling it
  static String prove(String secret, String nonce) =>
      Hmac(sha256, utf8.encode(secret)).convert(utf8.encode(nonce)).toString();

  bool _isAllowed(HttpRequest request) {
    final bearer = request.headers.value(HttpHeaders.authorizationHeader);
    if (bearer != null && bearer.startsWith('Bearer ') && DrimeOAuth.same(bearer.substring(7), secret)) {
      return true;
    }
    return request.cookies.any((c) => c.name == 'immich_access_token' && DrimeOAuth.same(c.value, secret));
  }

  static Future<Map<String, dynamic>> _body(HttpRequest request) async {
    final text = await utf8.decodeStream(request);
    final json = text.isEmpty ? null : jsonDecode(text);
    return json is Map<String, dynamic> ? json : const {};
  }

  Future<void> _answer(HttpRequest request) async {
    if (request.headers.host != '127.0.0.1') {
      return _fail(request, HttpStatus.forbidden, 'Not for this address.');
    }
    final path = request.uri.path;
    final call = '${request.method} $path';
    switch (call) {
      case 'GET /oauth/callback':
        return _callback(request);
      case 'GET /.well-known/immich':
        return _reply(request, {
          'api': {'endpoint': '/api'},
        });
      case 'GET /api/server/ping':
        return _reply(request, {'res': 'pong'});
      case 'GET /api/drime/hello':
        return _reply(request, {'proof': prove(secret, request.uri.queryParameters['nonce'] ?? '')});
      case 'GET /api/server/version':
        // the Immich whose calls are answered here
        return _reply(request, {'major': 4, 'minor': 0, 'patch': 0, 'prerelease': null, 'featureLevel': 0});
    }
    if (!_isAllowed(request)) {
      return _fail(request, HttpStatus.unauthorized, 'Not signed in.');
    }
    final parts = path.split('/').skip(2).toList();
    if (parts.isEmpty) {
      return _fail(request, HttpStatus.notFound, 'There is nothing here.');
    }
    final isPhotoCall = const {
      'assets',
      'albums',
      'stacks',
      'trash',
      'memories',
      'view',
      'search',
    }.contains(parts.first);
    switch (call) {
      case 'GET /api/socket.io/':
        return _listen(request);
      case 'POST /api/drime/sign-in':
        return _startSignIn(request);
      case 'POST /api/drime/sign-in/finish':
        return _finishSignIn(request);
      case 'POST /api/drime/token':
        return _signInWithToken(request);
      case 'POST /api/drime/device':
        return _device(request);
      case 'POST /api/drime/reach':
        await api.me();
        return _reply(request, const <String, Object?>{});
      case 'POST /api/drime/known':
        final ids = (await _body(request))['ids'] as List? ?? const [];
        return _items(ids).length == ids.length
            ? _reply(request, const <String, Object?>{})
            : _fail(
                request,
                HttpStatus.notFound,
                'Some of these are not in your library any more. Nothing was deleted.',
              );
      case 'POST /api/drime/hide':
        final body = await _body(request);
        final isHidden = body['hidden'] == true;
        if (!isHidden && !_isUnlocked) {
          return _fail(request, HttpStatus.unauthorized, 'The locked folder is locked.');
        }
        final hashes = {
          for (final checksum in (body['checksums'] as List? ?? const []).cast<String>())
            // (an item whose content Drime does not know has one of its own)
            if (!checksum.startsWith('drime:')) DrimeItem.toHex(checksum),
        }.where((hash) => library.hidden.hidesHash(hash) != isHidden).toList();
        if (hashes.isNotEmpty) {
          await library.edit((now) {
            for (final hash in hashes) {
              library.hidden.setHash(hash, isHidden, now);
            }
          });
        }
        return _reply(request, const <String, Object?>{});
      case 'POST /api/drime/rest':
        // originals are coming back to the phone: looking at the photos rests meanwhile
        isResting = (await _body(request))['on'] == true;
        if (!isResting) {
          unawaited(_smart?.run());
        }
        return _reply(request, const <String, Object?>{});
      case 'POST /api/drime/offline':
        return _offline(request);
      case 'POST /api/drime/hidden-picture':
        final body = await _body(request);
        await _keepHiddenPicture(_entryId('${body['id']}')!, File(body['path'] as String));
        return _reply(request, const <String, Object?>{});
      case 'POST /api/drime/unsent':
        // before somebody signs out: is there anything Drime doesn't have, also after one more try?
        if (_hasUnsent) {
          await _sendRest();
        }
        return _reply(request, {'unsent': _hasUnsent});
      case 'POST /api/drime/hearts':
        final body = await _body(request);
        if (body['wrote'] case final Map wrote) {
          await hearts.wrote(wrote.cast<String, bool>());
          return _reply(request, const <String, Object?>{});
        }
        if (body['hearts'] case final List told) {
          final wrong = await hearts.look([
            for (final [id as String, checksum as String, isFavorite as bool] in told.cast<List>())
              (id: id, checksum: checksum, isFavorite: isFavorite),
          ]);
          return _reply(request, {'wrong': wrong});
        }
        final (:ids, :checksums) = hearts.wanted;
        return _reply(request, {'ids': ids, 'checksums': checksums});
      case 'POST /api/drime/network':
        usesMobileData = (await _body(request))['mobileData'] == true;
        await _save();
        return _reply(request, const <String, Object?>{});
      case 'POST /api/drime/account':
        return _aboutAccount(request);
      case 'POST /api/drime/state':
        return _reply(request, {'needsReconnect': await _needsReconnect(), 'hiddenBroken': library.hiddenBroken});
      case 'POST /api/drime/state/tell':
        // true once for each ended sign-in: whoever asks tells the person
        final isNews = !_wasTold && await _needsReconnect();
        if (isNews) {
          _wasTold = true;
          await _save();
        }
        return _reply(request, {'tell': isNews});
      case 'POST /api/drime/backup':
        return _backup(request);
      case 'POST /api/drime/prove':
        return _prove(request);
      case 'POST /api/drime/still':
        return _still(request);
      case 'POST /api/drime/backup/cancel':
        _cancelled.add('${(await _body(request))['job']}');
        return _reply(request, const <String, Object?>{});
      case 'POST /api/drime/people-copy':
        return _peopleCopy(request);
      case 'POST /api/drime/phone':
        await _phoneChanged();
        return _reply(request, const <String, Object?>{});
      case 'POST /api/drime/freed':
        return _freed(request);
      case 'POST /api/drime/originals':
        return _originals(request);
      case 'POST /api/drime/duplicates':
        return _duplicates(request);
      case 'POST /api/drime/featured':
        return _featured(request);
      case 'POST /api/drime/memories':
        return _memoriesCall(request);
      case 'POST /api/drime/trips':
        return _trips(request);
      case 'POST /api/drime/quiet':
        return _quiet(request);
      case 'POST /api/drime/categories':
        return _categories(request);
      case 'POST /api/drime/offer':
        return _offer(request);
      case 'POST /api/drime/count-text':
        return _countText(request);
      case 'POST /api/drime/find':
        return _findAll(request);
      case 'POST /api/drime/shared-hidden':
        return _sharedHidden(request);
      case 'POST /api/drime/share':
        return _share(request);
      case 'POST /api/drime/agents' when _agents != null:
        final body = await _body(request);
        return _reply(request, await _agents!.act('${body['action']}', body));
      case 'POST /api/drime/frames':
        final entry = switch (_entryId('${(await _body(request))['id']}')) {
          null => null,
          final id => library.entry(id),
        };
        return _reply(request, {'fps': entry == null ? null : await details.frameRate(entry)});
      case 'POST /api/drime/text':
        return _readText(request);
      case 'POST /api/drime/edits':
        return _edits(request);
      case 'POST /api/drime/look':
        // the app's background work stays as long as this takes
        final minutes = (await _body(request))['minutes'] as int? ?? 1;
        final before = _smart?.progress.done ?? 0;
        // (at the same time: pictures on the phone don't need the connection the rest waits for)
        await Future.wait([
          _sendEdits().then((_) => details.run()),
          ?_smart?.run(),
        ]).timeout(Duration(minutes: minutes), onTimeout: () => const []);
        final after = _smart?.progress;
        return _reply(request, {
          'isMore': after != null && after.done > before && after.done + after.failed < after.all && after.wait == null,
        });
      case 'POST /api/drime/looking':
        return _looking(request);
      case 'GET /api/server/features':
        return _reply(request, {
          for (final feature in _features) feature: false,
          'trash': true,
          'search': true,
          'map': true,
          'reverseGeocoding': places != null,
          for (final feature in ['smartSearch', 'facialRecognition', 'ocr']) feature: _smart != null,
        });
      case 'GET /api/server/config':
        return _reply(request, _config);
      case 'GET /api/server/storage':
        return _storage(request);
      case 'POST /api/auth/validateToken':
        // also with a sign-in that Drime has ended: what this phone knows stays until the person signs out
        return _reply(request, {'authStatus': _account != null || await api.tokens.current() != null});
      case 'POST /api/auth/logout' || 'POST /api/drime/sign-out':
        await _inTurn(_forget);
        return _reply(request, {'successful': true, 'redirectUri': ''});
      case 'GET /api/users/me':
        return _reply(request, _userJson(await _me()));
      case 'GET /api/users/me/preferences':
        return _reply(request, _preferences);
      case 'GET /api/users':
      case 'GET /api/partners':
      case 'GET /api/memories':
        return _reply(request, const <Object>[]);
      case 'GET /api/auth/status':
        return _reply(request, {'isElevated': _isUnlocked, 'password': false, 'pinCode': _pin != null});
      case 'POST /api/auth/session/unlock' when await _needsReconnect():
        return _fail(request, HttpStatus.forbidden, 'Sign in to Drime again to open the locked folder.');
      case 'POST /api/drime/unlock' when await _needsReconnect():
        return _fail(request, HttpStatus.forbidden, 'Sign in to Drime again to open the locked folder.');
      case 'POST /api/drime/unlock':
        // the phone's own lock was opened, or it has none
        _isUnlocked = true;
        return _reply(request, const <String, Object?>{});
      case 'POST /api/auth/session/unlock':
        await _checkPin('${(await _body(request))['pinCode'] ?? ''}');
        return _noContent(request);
      case 'POST /api/auth/session/lock':
        _isUnlocked = false;
        return _noContent(request);
      case 'POST /api/sync/stream':
        return _sync(request);
      case 'POST /api/sync/ack':
        return _acknowledge(request);
      case 'DELETE /api/sync/ack':
        _synced = null;
        await _save();
        return _noContent(request);
    }
    if (request.method == 'GET' && parts.length >= 3 && parts.first == 'assets') {
      final id = _entryId(parts[1]);
      switch (parts.skip(2).join('/')) {
        case 'thumbnail' when id != null:
          return _thumbnail(request, id);
        case 'video/playback' when id != null && _clipOf(id) > 0:
          return _clip(request, _visible(id), _clipOf(id));
        case 'original' || 'video/playback' when id != null:
          return _original(request, id);
      }
    }
    if ((parts.first == 'people' || parts.skip(1).firstOrNull == 'people') && await _peopleCall(request, parts)) {
      return;
    }
    if (await _sharedCall(request, request.method, parts)) {
      return;
    }
    if (isPhotoCall && await _photoCall(request, request.method, parts)) {
      return;
    }
    return _fail(request, HttpStatus.notImplemented, 'This is not part of the first version yet.');
  }

  static Future<void> _noContent(HttpRequest request) {
    request.response.statusCode = HttpStatus.noContent;
    return request.response.close();
  }

  // The locked folder

  static String _hashPin(String pin, String salt) {
    var hash = utf8.encode('$salt$pin');
    for (var i = 0; i < 20000; i++) {
      hash = Uint8List.fromList(sha256.convert(hash).bytes);
    }
    return '$salt:${base64Encode(hash)}';
  }

  /// Opens the locked folder with the PIN of an earlier version, on a phone that has no lock of its own. After five wrong
  /// ones each further try has to wait twice as long, also when the app was started again meanwhile.
  Future<void> _checkPin(String pin) async {
    final again = _pinAgain;
    if (again != null && DateTime.now().isBefore(again)) {
      throw const DrimeException(429, 'Too many wrong PINs. Please wait a moment.');
    }
    final right = _pin;
    if (right == null || !DrimeOAuth.same(_hashPin(pin, right.split(':').first), right)) {
      _wrongPins++;
      _pinAgain = _wrongPins < 5 ? null : DateTime.now().add(Duration(seconds: 30 << min(_wrongPins - 5, 11)));
      await _save();
      throw const DrimeException(400, 'Wrong PIN.');
    }
    if (_wrongPins > 0) {
      _wrongPins = 0;
      _pinAgain = null;
      await _save();
    }
    _isUnlocked = true;
  }

  // News

  /// How long changes are collected before the app hears of them
  static const _collect = Duration(seconds: 3);

  /// The app listens to Immich through Socket.IO (its version 4, on Engine.IO 4). Of that only this much is needed.
  Future<void> _listen(HttpRequest request) async {
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      return _fail(request, HttpStatus.badRequest, 'Only for web sockets.');
    }
    // OkHttp hangs up on Dart's answer about compression (client_max_window_bits), and would come back every second
    final socket = await WebSocketTransformer.upgrade(request, compression: CompressionOptions.compressionOff);
    final id = DrimeOAuth.random(15);
    socket.add(
      '0${jsonEncode({'sid': id, 'upgrades': const <String>[], 'pingInterval': 25000, 'pingTimeout': 20000, 'maxPayload': 1000000})}',
    );
    final ping = Timer.periodic(const Duration(seconds: 25), (_) => socket.add('2'));
    try {
      await for (final message in socket) {
        if (message == '40') {
          socket.add('40${jsonEncode({'sid': id})}');
          _sockets.add(socket);
        } else if (message == '1' || message == '41') {
          break;
        }
      }
    } finally {
      ping.cancel();
      _sockets.remove(socket);
      await socket.close();
    }
  }

  Timer? _reading;

  void _libraryChanged() {
    _tellChange();
    _agents?.libraryChanged();
    _reading ??= Timer(const Duration(seconds: 5), () {
      _reading = null;
      unawaited(_read());
    });
  }

  /// First what the files say, as that is quick, then what is on the pictures.
  Future<void> _read() async {
    await _sendEdits();
    await details.run();
    await _smart?.run();
  }

  void _tellChange() => _telling ??= Timer(_collect, () {
    _telling = null;
    for (final socket in _sockets) {
      socket.add('42${jsonEncode(const ['on_asset_update', <String, Object?>{}])}');
    }
  });

  // Sign-in

  Future<void> _startSignIn(HttpRequest request) async {
    final body = await _body(request);
    final signIn = _signIn = _SignIn(DrimeOAuth.redirect(port));
    final attempts = DrimeOAuth.attempts;
    final rawAttempt = body['attempt'];
    final scopes = rawAttempt is int && rawAttempt >= 0 && rawAttempt < attempts.length
        ? attempts[rawAttempt]
        : body['withoutStorage'] == true
        ? DrimeOAuth.scopes.where((scope) => scope != DrimeOAuth.storage).toList()
        : attempts.first;
    final url = DrimeOAuth.authorize(
      site: api.site,
      redirect: signIn.redirect,
      state: signIn.state,
      challenge: DrimeOAuth.challenge(signIn.verifier),
      scopes: scopes,
    );
    return _reply(request, {'url': url.toString()});
  }

  /// What Drime sends back through the browser: right state, once.
  Future<void> _callback(HttpRequest request) async {
    final signIn = _signIn;
    final query = request.uri.queryParametersAll;
    final state = query['state'];
    if (signIn == null || state == null || state.length != 1 || !DrimeOAuth.same(state.single, signIn.state)) {
      return _page(
        request,
        HttpStatus.badRequest,
        'This answer does not belong to this sign-in. Start again in the app.',
      );
    }
    if (!signIn.answer.isCompleted) {
      final error = query['error']?.firstOrNull;
      final code = query['code']?.firstOrNull;
      if (error == null && (code == null || code.isEmpty)) {
        return _page(request, HttpStatus.badRequest, 'This is not a valid answer.');
      }
      signIn.answer.complete((code: code, error: error));
    }
    request.response.headers.set(HttpHeaders.locationHeader, DrimeOAuth.doneUrl);
    return _page(request, HttpStatus.found, 'Done. You can close this page and return to the app.');
  }

  static Future<void> _page(HttpRequest request, int status, String text) {
    request.response
      ..statusCode = status
      ..headers.set(HttpHeaders.contentTypeHeader, 'text/html; charset=utf-8')
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..headers.set('Referrer-Policy', 'no-referrer')
      ..write(
        '<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">'
        '<title>Fotos</title><body style="font:17px sans-serif;margin:3em 1.5em;text-align:center"><p>$text</p>'
        '<p><a href="${DrimeOAuth.doneUrl}">Return to the app</a></p></body></html>',
      );
    return request.response.close();
  }

  Future<void> _finishSignIn(HttpRequest request) async {
    final signIn = _signIn;
    final isEmpty = (await _body(request))['isEmpty'] == true;
    if (signIn == null) {
      return _fail(request, HttpStatus.conflict, 'The sign-in was interrupted. Please try again.');
    }
    final answer = await signIn.answer.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () => (code: null, error: 'interrupted'),
    );
    if (identical(_signIn, signIn)) {
      _signIn = null;
    }
    final code = answer.code;
    if (code == null || answer.error != null) {
      return _fail(request, HttpStatus.badRequest, switch (answer.error) {
        'invalid_scope' => 'invalid_scope',
        'access_denied' =>
          'Drime did not connect this app. If you did not decline it yourself, the app has probably reached the number '
              'of people Drime allows before it has reviewed the app. Connect with an access token instead.',
        'interrupted' => 'The sign-in was interrupted. Please try again.',
        _ => 'Drime could not complete the sign-in. Try again later or connect with an access token.',
      });
    }
    final (status, body) = await _exchange(code, signIn);
    final tokens = DrimeTokens.fromReply(status, body, now: DateTime.now());
    if (DrimeOAuth.missing(DrimeOAuth.needed, tokens.scope).isNotEmpty && tokens.scope.isNotEmpty) {
      unawaited(_giveBack(tokens));
      return _fail(
        request,
        HttpStatus.forbidden,
        'The app may not save photos in your Drime. Sign in again and allow files and folders on the page.',
      );
    }
    return _inTurn(() => _connect(request, tokens, isEmpty: isEmpty));
  }

  /// Trades the code for the tokens. The app has just come back from the browser, and a phone often needs a moment then:
  /// where no answer came, it is asked twice more. Only for the code: a renewal is never sent twice.
  Future<(int, String)> _exchange(String code, _SignIn signIn) async {
    for (var attempt = 1; ; attempt++) {
      try {
        return await api.form('/oauth/token', {
          'grant_type': 'authorization_code',
          'code': code,
          'redirect_uri': signIn.redirect,
          'client_id': DrimeOAuth.clientId,
          'code_verifier': signIn.verifier,
        });
      } catch (error) {
        if (attempt == 3 || error is! IOException && error is! TimeoutException) {
          rethrow;
        }
        await Future<void>.delayed(retryPause);
      }
    }
  }

  static String _explain(DrimeSignInException error) => switch (error.failure) {
    DrimeSignInFailure.client =>
      'Drime could not complete the sign-in (${error.reason}). Connect with an access token.',
    DrimeSignInFailure.temporary => 'Drime did not answer the sign-in. Please try again.',
    _ => 'The sign-in was interrupted. Please try again.',
  };

  Future<void> _signInWithToken(HttpRequest request) async {
    final body = await _body(request);
    final token = '${body['token'] ?? ''}'.trim();
    if (token.isEmpty) {
      return _fail(request, HttpStatus.badRequest, 'Enter an access token.');
    }
    return _inTurn(() => _connect(request, DrimeTokens.personal(token), isEmpty: body['isEmpty'] == true));
  }

  Future<void> _changing = Future.value();

  /// Signing in waits for a sign-out that is still going on: it would take the new sign-in with it.
  Future<void> _inTurn(Future<void> Function() change) {
    final result = _changing.then((_) => change());
    _changing = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// What belongs to the person who was signed in, not to the phone
  Future<void> _forgetPerson() async {
    _pin = null;
    _wrongPins = 0;
    _pinAgain = null;
    _notFeatured.clear();
    await _forgetMemories();
    if (_hiddenPictures.existsSync()) {
      await _hiddenPictures.delete(recursive: true);
    }
    await _forgetRecent();
  }

  /// A sign-in that is not used. Only this access token: ending the other one would sign out every device of the account.
  Future<void> _giveBack(DrimeTokens tokens) async {
    if (tokens.isPersonal) {
      return;
    }
    try {
      await api.form('/oauth/revoke', {'token': tokens.access, 'client_id': DrimeOAuth.clientId});
    } catch (_) {
      // it runs out by itself
    }
  }

  /// An account is known, but its sign-in no longer works: only signing in again helps.
  Future<bool> _needsReconnect() async => _account != null && await api.tokens.needsSignIn();

  void _signInEnded() {
    _isUnlocked = false;
    _tellChange();
  }

  /// Everything this phone knows is about one account. The same one goes on with it; another one is refused, and nothing
  /// changes. [isEmpty]: the app has nothing of the library any more, so it gets all of it.
  Future<void> _connect(HttpRequest request, DrimeTokens tokens, {bool isEmpty = false}) async {
    final DrimeAccount account;
    try {
      account = await api.me(token: tokens.access);
    } catch (error) {
      unawaited(_giveBack(tokens));
      if (error is DrimeException && error.status == 401) {
        return _fail(request, HttpStatus.forbidden, 'Drime rejected the access token.');
      }
      rethrow;
    }
    if (_account == null && library.isKnown) {
      // which account it is was lost: the sign-in there is may still tell
      try {
        await _me();
      } catch (_) {
        // unknown
      }
    }
    final owner = DrimeOAuth.owner(known: _account?.id, account: account.id, hasLibrary: library.isKnown);
    switch (owner) {
      case DrimeOwner.other || DrimeOwner.unknown:
        unawaited(_giveBack(tokens));
        return _fail(
          request,
          DrimeOAuth.otherAccount,
          owner == DrimeOwner.other
              ? 'This is another Drime account than the one your library belongs to, so nothing was changed. To switch '
                    'accounts, sign out of the old one first.'
              : 'Drime could not confirm that this is the account your library belongs to, so nothing was changed. Sign '
                    'out first, then sign in again.',
        );
      case DrimeOwner.same:
        await _keepSignIn(tokens);
        if (isEmpty) {
          _synced = null;
          _offered.clear();
        }
      case DrimeOwner.first:
        await library.clear();
        await library.devices.signedIn(account.id);
        await hearts.clear();
        await _keepSignIn(tokens);
        _synced = null;
        _offered.clear();
        await library.adopt(account.id);
        await shared.clear(account);
        await talk.clear(account);
        await _clearRead();
        await _forgetPerson();
    }
    _isUnlocked = false;
    _wasTold = false;
    _account = account;
    await _save();
    _openSmart();
    if (owner == DrimeOwner.same) {
      // the app syncs now: that finds what is new in Drime and sends what was changed here since the sign-in ended
      library.outdate();
    }
    return _reply(request, {'accessToken': secret, 'isSame': owner == DrimeOwner.same});
  }

  /// Stores a new sign-in. One that the phone can't keep is given back, so that it does not stay valid at Drime.
  Future<void> _keepSignIn(DrimeTokens tokens) async {
    try {
      await api.tokens.replace(tokens);
    } catch (error) {
      _log.severe('The sign-in could not be stored: ${errorKind(error)}');
      unawaited(_giveBack(tokens));
      throw const DrimeException(HttpStatus.internalServerError, 'The sign-in could not be saved on this phone.');
    }
  }

  bool get _hasUnsent => library.hasUnsent || shared.hasUnsent;

  /// Albums, captions and what is hidden, also in shared albums, as far as Drime does not have them yet
  Future<void> _sendRest() async {
    Future<void> attempt(Future<void> sending) =>
        sending.timeout(const Duration(seconds: 5), onTimeout: () {}).catchError((_) {});
    await Future.wait([attempt(library.share()), if (shared.hasUnsent) attempt(shared.shareHidden())]);
  }

  /// Signs this phone out, at Drime as well. The other devices of the account stay signed in.
  Future<void> _forget() async {
    await _agents?.signedOut();
    await _agentSide.forget();
    await _sendRest();
    await library.clear(account: _account?.id);
    await library.devices.signedOut();
    await hearts.clear();
    final tokens = await api.tokens.current().catchError((_) => null);
    await api.tokens.replace(null);
    if (tokens != null) {
      await api.endAccess(tokens);
    }
    _synced = null;
    _offered.clear();
    _account = null;
    _isUnlocked = false;
    _wasTold = false;
    await _forgetPerson();
    await shared.clear(null);
    await talk.clear(null);
    await _clearRead();
    await _save();
  }

  Future<DrimeAccount> _me() async {
    final known = _account;
    if (known != null) {
      return known;
    }
    final account = _account = await api.me();
    await library.devices.isOf(account.id);
    await shared.load(account);
    await talk.load(account);
    await _save();
    _openSmart();
    return account;
  }

  // The account as the app wants it

  static String _id(int kind, int id) => '00000000-0000-4000-800$kind-${id.toRadixString(16).padLeft(12, '0')}';
  static String assetId(int entry) => _id(0, entry);
  static String userId(int account) => _id(1, account);

  static int? _entryId(String id) =>
      RegExp(r'^00000000-0000-4000-8000-[0-9a-f]{12}$').hasMatch(id) ? int.parse(id.substring(24), radix: 16) : null;

  static const _epoch = '2020-01-01T00:00:00.000Z';

  /// What Immich's people choose on its web page. The app only looks at the memories.
  static final Map<String, Object?> _preferences = {
    'albums': {'defaultAssetOrder': 'desc'},
    'appriseNotifications': {
      for (final name in ['albumInvite', 'albumUpdate', 'enabled', 'useServerConfig']) name: false,
      'tag': '',
      'urls': const <String>[],
    },
    'cast': {'gCastEnabled': false},
    'download': {'archiveSize': 0, 'includeEmbeddedVideos': false},
    'emailNotifications': {'albumInvite': false, 'albumUpdate': false, 'enabled': false},
    'folders': {'enabled': true, 'sidebarWeb': false},
    'memories': {'duration': 5, 'enabled': true, 'sidebarWeb': false},
    'people': {'enabled': true, 'sidebarWeb': false, 'updateStrategy': 'self'},
    'purchase': {'hideBuyButtonUntil': _epoch, 'showSupportBadge': false},
    'ratings': {'enabled': false},
    'recentlyAdded': {'sidebarWeb': false},
    'sharedLinks': {'enabled': false, 'sidebarWeb': false},
    'tags': {'enabled': false, 'sidebarWeb': false},
  };

  static Map<String, Object?> _userJson(DrimeAccount account) => {
    'id': userId(account.id),
    'email': account.email,
    'name': account.name,
    'avatarColor': 'primary',
    'clusterGroupId': userId(account.id),
    'createdAt': _epoch,
    'updatedAt': _epoch,
    'deletedAt': null,
    'isAdmin': false,
    'license': null,
    'oauthId': '',
    'profileChangedAt': _epoch,
    'profileImagePath': '',
    'quotaSizeInBytes': null,
    'quotaUsageInBytes': 0,
    'shouldChangePassword': false,
    'status': 'active',
    'storageLabel': null,
  };

  static const _features = [
    'configFile',
    'duplicateDetection',
    'email',
    'facialRecognition',
    'importFaces',
    'oauth',
    'oauthAutoLaunch',
    'ocr',
    'passwordLogin',
    'realtimeTranscoding',
    'sidecar',
    'smartSearch',
  ];

  static const _config = {
    'externalDomain': '',
    'isInitialized': true,
    'isOnboarded': true,
    'loginPageMessage': '',
    'maintenanceMode': false,
    'mapDarkStyleUrl': 'https://tiles.openfreemap.org/styles/dark',
    'mapLightStyleUrl': 'https://tiles.openfreemap.org/styles/liberty',
    'minFaces': 3,
    'oauthAccountManagementUrl': '',
    'oauthButtonText': 'Drime',
    'publicUsers': false,
    'trashDays': 30,
    'userDeleteDelay': 7,
  };

  /// What the account page shows of Drime. What is not known is left out, never told as nothing.
  Future<void> _aboutAccount(HttpRequest request) async {
    final tokens = await api.tokens.current();
    DrimeUsage? usage;
    try {
      usage = await api.usage();
    } on DrimeException catch (error) {
      _log.info('The storage is not known: ${errorKind(error)}');
    }
    // the files of "Camera uploads": originals, the motion of Live Photos and edits
    final files = library.isKnown ? library.items.where((item) => item.folder != null && !item.isTrashed) : null;
    return _reply(request, {
      'isToken': tokens?.isPersonal ?? false,
      'mayReadStorage': tokens?.mayReadUsage ?? false,
      'used': usage?.used,
      'total': usage?.total,
      'photoBytes': files?.fold<int>(0, (sum, item) => sum + item.entry.size),
    });
  }

  Future<void> _storage(HttpRequest request) async {
    final usage = await api.usage() ?? (used: 0, total: 0);
    final free = usage.total > usage.used ? usage.total - usage.used : 0;
    return _reply(request, {
      'diskSize': _size(usage.total),
      'diskUse': _size(usage.used),
      'diskAvailable': _size(free),
      'diskSizeRaw': usage.total,
      'diskUseRaw': usage.used,
      'diskAvailableRaw': free,
      'diskUsagePercentage': usage.total == 0 ? 0.0 : usage.used * 100 / usage.total,
    });
  }

  static String _size(int bytes) {
    var value = bytes.toDouble();
    var unit = 0;
    const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB'];
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(1)} ${units[unit]}';
  }

  // Library

  /// Only what changed since the last sync the app completed.
  Future<void> _sync(HttpRequest request) async {
    final types = ((await _body(request))['types'] as List? ?? const []).toSet();
    final account = await _me();
    final response = request.response
      ..statusCode = HttpStatus.ok
      ..bufferOutput = false
      ..headers.set(HttpHeaders.contentTypeHeader, 'application/jsonlines+json; charset=utf-8')
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store');

    void line(String type, Map<String, Object?> data, String ack) =>
        response.write('${jsonEncode({'type': type, 'data': data, 'ack': ack})}\n');

    final synced = _synced;
    if (synced == null) {
      line('SyncResetV1', const {}, 'SyncResetV1|');
      return response.close();
    }
    line('SyncAckV1', const {}, 'SyncAckV1|');
    final waiting = Timer.periodic(heartbeat, (_) => line('SyncAckV1', const {}, 'SyncAckV1|'));
    try {
      await library.ready();
    } finally {
      waiting.cancel();
    }

    final user = _userJson(account);
    final owner = userId(account.id);
    final person = {
      for (final key in ['id', 'email', 'name', 'avatarColor', 'deletedAt', 'profileChangedAt']) key: user[key],
      'hasProfileImage': false,
    };
    final auth = types.contains('AuthUsersV2') ? 'AuthUserV2' : 'AuthUserV1';
    line(auth, {
      ...person,
      for (final key in ['isAdmin', 'oauthId', 'quotaSizeInBytes', 'quotaUsageInBytes', 'storageLabel']) key: user[key],
      'pinCode': null,
    }, '$auth|');
    line('UserV1', person, 'UserV1|');
    // reads them now and then; what is new comes with the next sync
    _later('Reading shared albums', shared.refresh());
    _later('Tidying hidden pictures', _tidyHiddenPictures());
    _later('Tidying previews', _tidyPreviews());
    final strangers = {for (final stranger in _strangers()) stranger['id']! as String: stranger}..remove(owner);
    // before the photos and albums that belong to them
    for (final stranger in strangers.values) {
      line('UserV1', stranger, 'UserV1|user ${stranger['id']}');
    }

    library.readPhoneDates();
    final now = <String, String>{};
    final changed = <(bool, Map<String, Object?>, Map<String, Object?>)>[];
    final stackOf = _stackOf();
    final present = <String>{};
    for (final item in library.items) {
      final asset = _asset(item, owner, stackOf);
      final exif = _exif(item);
      final id = asset['id']! as String;
      present.add(id);
      now[id] = _fingerprint([asset, exif]);
      if (synced[id] != now[id]) {
        changed.add((item.isTrashed, asset, exif));
      }
    }
    for (final id in strangers.keys) {
      now['user $id'] = '';
    }
    for (final album in shared.albums) {
      for (final photo in album.photos) {
        // the app drops what is in no album, so the motion of a Live Photo is only named with its picture
        final asset = _sharedAsset(photo);
        final exif = _sharedExif(photo);
        final id = asset['id']! as String;
        if (now.containsKey(id)) {
          continue;
        }
        now[id] = _fingerprint([asset, exif]);
        if (synced[id] != now[id]) {
          changed.add((false, asset, exif));
        }
      }
    }

    // everything else hangs on the photos: sent after them, and taken away before them
    final rest = <(String, Map<String, Object?>, String)>[];
    void add(String key, String type, Map<String, Object?> data) {
      now[key] = _fingerprint(data);
      if (synced[key] != now[key]) {
        rest.add((type, data, key));
      }
    }

    for (final stack in _notes.sets(DrimeNotes.stacks)) {
      final photos = _in(stack);
      if (photos.length > 1) {
        add('stack ${stack.id}', 'StackV1', {
          'id': stack.id,
          'ownerId': owner,
          'createdAt': stack.created.toIso8601String(),
          'updatedAt': stack.changed.toIso8601String(),
          'primaryAssetId': assetId(_cover(stack, photos)!.entry.id),
        });
      }
    }
    for (final album in _notes.sets(DrimeNotes.albums)) {
      final photos = _in(album);
      final id = album.id;
      add('album $id', 'AlbumV3', _album(album, photos));
      add('owner $id', 'AlbumUserV1', {'albumId': id, 'userId': owner, 'role': 'owner'});
      for (final item in photos) {
        final asset = assetId(item.entry.id);
        add('in $id $asset', 'AlbumToAssetV1', {'albumId': id, 'assetId': asset});
      }
    }
    for (final album in shared.albums) {
      final id = _Shared.sharedId(album);
      add('album $id', 'AlbumV3', _sharedAlbum(album));
      for (final (person, role) in _roles(album)) {
        add('with $id $person', 'AlbumUserV1', {'albumId': id, 'userId': person, 'role': role});
      }
      for (final photo in album.photos) {
        final asset = assetId(photo.entry.id);
        add('in $id $asset', 'AlbumToAssetV1', {'albumId': id, 'assetId': asset});
      }
    }

    _addSmart(owner, types.contains('AssetFacesV3') ? 'AssetFaceV3' : 'AssetFaceV2', add);
    final texts = _texts();
    for (final MapEntry(key: asset, value: lines) in texts.entries) {
      now['text $asset'] = _fingerprint(lines);
    }

    final gone = synced.keys.where((key) => !now.containsKey(key)).map((key) => key.split(' ')).toList();
    void gonePart(String type, Map<String, Object?> data, List<String> key) =>
        line(type, data, '$type|${key.join(' ')}');
    for (final parts in gone.where((parts) => parts.length > 1)) {
      switch (parts) {
        case ['in', final album, final asset] when now.containsKey('album $album'):
          gonePart('AlbumToAssetDeleteV1', {'albumId': album, 'assetId': asset}, parts);
        case ['of', final memory, final asset] when now.containsKey('memory $memory'):
          gonePart('MemoryToAssetDeleteV1', {'memoryId': memory, 'assetId': asset}, parts);
        case ['with', final album, final person] when now.containsKey('album $album'):
          gonePart('AlbumUserDeleteV1', {'albumId': album, 'userId': person}, parts);
        case ['album', final album]:
          gonePart('AlbumDeleteV1', {'albumId': album}, parts);
        case ['memory', final memory]:
          gonePart('MemoryDeleteV1', {'memoryId': memory}, parts);
        case ['stack', final stack]:
          gonePart('StackDeleteV1', {'stackId': stack}, parts);
        case ['person', final person]:
          gonePart('PersonDeleteV1', {'personId': person}, parts);
        case ['face', final face]:
          gonePart('AssetFaceDeleteV1', {'assetFaceId': face}, parts);
      }
    }
    // the text of a picture goes and comes as a whole
    final time = DateTime.now().toUtc().toIso8601String();
    for (final key in synced.keys.where((key) => key.startsWith('text ') && synced[key] != now[key])) {
      final asset = key.substring('text '.length);
      line('AssetOcrDeleteV1', {'assetId': asset, 'id': asset, 'deletedAt': time}, 'AssetOcrDeleteV1|$key');
    }
    for (final MapEntry(key: asset, value: lines) in texts.entries) {
      if (synced['text $asset'] != now['text $asset']) {
        rest.addAll(lines.map((line) => ('AssetOcrV1', line, 'text $asset')));
      }
    }
    // first what is gone: a new file may have the content, and so the checksum, of one that went
    for (final [id] in gone.where((parts) => parts.length == 1)) {
      line('AssetDeleteV1', {'assetId': id}, 'AssetDeleteV1|$id');
    }
    // in the same way one that went to the trash gives its checksum back before another file takes it
    changed.sort((a, b) => (a.$1 ? 0 : 1).compareTo(b.$1 ? 0 : 1));
    await _inPortions(response, changed, (item) => line('AssetV2', item.$2, 'AssetV2|${item.$2['id']}'));
    await _inPortions(response, changed, (item) => line('AssetExifV1', item.$3, 'AssetExifV1|${item.$2['id']}'));
    await _inPortions(response, rest, (item) => line(item.$1, item.$2, '${item.$1}|${item.$3}'));
    // last, as everything of theirs has gone
    for (final parts in gone) {
      if (parts case ['user', final person] when person != owner) {
        gonePart('UserDeleteV1', {'userId': person}, parts);
      }
    }

    final stream = '${DateTime.now().microsecondsSinceEpoch}-${_streams++}';
    _offered[stream] = now;
    line('SyncCompleteV1', const {}, 'SyncCompleteV1|$stream');
    await response.close();
  }

  static Future<void> _inPortions<T>(HttpResponse response, List<T> items, void Function(T) write) async {
    for (final (index, item) in items.indexed) {
      write(item);
      if (index % 500 == 499) {
        await response.flush();
      }
    }
  }

  Future<void> _acknowledge(HttpRequest request) async {
    for (final ack in ((await _body(request))['acks'] as List? ?? const []).whereType<String>()) {
      if (ack.startsWith(_failedAck)) {
        // (what is sent every time anyway has no key)
        if (ack.length > _failedAck.length) {
          _failed.add(ack.substring(_failedAck.length));
        }
      } else if (ack == 'SyncResetV1|') {
        _synced = {};
        await _save();
      } else if (ack.startsWith('SyncCompleteV1|')) {
        final offered = _offered.remove(ack.substring('SyncCompleteV1|'.length));
        if (offered != null) {
          _offered.clear();
          for (final key in _failed) {
            // no fingerprint looks like this, so what is there is sent again, and what is gone is taken away again
            offered[key] = '!';
          }
          _failed.clear();
          final wasSettled = isSettled;
          _synced = offered;
          await _save();
          if (!wasSettled) {
            // now it is known which photos are only on this phone
            _reading ??= Timer(const Duration(seconds: 5), () {
              _reading = null;
              unawaited(_read());
            });
          }
        }
      }
    }
    return _noContent(request);
  }

  static String _fingerprint(Object data) =>
      base64Encode(sha256.convert(utf8.encode(jsonEncode(data))).bytes.sublist(0, 12));

  // Pictures

  DrimeEntry _visible(int id) {
    final item = library.item(id);
    if (item == null) {
      if (shared.entry(id) case final entry?) {
        return entry;
      }
      throw const DrimeException(404, 'Not in the library.');
    }
    if (item.isHidden && !_isUnlocked) {
      throw const DrimeException(401, 'The locked folder is locked.');
    }
    return item.entry;
  }

  /// Drime's own small picture; for a large view, or where Drime made none, the original (pictures only).
  Future<void> _thumbnail(HttpRequest request, int id) async {
    final entry = _visible(id);
    try {
      return await _picture(request, id, entry);
    } on DrimeException catch (error) {
      final kept = _hiddenPicture(id);
      if (error.status != 0 || !(library.item(id)?.isHidden ?? false) || !kept.existsSync()) {
        rethrow;
      }
      await _jpeg(request, kept, cacheControl: 'no-store');
    }
  }

  // Pictures of hidden photos, for when Drime can't be reached

  Directory get _hiddenPictures => Directory('${directory.path}/hidden-pictures');
  File _hiddenPicture(int id) => File('${_hiddenPictures.path}/$id.jpg');

  Future<void> _keepHiddenPicture(int id, File picture) async {
    await _hiddenPictures.create(recursive: true);
    await picture.copy('${_hiddenPicture(id).path}.new');
    await File('${_hiddenPicture(id).path}.new').rename(_hiddenPicture(id).path);
    await picture.delete();
  }

  /// Those of photos that are shown again, or gone for good
  Future<void> _tidyHiddenPictures() async {
    if (!_hiddenPictures.existsSync() || !library.isKnown) {
      return;
    }
    for (final file in _hiddenPictures.listSync().whereType<File>()) {
      final id = int.tryParse(file.uri.pathSegments.last.split('.').first);
      final item = id == null ? null : library.item(id);
      // (one that was just sent may not be listed yet)
      final isNew = DateTime.now().difference(file.lastModifiedSync()) < const Duration(minutes: 10);
      if (item == null && !isNew || item != null && !item.isHidden) {
        await file.delete();
      }
    }
  }

  /// Removes those of photos that are gone for good
  Future<void> _tidyPreviews() async {
    if (library.isKnown) {
      bool isGone(String name) {
        final id = int.tryParse(name.split('-').first);
        return id == null || library.item(id) == null;
      }

      await previews.removeWhere(isGone);
      await offlinePictures.removeWhere(isGone);
    }
  }

  Future<void> _picture(HttpRequest request, int id, DrimeEntry entry) async {
    final large = request.uri.queryParameters['size'] != 'thumbnail';
    if (request.uri.queryParameters['edited'] != 'false') {
      if (_editOf(entry) case final edit? when await _editedPicture(request, entry, edit, isSmall: !large)) {
        return;
      }
    }
    if (large && !DrimeMedia.isVideo(entry)) {
      if (request.uri.queryParameters['size'] == 'preview' && await _preview(request, entry)) {
        return;
      }
      return _original(request, id);
    }
    if (_keptPicture(entry) case final kept?) {
      return _jpeg(request, kept, cacheControl: 'private, max-age=31536000, immutable');
    }
    final path = entry.thumbnail;
    if (path != null) {
      try {
        return await _pass(request, await api.thumbnail(path), cache: true);
      } on DrimeException catch (error) {
        if (error.status == 0 || error.status == 401 || error.status >= 429) {
          rethrow;
        }
      }
      final fresh = (await library.renewed(id)).thumbnail;
      if (fresh != null && fresh != path) {
        return _pass(request, await api.thumbnail(fresh), cache: true);
      }
    }
    if (DrimeMedia.isVideo(entry)) {
      return _videoPicture(request, entry);
    }
    return _original(request, id);
  }

  // Drime makes no pictures of videos

  Directory get _portraits => Directory('${directory.path}/portraits');
  Directory get _pictures => Directory('${directory.path}/video-pictures');
  Directory get _edited => Directory('${directory.path}/edited');
  final Map<int, Future<File?>> _picturing = {};
  final Map<String, Future<File>> _editing = {};
  final Map<int, Future<void>> _sendingEdits = {};

  /// Photos edited on this phone since the app was started
  final Set<int> _editedHere = {};

  /// Making one reads a part of the video: two at a time.
  final List<Completer<void>> _waiting = [];
  int _atWork = 0;

  Future<void> _videoPicture(HttpRequest request, DrimeEntry entry) async {
    final file = await (_picturing[entry.id] ??= _makePicture(entry));
    if (file == null || !file.existsSync()) {
      return _fail(request, HttpStatus.notFound, 'There is no picture of this video.');
    }
    await _jpeg(request, file, cacheControl: 'private, max-age=31536000, immutable');
  }

  /// Fails only once per start of the app, so that a video nothing can be made of is not read again and again.
  Future<File?> _makePicture(DrimeEntry entry) async {
    final file = File('${_pictures.path}/${entry.id}-${entry.size}.jpg');
    if (file.existsSync()) {
      return file;
    }
    final make = videoPicture;
    if (make == null) {
      return null;
    }
    if (_atWork >= 2) {
      final turn = Completer<void>();
      // the one asked for last is the one on the screen
      _waiting.add(turn);
      await turn.future;
    } else {
      _atWork++;
    }
    try {
      final picture = await make(originalOf(entry.id)).timeout(const Duration(seconds: 40));
      if (picture == null || picture.isEmpty) {
        return null;
      }
      await _pictures.create(recursive: true);
      final partial = File('${file.path}.new');
      await partial.writeAsBytes(picture, flush: true);
      return await partial.rename(file.path);
    } catch (_) {
      return null;
    } finally {
      if (_waiting.isEmpty) {
        _atWork--;
      } else {
        _waiting.removeLast().complete();
      }
    }
  }

  /// What was read from the files of the account
  Future<void> _clearRead() async {
    await details.clear();
    await _closeSmart();
    _picturing.clear();
    _editing.clear();
    _sendingEdits.clear();
    _editedHere.clear();
    if (_edited.existsSync()) {
      await _edited.delete(recursive: true);
    }
    if (_pictures.existsSync()) {
      await _pictures.delete(recursive: true);
    }
    _shrinking.clear();
    _unshrinkable.clear();
    await previews.clear();
    await offlinePictures.clear();
  }

  /// The address of an original, for those who know the [secret]
  Uri originalOf(int entry) => Uri.parse('http://127.0.0.1:$port/api/assets/${assetId(entry)}/original');

  Future<void> _original(HttpRequest request, int id) async {
    final entry = _visible(id);
    if (request.uri.queryParameters['edited'] == 'true') {
      if (_editOf(entry) case final edit? when await _editedPicture(request, entry, edit, isSmall: false)) {
        return;
      }
    }
    if (library.entry(id) != null) {
      details.want(entry);
    }
    final reply = await api.download(entry.hash, range: request.headers.value(HttpHeaders.rangeHeader));
    // Drime calls everything application/octet-stream
    return _pass(request, reply, cache: !_isLargePhoto(entry), type: entry.mime ?? DrimeMedia.mime(entry.name));
  }

  /// The length of the video inside a motion photo; 0 for every other file
  int _clipOf(int id) => details.of(_visible(id))?.clip ?? 0;

  /// The video of a motion photo, which is the end of its file: only that is loaded from Drime.
  Future<void> _clip(HttpRequest request, DrimeEntry entry, int length) async {
    final range = _range(request.headers.value(HttpHeaders.rangeHeader), length);
    final (from, to) = range ?? (0, length - 1);
    final bytes = await details.part(entry, entry.size - length + from, to - from + 1);
    final response = request.response..statusCode = range == null ? HttpStatus.ok : HttpStatus.partialContent;
    response.headers
      ..set(HttpHeaders.contentTypeHeader, 'video/mp4')
      ..set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (range != null) {
      response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-$to/$length');
    }
    response.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  /// The first and last byte of [length] that a `Range` header asks for; null: all of them
  static (int, int)? _range(String? header, int length) {
    final match = RegExp(r'^bytes=([0-9]*)-([0-9]*)$').firstMatch(header ?? '');
    final (first, last) = (int.tryParse(match?.group(1) ?? ''), int.tryParse(match?.group(2) ?? ''));
    if (first == null) {
      return last == null || last <= 0 ? null : (max(0, length - last), length - 1);
    }
    return first >= length ? null : (first, min(last ?? length - 1, length - 1));
  }

  /// A photo whose original would push many small pictures out of the app's cache
  static bool _isLargePhoto(DrimeEntry entry) =>
      entry.size > _smallOriginal &&
      !DrimeMedia.isVideo(entry) &&
      // a preview stands still
      !const {'gif', 'webp'}.contains(DrimeApi.extension(entry.name));

  /// Answers with the preview of a large photo, making it first. false: there is none, and the original has to do.
  Future<bool> _preview(HttpRequest request, DrimeEntry entry) async {
    if (shrink == null || !_isLargePhoto(entry) || _unshrinkable.contains(entry.id)) {
      return false;
    }
    // (another size is another content)
    final name = '${entry.id}-${entry.size}';
    final file =
        await previews.get(name) ??
        // (removeWhere: remove would hand back this very future, which would then wait for itself)
        await (_shrinking[entry.id] ??= _makePreview(
          entry,
          name,
        ).whenComplete(() => _shrinking.removeWhere((id, _) => id == entry.id)));
    if (file == null) {
      return false;
    }
    // kept here, not a second time in the app's cache
    await _jpeg(request, file, cacheControl: 'no-store');
    return true;
  }

  static Future<void> _jpeg(HttpRequest request, File file, {required String cacheControl}) async {
    request.response.headers
      ..set(HttpHeaders.contentTypeHeader, 'image/jpeg')
      ..set(HttpHeaders.cacheControlHeader, cacheControl)
      ..contentLength = await file.length();
    await request.response.addStream(file.openRead());
    await request.response.close();
  }

  Future<File?> _makePreview(DrimeEntry entry, String name) async {
    final original = File('${previews.directory.path}/$name.original');
    try {
      await previews.directory.create(recursive: true);
      final reply = await api.download(entry.hash);
      await reply.pipe(original.openWrite());
      final file = await previews.put(name, (path) => shrink!(original.path, path, previewEdge));
      if (file == null) {
        _unshrinkable.add(entry.id);
      }
      return file;
    } on FileSystemException {
      // no room for it
      return null;
    } finally {
      if (original.existsSync()) {
        await original.delete();
      }
    }
  }

  static Future<void> _pass(HttpRequest request, HttpClientResponse from, {required bool cache, String? type}) async {
    final response = request.response..statusCode = from.statusCode;
    if (from.contentLength >= 0) {
      response.contentLength = from.contentLength;
    }
    for (final name in [HttpHeaders.contentRangeHeader, HttpHeaders.acceptRangesHeader]) {
      if (from.headers.value(name) case final value?) {
        response.headers.set(name, value);
      }
    }
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      type ?? from.headers.value(HttpHeaders.contentTypeHeader) ?? 'application/octet-stream',
    );
    if (cache) {
      response.headers.set(HttpHeaders.cacheControlHeader, 'private, max-age=31536000, immutable');
    }
    await response.addStream(from);
    await response.close();
  }

  // Backup

  /// Which files on this phone Drime holds byte for byte: `files` maps the app's photos to paths; what follows a `#`
  /// tells several files of one photo apart. The answer is a line per
  /// file, `id` and `proven`, and `sha256` of what is. Whatever fails counts as not proven.
  Future<void> _prove(HttpRequest request) async {
    final body = await _body(request);
    await _requireOriginalsMayLeave();
    final files = (body['files'] as Map? ?? const {}).cast<String, String>().entries.toList();
    final readBack = body['readBack'] == true && await isFree();
    final response = request.response
      ..statusCode = HttpStatus.ok
      ..bufferOutput = false
      ..headers.set(HttpHeaders.contentTypeHeader, 'application/jsonlines+json; charset=utf-8');
    final waiting = Timer.periodic(heartbeat, (_) => response.write('{}\n'));
    var next = 0;
    Future<void> worker() async {
      while (next < files.length) {
        final MapEntry(key: id, value: path) = files[next++];
        String? hash;
        try {
          final entry = _entryId(id.split('#').first);
          hash = entry == null ? null : await library.proof(entry, File(path), readBack: readBack);
        } on Exception {
          hash = null;
        }
        response.write('${jsonEncode({'id': id, 'proven': hash != null, 'sha256': ?hash})}\n');
      }
    }

    try {
      await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    } finally {
      waiting.cancel();
    }
    await response.close();
  }

  /// Every removal of originals asks here first ([_prove], [_still]): a newer version, on another device of the library,
  /// can have added a cloud this one can't check.
  Future<void> _requireOriginalsMayLeave() async {
    if (await library.keepsOriginals()) {
      throw const DrimeException(
        DrimeException.unknownCloud,
        'Your library uses a cloud this version of Fotos doesn’t know. Update Fotos to free up space.',
      );
    }
  }

  /// Which of `files` (the app's photos, each with the SHA-256 of its proof) Drime holds at this moment: `ids`
  Future<void> _still(HttpRequest request) async {
    final files = ((await _body(request))['files'] as Map? ?? const {}).cast<String, String>();
    await _requireOriginalsMayLeave();
    final held = await library.stillHolds({
      for (final MapEntry(key: id, value: hash) in files.entries) ?_entryId(id): hash,
    });
    await _reply(request, {
      'ids': [for (final id in held) assetId(id)],
    });
  }

  /// One file of this phone, by its path. The answer is a line per step: `sent` and `total`, at the end `id` or `error`.
  Future<void> _backup(HttpRequest request) async {
    final body = await _body(request);
    final file = File('${body['path']}');
    if (!file.existsSync()) {
      return _fail(request, HttpStatus.notFound, 'The file is no longer on this phone.');
    }
    final response = request.response
      ..statusCode = HttpStatus.ok
      ..bufferOutput = false
      ..headers.set(HttpHeaders.contentTypeHeader, 'application/jsonlines+json; charset=utf-8');
    void line(Map<String, Object?> data) => response.write('${jsonEncode(data)}\n');
    final job = '${body['job']}';
    line(const {});
    final waiting = Timer.periodic(heartbeat, (_) => line(const {}));
    try {
      final taken = body['taken'] as int?;
      // a file that another app shared: what is known about it is in the file
      final read = taken == null ? await DrimeDetailsStore.readFile(file) : null;
      final before = _before(_entryId('${body['editOf']}'));
      final entry = await library.backUp(
        (
          file: file,
          name: _nameAfter(before, body['name'] as String),
          album: body['album'] as String?,
          taken:
              read?.taken ??
              DateTime.fromMillisecondsSinceEpoch(
                taken ?? body['modified'] as int? ?? file.lastModifiedSync().millisecondsSinceEpoch,
                isUtc: true,
              ),
          isDated: taken != null || read?.taken != null,
          latitude: (body['latitude'] as num?)?.toDouble() ?? read?.latitude,
          longitude: (body['longitude'] as num?)?.toDouble() ?? read?.longitude,
          width: body['width'] as int? ?? read?.width,
          height: body['height'] as int? ?? read?.height,
          checksum: body['checksum'] as String?,
        ),
        progress: (sent, total) {
          if (_cancelled.contains(job)) {
            throw const DrimeException(DrimeException.cancelled, 'Cancelled.');
          }
          line({'sent': sent, 'total': total});
        },
        instead: _entryId('${body['instead']}'),
        beside: before,
      );
      if (before != null) {
        // (it is in Drime, whatever becomes of this)
        await _takePlace(entry, before, isNeeded: body['isPreviousUsed'] == true).catchError((_) {});
      }
      await details.readFrom(file, entry).catchError((Object error) => _log.info('Details: ${errorKind(error)}'));
      final (id, checksum) = (body['localId'], body['checksum']);
      if (id is String && checksum is String && body['isFavorite'] == true) {
        // (without it the next look at the gallery finds it)
        final heart = (id: id, checksum: checksum, isFavorite: true);
        await hearts.look([heart], uploaded: entry).then((_) {}, onError: (_) {});
      }
      line({'id': assetId(entry.id)});
    } on DrimeException catch (error) {
      if (error.status != DrimeException.cancelled) {
        _log.warning('An upload failed: ${errorKind(error)}');
      }
      line({'error': error.message, 'status': error.status});
    } on FileSystemException catch (error) {
      line(
        error.osError?.errorCode == 28
            ? const {'error': 'There is no space left on this phone.', 'status': DrimeException.phoneIsFull}
            : const {'error': 'The file could not be read.', 'status': HttpStatus.unprocessableEntity},
      );
    } on IOException {
      line(const {'error': 'Drime could not be reached.', 'status': 0});
    } finally {
      waiting.cancel();
      _cancelled.remove(job);
    }
    await response.close();
  }
}

class _SignIn {
  final String redirect;
  final state = DrimeOAuth.random();
  final verifier = DrimeOAuth.random(48);
  final answer = Completer<({String? code, String? error})>();

  _SignIn(this.redirect);
}
