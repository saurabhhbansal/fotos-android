import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:immich_mobile/drime/drime_oauth.dart';
import 'package:immich_mobile/drime/stored_sum.dart';

/// A file or folder in Drime (`/drive/file-entries`, upload replies).
class DrimeEntry {
  final int id;
  final String name;
  final String type;

  /// Identifier for downloads, not a hash of the content
  final String hash;
  final int? parentId;
  final int size;

  /// SHA-256 of the content (hex), when the uploader sent it or Drime computed it
  final String? fileHash;
  final String? mime;
  final DateTime? capturedAt;
  final DateTime? lastModified;
  final DateTime? createdAt;

  /// When it went to the trash, as far as known
  final DateTime? deletedAt;
  final String? thumbnail;

  const DrimeEntry({
    required this.id,
    required this.name,
    required this.type,
    required this.hash,
    this.parentId,
    this.size = 0,
    this.fileHash,
    this.mime,
    this.capturedAt,
    this.lastModified,
    this.createdAt,
    this.deletedAt,
    this.thumbnail,
  });

  bool get isFolder => type == 'folder';

  /// Drime answers numbers, sometimes as strings.
  static int? _int(Object? value) => value == null ? null : num.tryParse('$value')?.toInt();

  static String? _string(Object? value) => value is String && value.isNotEmpty ? value : null;

  /// Only times that say their zone, like the iPhone app
  static DateTime? _date(Object? value) =>
      value is String && RegExp(r'T.*(Z|[+-]\d\d:?\d\d)$').hasMatch(value) ? DateTime.tryParse(value)?.toUtc() : null;

  static DateTime? _millis(Object? value) {
    final millis = _int(value);
    return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
  }

  factory DrimeEntry.fromJson(Map<String, dynamic> json) {
    final id = _int(json['id']);
    if (id == null) {
      throw const DrimeException.unexpected();
    }
    return DrimeEntry(
      id: id,
      name: _string(json['name']) ?? '',
      type: _string(json['type']) ?? 'file',
      hash: _string(json['hash']) ?? '',
      parentId: _int(json['parent_id']),
      size: _int(json['file_size']) ?? 0,
      fileHash: _string(json['file_hash'])?.toLowerCase(),
      mime: _string(json['mime']),
      capturedAt: _date(json['captured_at']),
      lastModified: _millis(json['client_last_modified']),
      createdAt: _date(json['created_at']),
      deletedAt: _date(json['deleted_at']),
      thumbnail: _string(json['thumbnail_url']),
    );
  }

  /// The same file with something else known about it
  DrimeEntry copyWith(Map<String, Object?> json) => DrimeEntry.fromJson({...toJson(), ...json});

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'type': type,
    'hash': hash,
    'parent_id': parentId,
    'file_size': size,
    'file_hash': fileHash,
    'mime': mime,
    'captured_at': capturedAt?.toIso8601String(),
    'client_last_modified': lastModified?.millisecondsSinceEpoch,
    'created_at': createdAt?.toIso8601String(),
    'deleted_at': deletedAt?.toIso8601String(),
    'thumbnail_url': thumbnail,
  };
}

typedef DrimeAccount = ({int id, String email, String name});
typedef DrimeUsage = ({int used, int total});

/// What kind of thing went wrong, for the log. An error's own words can hold names out of the library.
String errorKind(Object error) => error is DrimeException ? 'Drime ${error.status}' : '${error.runtimeType}';

class DrimeException implements Exception {
  /// HTTP status; 0 when Drime could not be reached or sent something unexpected
  final int status;
  final String message;

  /// Status of an upload for which this phone has no space left
  static const phoneIsFull = 460;

  /// Status of an upload that can't go anywhere: the folder the person chose for it is no longer there
  static const folderIsGone = 461;

  /// Status of a check before originals leave the phone: the library is on a cloud this version can't check
  static const unknownCloud = 462;

  /// Status of an upload for which Drime has no space left
  static const isFull = 507;

  /// Status of an upload that somebody stopped
  static const cancelled = 499;

  const DrimeException(this.status, this.message);
  const DrimeException.unexpected() : this(0, 'Drime sent an unexpected reply.');
  const DrimeException.offline() : this(0, 'Drime could not be reached.');
  const DrimeException.notConnected() : this(401, 'Sign in with Drime again.');

  factory DrimeException.reply(int status, String body) {
    var message = '';
    try {
      final json = jsonDecode(body);
      if (json is Map && json['message'] is String) {
        message = json['message'] as String;
      }
    } on FormatException {
      message = '';
    }
    if (status == 413) {
      return const DrimeException(413, 'File too large for Drime.');
    }
    if ((status == 422 || status == 403) && message.toLowerCase().contains('space')) {
      return const DrimeException(isFull, 'Your Drime storage is full.');
    }
    if (status == 401) {
      return const DrimeException.notConnected();
    }
    if (status == 429) {
      return const DrimeException(429, 'Drime is busy. Please try again shortly.');
    }
    return DrimeException(
      status,
      'Drime $status${message.isEmpty ? '' : ': ${message.substring(0, min(160, message.length))}'}',
    );
  }

  @override
  String toString() => message;
}

typedef DrimeUpload = ({
  File file,
  String name,
  int size,
  String mime,
  int parentId,
  String sha256,
  DateTime lastModified,
});

/// A shared space in Drime, with a trash and folders of its own
typedef DrimeWorkspace = ({int id, String name});

/// Drime Cloud REST API (https://docs.drime.cloud), all of it in one [workspace]. The same calls as the iPhone app
/// (`App/Drime/DrimeAPI.swift`).
class DrimeApi {
  /// Files from 5 MB use multipart uploads, smaller ones a single request.
  static const multipartCutoff = 5 * 1024 * 1024;

  final Uri site;
  final Duration Function(int attempt) _backoff;
  final HttpClient _http;
  late final DrimeTokenKeeper tokens;

  /// Holds the access token of a sign-out until Drime has heard of it
  final DrimeTokenStore? _ending;

  /// The one the library is in; 0: the personal one
  int workspace = 0;

  /// The same account, always in its personal workspace: shared albums and the assistants are there.
  late final DrimeApi personal = DrimeApi._personal(this);

  DrimeApi._personal(DrimeApi api) : site = api.site, _http = api._http, _backoff = api._backoff, _ending = null {
    tokens = api.tokens;
  }

  DrimeApi(
    DrimeTokenStore store, {
    this._ending,
    Uri? site,
    Duration Function(int attempt)? backoff,
    HttpClient? client,
  }) : site = site ?? DrimeOAuth.site,
       _http = client ?? HttpClient(),
       _backoff =
           backoff ?? ((attempt) => Duration(milliseconds: 1000 * pow(2, attempt).toInt() + Random().nextInt(500))) {
    _http
      ..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 8
      ..autoUncompress = true;
    tokens = DrimeTokenKeeper(store, (fields) => form('/oauth/token', fields))
      ..orphaned = (tokens) => unawaited(endAccess(tokens));
  }

  /// Signs this phone out at Drime, and no other: ending the refresh token would sign out every device of the account, so
  /// only the access token goes, which nobody else has. Returns once that can't be forgotten any more; [finishEnding]
  /// tells Drime.
  Future<void> endAccess(DrimeTokens tokens) async {
    if (tokens.refresh.isEmpty) {
      return;
    }
    final access = DrimeTokens(access: tokens.access, refresh: '', expires: tokens.expires, scope: '');
    try {
      await _ending?.write(access);
    } catch (_) {
      // then there is only this one try
    }
    unawaited(_end(access));
  }

  /// What could not be told to Drime before, at each start
  Future<void> finishEnding() async {
    try {
      final access = await _ending?.read();
      if (access != null) {
        await _end(access);
      }
    } catch (_) {
      return;
    }
  }

  Future<void> _end(DrimeTokens access) async {
    try {
      if (access.expires.isAfter(DateTime.now())) {
        final (status, _) = await form('/oauth/revoke', {'token': access.access, 'client_id': DrimeOAuth.clientId});
        if (status >= 500 || status == HttpStatus.tooManyRequests || status == HttpStatus.requestTimeout) {
          return;
        }
      }
      if ((await _ending?.read())?.access == access.access) {
        await _ending?.write(null);
      }
    } catch (_) {
      // without a connection: again at the next start
    }
  }

  void close() => _http.close(force: true);

  Uri _uri(String path, [Map<String, String>? query]) =>
      site.replace(path: '/api/v1/$path', queryParameters: query == null || query.isEmpty ? null : query);

  /// A form to Drime's sign-in endpoints. Never sent twice: Drime takes a repeated refresh for a stolen token.
  static const formLimit = Duration(seconds: 60);

  /// [limit] is for the whole of it, the answer included: everything that needs a token waits for a renewal, so one on a
  /// connection that died in the middle must end.
  Future<(int, String)> form(String path, Map<String, String> fields, {Duration limit = formLimit}) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    Future<(int, String)> send() async {
      final request = await client.postUrl(site.replace(path: path));
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/json')
        ..contentType = ContentType('application', 'x-www-form-urlencoded');
      request.write(Uri(queryParameters: fields).query);
      final response = await request.close();
      return (response.statusCode, await utf8.decodeStream(response));
    }

    try {
      return await send().timeout(limit);
    } finally {
      client.close(force: true);
    }
  }

  /// Sends with retries for 429, 5xx and dropped connections. A sign-in's token is renewed before it runs out, and once
  /// more if Drime no longer takes it. The caller reads or drains the reply; every status below 400 comes back.
  Future<HttpClientResponse> open(
    String method,
    Uri uri, {
    bool authorized = true,
    Map<String, String> headers = const {},
    Future<void> Function(HttpClientRequest request)? body,
    int retries = 4,
    Duration timeout = const Duration(seconds: 60),
    String? token,
  }) async {
    var attempt = 0;
    var renewed = false;
    String? bearer;
    while (true) {
      Duration? wait;
      try {
        if (authorized) {
          bearer = token ?? bearer ?? await _token();
        }
        final request = await _http.openUrl(method, uri);
        request.followRedirects = false;
        if (bearer != null) {
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
        }
        headers.forEach(request.headers.set);
        if (body != null) {
          await body(request);
        }
        final response = await request.close().timeout(timeout);
        final status = response.statusCode;
        if (status < 400) {
          return response;
        }
        final text = await utf8.decodeStream(response).timeout(timeout);
        if (status == 401 && bearer != null && token == null && !renewed) {
          renewed = true;
          final next = await _after(bearer);
          if (next != null) {
            bearer = next;
            continue;
          }
        }
        if ((status != 429 && status != 408 && status < 500) || attempt >= retries) {
          throw DrimeException.reply(status, text);
        }
        final seconds = int.tryParse(response.headers.value(HttpHeaders.retryAfterHeader) ?? '');
        wait = seconds == null ? null : Duration(seconds: min(60, seconds));
      } on IOException {
        if (attempt >= retries) {
          throw const DrimeException.offline();
        }
      } on TimeoutException {
        if (attempt >= retries) {
          throw const DrimeException(504, 'Drime did not answer in time.');
        }
      }
      final backoff = _backoff(attempt);
      await Future.delayed(wait != null && wait > backoff ? wait : backoff);
      attempt++;
    }
  }

  Future<String> _token() async {
    try {
      return await tokens.valid();
    } on DrimeSignInException catch (error) {
      throw _plain(error);
    } on IOException {
      throw const DrimeException.offline();
    } on TimeoutException {
      throw const DrimeException.offline();
    }
  }

  Future<String?> _after(String failed) async {
    try {
      return await tokens.after(failed);
    } on DrimeSignInException catch (error) {
      throw _plain(error);
    } on IOException {
      throw const DrimeException.offline();
    } on TimeoutException {
      throw const DrimeException.offline();
    }
  }

  static DrimeException _plain(DrimeSignInException error) => error.failure == DrimeSignInFailure.temporary
      ? DrimeException(error.status >= 400 ? error.status : 503, 'Drime could not renew the sign-in. Please try again.')
      : const DrimeException.notConnected();

  Future<Map<String, dynamic>> json(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
    int retries = 4,
    Duration timeout = const Duration(seconds: 60),
    String? token,
  }) async =>
      _object(await _answer(method, path, query: query, body: body, retries: retries, timeout: timeout, token: token));

  /// Where Drime answers a list or an object
  Future<Object?> value(String method, String path, {int retries = 4}) async {
    try {
      return jsonDecode(await _answer(method, path, retries: retries));
    } on FormatException {
      throw const DrimeException.unexpected();
    }
  }

  Future<String> _answer(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
    int retries = 4,
    Duration timeout = const Duration(seconds: 60),
    String? token,
  }) async {
    final response = await open(
      method,
      _uri(path, query),
      retries: retries,
      timeout: timeout,
      token: token,
      headers: {
        HttpHeaders.acceptHeader: 'application/json',
        if (body != null) HttpHeaders.contentTypeHeader: 'application/json',
      },
      body: body == null ? null : (request) async => request.add(utf8.encode(jsonEncode(body))),
    );
    return _text(response, timeout);
  }

  static Future<String> _text(HttpClientResponse response, Duration timeout) async {
    try {
      return await utf8.decodeStream(response).timeout(timeout);
    } on IOException {
      throw const DrimeException.offline();
    } on TimeoutException {
      throw const DrimeException(504, 'Drime did not answer in time.');
    }
  }

  static Map<String, dynamic> _object(String text) {
    try {
      final json = jsonDecode(text);
      if (json is Map<String, dynamic>) {
        return json;
      }
    } on FormatException {
      throw const DrimeException.unexpected();
    }
    throw const DrimeException.unexpected();
  }

  static DrimeEntry _entry(Object? json) =>
      json is Map<String, dynamic> ? DrimeEntry.fromJson(json) : throw const DrimeException.unexpected();

  // Account

  Future<DrimeAccount> me({String? token}) async {
    final user = (await json('GET', 'users/me', token: token))['user'];
    final id = user is Map ? int.tryParse('${user['id']}') : null;
    if (user is! Map || id == null) {
      throw const DrimeException.unexpected();
    }
    final email = user['email'] is String ? user['email'] as String : '';
    final name = user['display_name'] is String ? user['display_name'] as String : '';
    return (id: id, email: email, name: name.isEmpty ? email.split('@').first : name);
  }

  /// `available` is the size of the plan, not what is free. null without the permission.
  Future<DrimeUsage?> usage() async {
    final current = await tokens.current();
    if (current == null || !current.mayReadUsage) {
      return null;
    }
    final reply = await json('GET', 'user/space-usage', query: {'workspaceId': '0'}, retries: 1);
    final used = num.tryParse('${reply['used']}');
    final total = num.tryParse('${reply['available']}');
    return used == null || total == null ? null : (used: used.toInt(), total: total.toInt());
  }

  /// The workspaces besides the personal one. None without the permission, which sign-ins of earlier versions lack.
  Future<List<DrimeWorkspace>> workspaces() async {
    final current = await tokens.current();
    if (current == null || !current.mayReadWorkspaces) {
      return const [];
    }
    final found = (await json('GET', 'me/workspaces', retries: 1))['workspaces'];
    if (found is! List) {
      throw const DrimeException.unexpected();
    }
    return [
      for (final space in found)
        if (space case {'id': final Object id, 'name': final String name})
          if (int.tryParse('$id') case final id? when id > 0) (id: id, name: name),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  // Folders and listings

  /// Direct children of a folder (null = the top), all pages.
  Future<List<DrimeEntry>> children(DrimeEntry? folder, {String? type, String? query}) async {
    final found = <int, DrimeEntry>{};
    await _pages({'perPage': '1000', if (folder != null) 'folderId': folder.hash, 'type': ?type, 'query': ?query}, (
      entry,
    ) {
      if (entry.parentId == folder?.id) {
        found[entry.id] = entry;
      }
    });
    return found.values.toList()..sort((a, b) => a.id.compareTo(b.id));
  }

  /// Everything in the trash of the workspace, also what never was in "Camera uploads"
  Future<Map<int, DrimeEntry>> trashed() async {
    final found = <int, DrimeEntry>{};
    await _pages({'perPage': '250', 'deletedOnly': 'true'}, (entry) => found[entry.id] = entry);
    return found;
  }

  /// To Drime's trash, from where they can be restored
  Future<void> trash(Iterable<int> ids) => _change('file-entries/delete', ids, const {'deleteForever': false});

  Future<void> restore(Iterable<int> ids) => _change('file-entries/restore', ids, const {});

  /// For good. Only exactly these [files], and only while they lie in the trash. Never sent twice: after an unclear answer
  /// the person decides again.
  Future<void> erase(List<DrimeEntry> files) async {
    final trash = await trashed();
    if (files.any((file) => file.isFolder || file.hash.isEmpty || trash[file.id]?.hash != file.hash)) {
      throw const DrimeException(409, 'Drime’s trash has changed. Please look again.');
    }
    await _change('file-entries/delete', files.map((file) => file.id), const {'deleteForever': true}, retries: 0);
  }

  Future<void> _change(String path, Iterable<int> ids, Map<String, Object?> how, {int retries = 4}) async {
    if (ids.isEmpty) {
      return;
    }
    final reply = await json('POST', path, body: {'entryIds': ids.toList(), ...how}, retries: retries);
    if (reply['status'] != 'success') {
      throw const DrimeException.unexpected();
    }
  }

  Future<void> _pages(Map<String, String> query, void Function(DrimeEntry entry) each) async {
    for (var page = 1; ; page++) {
      final reply = await json(
        'GET',
        'drive/file-entries',
        query: {'workspaceId': '$workspace', ...query, 'page': '$page'},
      );
      final data = reply['data'];
      if (data is! List) {
        throw const DrimeException.unexpected();
      }
      data.map(_entry).forEach(each);
      if (data.isEmpty || page >= (int.tryParse('${reply['last_page']}') ?? 1)) {
        return;
      }
    }
  }

  /// Existing folder with this name, else null.
  Future<DrimeEntry?> findFolder(String name, DrimeEntry? parent) async {
    final found = await children(parent, type: 'folder', query: parent == null ? name : null);
    return found.where((entry) => entry.isFolder && entry.name == name).firstOrNull;
  }

  Future<DrimeEntry> folder(String name, DrimeEntry? parent) async =>
      await findFolder(name, parent) ?? await createFolder(name, parent);

  Future<DrimeEntry> createFolder(String name, DrimeEntry? parent) async => _entry(
    (await json(
      'POST',
      'folders',
      query: _inWorkspace,
      body: {'name': name, 'workspaceId': workspace, 'parentId': parent?.id},
    ))['folder'],
  );

  /// Drime looks for a file or folder in the personal workspace, unless it is told another one.
  Map<String, String>? get _inWorkspace => workspace == 0 ? null : {'workspaceId': '$workspace'};

  Future<DrimeEntry> entry(int id) async =>
      _entry((await json('GET', 'file-entries/$id/model', query: _inWorkspace))['fileEntry']);

  // Content

  /// File with this SHA-256 anywhere in the workspace. May name one that lies in the trash.
  Future<DrimeEntry?> existing(String sha256) async {
    final reply = await json('POST', 'file-entries/hash/check', body: {'fileHash': sha256, 'workspaceId': workspace});
    return reply['exists'] == true && reply['entry'] != null ? _entry(reply['entry']) : null;
  }

  /// Drime reads the stored file itself and compares.
  Future<bool> verify(int id, String sha256) async {
    final reply = await json(
      'POST',
      'file-entries/$id/verify-integrity',
      body: {'sha256': sha256},
      retries: 1,
      timeout: const Duration(minutes: 4),
    );
    return reply['verified'] == true && '${reply['serverHash']}'.toLowerCase() == sha256.toLowerCase();
  }

  Future<void> setMetadata(int id, {DateTime? lastModified, Map<String, Object?> exif = const {}}) => json(
    'POST',
    'file-entries/$id/metadata',
    body: {
      if (lastModified != null) 'lastModified': lastModified.millisecondsSinceEpoch,
      if (exif.isNotEmpty) 'exifData': exif,
    },
  );

  bool _isStorage(Uri uri) => uri.scheme == 'https' && uri.host.endsWith('.r2.cloudflarestorage.com');

  /// Opens a file or one [range] of it. Drime sends the reader on to its storage, which must not get the token.
  Future<HttpClientResponse> download(String hash, {String? range}) {
    if (hash.isEmpty || hash.contains('/')) {
      throw const DrimeException.unexpected();
    }
    return _follow(_uri('file-entries/download/$hash'), range);
  }

  /// What Drime's storage itself says about the content of a file (its ETag), and how many bytes it holds. null:
  /// nothing. Asks for two bytes only.
  Future<({String tag, int size})?> storedTag(String hash) async {
    final response = await download(hash, range: 'bytes=0-1');
    if (response.statusCode != HttpStatus.partialContent) {
      // should the storage send the whole file, it is not loaded
      await response.listen(null).cancel();
      return null;
    }
    await response.drain<void>();
    final tag = response.headers.value(HttpHeaders.etagHeader);
    final size = int.tryParse(response.headers.value(HttpHeaders.contentRangeHeader)?.split('/').last ?? '');
    return tag == null || size == null ? null : (tag: tag.replaceAll('"', '').toLowerCase(), size: size);
  }

  /// Drime's own small picture of a photo or video.
  Future<HttpClientResponse> thumbnail(String path) {
    final uri = site.resolve(path);
    if (uri.origin != site.origin && !_isStorage(uri)) {
      throw const DrimeException.unexpected();
    }
    return _follow(uri, null);
  }

  Future<HttpClientResponse> _follow(Uri start, String? range) async {
    var uri = start;
    for (var hop = 0; hop < 5; hop++) {
      final own = uri.origin == site.origin;
      final response = await open(
        'GET',
        uri,
        authorized: own,
        retries: 2,
        headers: {HttpHeaders.rangeHeader: ?range, HttpHeaders.acceptEncodingHeader: 'identity'},
      );
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (!response.isRedirect || location == null) {
        return response;
      }
      await response.drain<void>();
      uri = uri.resolve(location);
      // Only the pretend Drime of the tests is without https
      if (uri.scheme != 'https' && site.scheme == 'https') {
        throw const DrimeException.unexpected();
      }
    }
    throw const DrimeException.unexpected();
  }

  // Uploads

  static String extension(String name) {
    final dot = name.lastIndexOf('.');
    return dot <= 0 || dot == name.length - 1 ? 'bin' : name.substring(dot + 1).toLowerCase();
  }

  Future<DrimeEntry> upload(DrimeUpload upload, {void Function(int sent)? progress}) =>
      upload.size >= multipartCutoff ? _multipart(upload, progress) : _single(upload, progress);

  /// Straight to Drime's storage, then made an entry in its folder.
  Future<DrimeEntry> _single(DrimeUpload upload, void Function(int sent)? progress) async {
    final signed = await json(
      'POST',
      's3/simple/presign',
      body: {
        'filename': upload.name,
        'mime': upload.mime,
        'size': upload.size,
        'extension': extension(upload.name),
        'parentId': upload.parentId,
        'workspaceId': workspace,
      },
    );
    final key = signed['key'];
    if (key is! String || key.isEmpty) {
      throw const DrimeException.unexpected();
    }
    final bytes = await upload.file.readAsBytes();
    if (bytes.length != upload.size) {
      throw const DrimeException(0, 'The file changed while it was being backed up.');
    }
    await _put(_storageUri(signed['url']), bytes, upload.mime, progress);
    return _register(upload, key);
  }

  /// create → sign → PUT parts → complete → register, 8 MiB parts, three at a time.
  Future<DrimeEntry> _multipart(DrimeUpload upload, void Function(int sent)? progress) async {
    final created = await json(
      'POST',
      's3/multipart/create',
      body: {
        'filename': upload.name,
        'mime': upload.mime,
        'size': upload.size,
        'extension': extension(upload.name),
        'parentId': upload.parentId,
        'relativePath': upload.name,
        'workspaceId': workspace,
      },
    );
    final key = created['key'];
    final uploadId = created['uploadId'];
    if (key is! String || uploadId is! String) {
      throw const DrimeException.unexpected();
    }
    try {
      final partSize = StoredSum.ownPart(upload.size);
      final count = (upload.size + partSize - 1) ~/ partSize;
      final urls = <int, Uri>{};
      for (var first = 1; first <= count; first += 100) {
        final signed = await json(
          'POST',
          's3/multipart/batch-sign-part-urls',
          body: {
            'key': key,
            'uploadId': uploadId,
            'partNumbers': [for (var n = first; n <= min(count, first + 99); n++) n],
          },
        );
        for (final part in signed['urls'] as List? ?? const []) {
          urls[(part['partNumber'] as num).toInt()] = _storageUri(part['url']);
        }
      }
      final tags = List.filled(count, '');
      final sent = List.filled(count, 0);
      var next = 1;
      Future<void> worker() async {
        while (next <= count) {
          final number = next++;
          final offset = (number - 1) * partSize;
          final length = min(partSize, upload.size - offset);
          final bytes = await _read(upload.file, offset, length);
          final response = await _put(urls[number], bytes, upload.mime, (done) {
            sent[number - 1] = done;
            progress?.call(sent.fold(0, (a, b) => a + b));
          });
          final tag = response.headers.value(HttpHeaders.etagHeader);
          if (tag == null) {
            throw const DrimeException.unexpected();
          }
          tags[number - 1] = tag;
        }
      }

      await Future.wait([for (var i = 0; i < min(3, count); i++) worker()], eagerError: true);
      await json(
        'POST',
        's3/multipart/complete',
        body: {
          'key': key,
          'uploadId': uploadId,
          'parts': [
            for (var i = 0; i < count; i++) {'PartNumber': i + 1, 'ETag': tags[i]},
          ],
        },
      );
      return await _register(upload, key);
    } catch (_) {
      unawaited(
        json(
          'POST',
          's3/multipart/abort',
          body: {'key': key, 'uploadId': uploadId},
          retries: 0,
        ).then((_) {}, onError: (_) {}),
      );
      rethrow;
    }
  }

  static Future<Uint8List> _read(File file, int offset, int length) async {
    final handle = await file.open();
    try {
      await handle.setPosition(offset);
      final bytes = await handle.read(length);
      if (bytes.length != length) {
        throw const DrimeException(0, 'The file changed while it was being backed up.');
      }
      return bytes;
    } finally {
      await handle.close();
    }
  }

  Uri _storageUri(Object? url) {
    final uri = url is String ? Uri.tryParse(url) : null;
    if (uri == null || (uri.scheme != 'https' && site.scheme == 'https')) {
      throw const DrimeException.unexpected();
    }
    return uri;
  }

  Future<HttpClientResponse> _put(Uri? uri, Uint8List bytes, String mime, void Function(int sent)? progress) async {
    if (uri == null) {
      throw const DrimeException.unexpected();
    }
    const chunk = 256 << 10;
    final response = await open(
      'PUT',
      uri,
      authorized: false,
      timeout: const Duration(minutes: 5),
      headers: {HttpHeaders.contentTypeHeader: mime},
      body: (request) async {
        request.contentLength = bytes.length;
        for (var at = 0; at < bytes.length; at += chunk) {
          request.add(Uint8List.sublistView(bytes, at, min(bytes.length, at + chunk)));
          await request.flush().timeout(const Duration(minutes: 5));
          progress?.call(min(bytes.length, at + chunk));
        }
      },
    );
    await response.drain<void>();
    return response;
  }

  Future<DrimeEntry> _register(DrimeUpload upload, String key) async => _entry(
    (await json(
      'POST',
      's3/entries',
      body: {
        'filename': key.split('/').last,
        'size': upload.size,
        'clientName': upload.name,
        'clientMime': upload.mime,
        'clientExtension': extension(upload.name),
        'workspaceId': workspace,
        'parentId': upload.parentId,
        'lastModified': upload.lastModified.millisecondsSinceEpoch,
        'fileHash': upload.sha256,
      },
    ))['fileEntry'],
  );
}
