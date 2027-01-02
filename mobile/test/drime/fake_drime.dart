import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

class FakeFile {
  final int id;
  String name;
  int? parent;
  final bool folder;
  Uint8List data;

  /// What the storage says about the content, when it came in parts
  String? storedAs;

  /// The storage sends the whole file without saying what it holds, as one that keeps no checksum
  bool summed = true;
  final String mime;
  final int modified;
  final String? captured;
  bool hashed;
  bool trashed = false;

  /// When it came to Drime
  DateTime created = DateTime.utc(2026, 12, 30, 12);
  bool pictured;
  int pictureVersion = 1;

  /// The small picture, if a real one is needed
  Uint8List? picture;
  Map<String, dynamic>? metadata;

  /// The workspace it lies in
  int space = 0;

  FakeFile(
    this.id,
    this.name,
    this.parent, {
    this.folder = false,
    Uint8List? data,
    this.mime = '',
    this.modified = 0,
    this.captured,
    this.hashed = true,
    this.pictured = false,
  }) : data = data ?? Uint8List(0);

  String get key => 'f$id';
  String get sha => sha256.convert(data).toString();
  String get type => folder
      ? 'folder'
      : mime.startsWith('image/')
      ? 'image'
      : mime.startsWith('video/')
      ? 'video'
      : 'text';

  Map<String, Object?> get json => {
    'id': id,
    'name': name,
    'type': type,
    'hash': key,
    'file_size': '${data.length}',
    if (parent != null) 'parent_id': parent,
    if (!folder) ...{
      'file_hash': hashed ? sha : null,
      'mime': mime,
      'client_last_modified': modified,
      'captured_at': captured,
      'created_at': created.toIso8601String(),
      if (pictured) 'thumbnail_url': '/thumbs/$id/$pictureVersion',
    },
  };
}

/// A small Drime on this machine, after `FakeDrime.swift` of the iPhone app, with its storage and its sign-in.
class FakeDrime {
  late final HttpServer _server;
  late final HttpServer _storageServer;
  final files = <int, FakeFile>{};
  final calls = <String>[];
  final refused = <String>[];

  /// Tokens that were ended
  final givenBack = <String>[];
  int account = 7;

  /// Besides the personal one: ID → name
  final workspaces = <int, String>{};
  var scope = 'files.write folders.write analytics.read';

  /// Deleted for good
  final erased = <int>[];

  /// path → statuses to answer before the real answer
  final failures = <String, List<int>>{};

  /// path → how often the connection is cut instead of an answer
  final drops = <String, int>{};

  /// path → how long to wait before answering
  final delays = <String, Duration>{};
  int _next = 100;
  final _parts = <String, Map<int, Uint8List>>{};

  /// Sharing: folder → who has access besides the owner
  final people = <int, List<Map<String, Object?>>>{};
  final links = <int, Map<String, Object?>>{};

  /// Folders of somebody else that this account may see
  final sharedWithMe = <int>{};
  final readOnly = <int>{};
  bool mayDuplicate = true;

  /// Copies land next to the original
  bool strayCopies = false;

  List<Map<String, Object?>> _users(int folder) => [
    sharedWithMe.contains(folder)
        ? {'id': 9, 'email': 'other@example.invalid', 'display_name': 'Other', 'owns_entry': true}
        : {'id': 7, 'email': 'test@example.invalid', 'display_name': 'Test', 'owns_entry': true},
    ...?people[folder],
  ];

  Map<String, Object?> _json(FakeFile file) => {
    ...file.json,
    if (file.folder && (people.containsKey(file.id) || sharedWithMe.contains(file.id))) 'users': _users(file.id),
    if (sharedWithMe.contains(file.id))
      'permissions': {'files.create': !readOnly.contains(file.id), 'files.download': true},
  };
  final _objects = <String, Uint8List>{};
  final _tags = <String, String>{};

  /// Access of a server for assistants, which has a sign-in of its own
  static const serverAccess = 'server-access';
  static const _serverClient = 'foto_86a06ef1c60a99d5';
  String? serverChallenge;

  String access = 'access-1';
  String refresh = 'refresh-1';
  int expiresIn = 3600;
  int _generation = 1;
  bool authorizationEnded = false;
  String? challenge;
  Duration partDelay = Duration.zero;

  Uri get site => Uri.parse('http://127.0.0.1:${_server.port}');

  /// Another origin, as in reality: the token must not follow there
  Uri get storage => Uri.parse('http://127.0.0.1:${_storageServer.port}');

  /// Answers what is asked under `/test/`, for a test in another process
  Object Function(String path, Map<String, String> query)? control;

  Future<void> start({int port = 0, int storagePort = 0}) async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server.listen(_serve);
    _storageServer = await HttpServer.bind(InternetAddress.loopbackIPv4, storagePort);
    _storageServer.listen(_serve);
  }

  Future<void> stop() async {
    await _server.close(force: true);
    await _storageServer.close(force: true);
  }

  int asked(String call) => calls.where((c) => c.contains(call)).length;

  FakeFile folder(String name, [FakeFile? parent, int space = 0]) =>
      _put(FakeFile(_next++, name, parent?.id, folder: true)..space = parent?.space ?? space);

  FakeFile file(
    String name,
    FakeFile? parent,
    List<int> data, {
    String mime = 'image/jpeg',
    DateTime? taken,
    bool hashed = true,
    bool pictured = false,
  }) => _put(
    FakeFile(
      _next++,
      name,
      parent?.id,
      data: Uint8List.fromList(data),
      mime: mime,
      modified: (taken ?? DateTime.utc(2026, 6, 1)).millisecondsSinceEpoch,
      captured: taken?.toUtc().toIso8601String(),
      hashed: hashed,
      pictured: pictured,
    ),
  );

  FakeFile _put(FakeFile file) {
    file.space = files[file.parent]?.space ?? file.space;
    return files[file.id] = file;
  }

  /// As the real one (live check of the iPhone app, 2 January 2027): a file that arrives under a name that is taken puts an
  /// end to the one before. It is not in the trash either.
  FakeFile _arrive(FakeFile file) {
    bool isReplaced(FakeFile other) =>
        !other.folder && !other.trashed && other.parent == file.parent && other.name == file.name;
    replaced.addAll([
      for (final other in files.values)
        if (isReplaced(other) && const {'image', 'video'}.contains(other.type)) other.name,
    ]);
    files.removeWhere((_, other) => isReplaced(other));
    return _put(file);
  }

  /// Names of photos and videos that another file took the place of: lost for good
  final replaced = <String>[];

  Iterable<FakeFile> named(String name) => files.values.where((file) => file.name == name);

  String path(FakeFile file) => [if (file.parent != null) path(files[file.parent]!), file.name].join('/');

  Future<void> _serve(HttpRequest request) async {
    final body = BytesBuilder(copy: false);
    try {
      await request.forEach(body.add);
    } on HttpException {
      return;
    }
    final bytes = body.takeBytes();
    final path = request.uri.path.replaceFirst('/api/v1/', '');
    calls.add('${request.method} $path');
    if ((drops[path] ?? 0) > 0) {
      drops[path] = drops[path]! - 1;
      (await request.response.detachSocket(writeHeaders: false)).destroy();
      return;
    }
    if (delays[path] case final wait?) {
      await Future.delayed(wait);
    }
    final (status, answer, headers) = _status(path) ?? _answer(request, path, bytes);
    if (path.startsWith('storage/part')) {
      await Future.delayed(partDelay);
    }
    final response = request.response..statusCode = status;
    headers.forEach(response.headers.set);
    final data = answer is Uint8List ? answer : utf8.encode(jsonEncode(answer));
    response.contentLength = data.length;
    response.add(data);
    try {
      await response.close();
    } on HttpException {
      return;
    }
  }

  /// What people wrote on files; the activities stay when a comment is deleted, as in Drime
  final comments = <int, List<Map<String, Object?>>>{};
  final _commented = <({int id, int entry})>[];

  Map<String, Object?> say(FakeFile file, String text, {required int user, String name = 'Anna'}) {
    final id = _next++;
    final comment = {
      'id': id,
      'file_id': '${file.id}',
      'user_id': user,
      'content': text,
      'first_name': name,
      'created_at': '2026-12-31T00:10:00.000000Z',
      'archived': 0,
      'replies': const <Object>[],
    };
    (comments[file.id] ??= []).add(comment);
    _commented.insert(0, (id: id, entry: file.id));
    return comment;
  }

  (int, Object, Map<String, String>)? _status(String path) {
    final failing = failures[path];
    return failing == null || failing.isEmpty ? null : (failing.removeAt(0), {'message': 'test'}, const {});
  }

  static (int, Object, Map<String, String>) _ok(Object json) => (200, json, const {'content-type': 'application/json'});
  static const (int, Object, Map<String, String>) _missing = (404, {'message': 'not found'}, {});

  (int, Object, Map<String, String>) _answer(HttpRequest request, String path, Uint8List bytes) {
    final query = request.uri.queryParameters;
    final bearer = request.headers.value('authorization');

    if (request.method == 'GET' && path.startsWith('comments/getAll/')) {
      return _ok(comments[int.parse(path.split('/').last)] ?? const <Object>[]);
    }
    if (request.method == 'GET' && path.startsWith('file-activities/')) {
      final folder = int.parse(path.split('/').last);
      return _ok({
        'activities': [
          for (final act in _commented)
            if (files[act.entry]?.parent == folder) {'id': act.id, 'entry_id': act.entry, 'type': 'commented'},
        ],
      });
    }
    if (control case final answer? when path.startsWith('/test/')) {
      return _ok(answer(path.substring(6), query));
    }
    if (path.startsWith('storage/')) {
      if (bearer != null) {
        refused.add('token sent to the storage');
        return (400, {'message': 'token'}, const {});
      }
      return _storage(request, path, bytes);
    }
    if (path.startsWith('/oauth/revoke')) {
      final token = Uri.splitQueryString(utf8.decode(bytes))['token'];
      givenBack.add(token!);
      if (token == refresh) {
        authorizationEnded = true;
        access = 'none';
      }
      return _ok(const <String, Object?>{});
    }
    if (path.startsWith('/oauth/token')) {
      return _token(Uri.splitQueryString(utf8.decode(bytes)));
    }
    if (bearer != 'Bearer $access' && bearer != 'Bearer $serverAccess') {
      return (401, {'message': 'Unauthenticated.'}, const {});
    }
    if (path.startsWith('/thumbs/')) {
      final parts = path.split('/');
      final file = files[int.parse(parts[2])]!;
      return '${file.pictureVersion}' == parts[3]
          ? (
              200,
              file.picture ?? Uint8List.fromList(utf8.encode('small ${file.name}')),
              const {'content-type': 'image/webp'},
            )
          : _missing;
    }
    final json = bytes.isEmpty ? const <String, dynamic>{} : jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    switch ('${request.method} $path') {
      case 'GET users/me':
        return _ok({
          'user': {'id': account, 'email': 'test@example.invalid', 'display_name': 'Test'},
        });
      case 'GET user/space-usage':
        return _ok({'used': 1024, 'available': 1 << 40});
      case 'GET me/workspaces':
        return _ok({
          'workspaces': [
            for (final MapEntry(key: id, value: name) in workspaces.entries) {'id': id, 'name': name},
          ],
        });
      case 'GET drive/file-entries':
        final all = files.values.where((file) {
          if ('${file.space}' != query['workspaceId']) {
            return false;
          }
          if (query['deletedOnly'] == 'true') {
            return file.trashed;
          }
          if (query['sharedOnly'] == 'true') {
            return sharedWithMe.contains(file.id);
          }
          final parent = query['folderId'];
          return !file.trashed &&
              !sharedWithMe.contains(file.id) &&
              (parent == null || 'f${file.parent}' == parent) &&
              (query['type'] != 'folder' || file.folder) &&
              file.name.contains(query['query'] ?? '');
        }).toList();
        final size = min(int.parse(query['perPage']!), pageSize);
        final page = int.parse(query['page']!);
        return _ok({
          'data': all.skip((page - 1) * size).take(size).map(_json).toList(),
          'last_page': max(1, (all.length / size).ceil()),
        });
      case 'POST file-entries/delete':
        for (final id in (json['entryIds'] as List).cast<int>()) {
          if (json['deleteForever'] == true) {
            if (!files[id]!.trashed) {
              refused.add('deleted for good what was not in the trash');
            }
            files.remove(id);
            erased.add(id);
          } else {
            // (one that another file took the place of is not there any more)
            files[id]?.trashed = true;
          }
        }
        return _ok({'status': 'success'});
      case 'POST file-entries/restore':
        for (final id in (json['entryIds'] as List).cast<int>()) {
          files[id]!.trashed = false;
        }
        return _ok({'status': 'success'});
      case 'POST comments/add':
        final file = files[json['id']];
        if (file == null) {
          return _missing;
        }
        final comment = say(file, json['text'] as String, user: 7);
        return _ok({'status': 'success', 'comment': comment});
      case 'POST comments/delete':
        for (final list in comments.values) {
          list.removeWhere((comment) => comment['id'] == json['id']);
        }
        return _ok({'status': 'success'});
      case 'POST file-entries/duplicate':
        final target = files[json['destinationId']]!;
        if (!mayDuplicate) {
          return (403, {'message': 'not yours'}, const {});
        }
        return _ok({
          'status': 'success',
          'entries': [
            for (final id in (json['entryIds'] as List).cast<int>())
              if (files[id]! case final file)
                // (nobody knows what it does with a copy whose name is taken: here the worst)
                _arrive(
                  FakeFile(
                    _next++,
                    strayCopies ? 'copy of ${file.name}' : file.name,
                    strayCopies ? file.parent : target.id,
                    data: file.data,
                    mime: file.mime,
                    hashed: file.hashed,
                    pictured: file.pictured,
                  ),
                ).json,
          ],
        });
      case 'POST folders':
        final parent = json['parentId'];
        return _ok({
          'folder': folder(
            json['name'] as String,
            parent == null ? null : files[parent],
            json['workspaceId'] as int,
          ).json,
        });
      case 'POST uploads':
        // as the server for assistants sends it, taken out of its form by test/drime/agent_worker.mjs
        final stored = _arrive(
          FakeFile(
            _next++,
            json['name'] as String,
            json['parentId'] as int,
            data: base64Decode(json['data'] as String),
          ),
        );
        return _ok({'status': 'success', 'fileEntry': stored.json});
      case 'POST file-entries/hash/check':
        final file = files.values
            .where((f) => !f.folder && f.hashed && f.space == json['workspaceId'] && f.sha == json['fileHash'])
            .firstOrNull;
        return _ok({'exists': file != null, 'entry': file?.json});
      case 'POST s3/simple/presign':
        final key = 'uploads/${_next++}/${json['filename']}';
        return _ok({'url': '$storage/api/v1/storage/object?key=${Uri.encodeQueryComponent(key)}', 'key': key});
      case 'POST s3/multipart/create':
        final key = 'uploads/${_next++}/${json['filename']}';
        _parts[key] = {};
        return _ok({'key': key, 'uploadId': 'u1'});
      case 'POST s3/multipart/batch-sign-part-urls':
        return _ok({
          'urls': [
            for (final n in json['partNumbers'] as List)
              {
                'partNumber': n,
                'url': '$storage/api/v1/storage/part?n=$n&key=${Uri.encodeQueryComponent(json['key'] as String)}',
              },
          ],
        });
      case 'POST s3/multipart/complete':
        final parts = _parts.remove(json['key'])!;
        final whole = BytesBuilder();
        final sums = BytesBuilder();
        var count = 0;
        for (final part in json['parts'] as List) {
          final data = parts[part['PartNumber']]!;
          if (part['ETag'] != '"${md5.convert(data)}"') {
            return (400, {'message': 'wrong tag'}, const {});
          }
          whole.add(data);
          sums.add(md5.convert(data).bytes);
          count++;
        }
        _objects[json['key'] as String] = whole.takeBytes();
        _tags[json['key'] as String] = '${md5.convert(sums.takeBytes())}-$count';
        return _ok({'location': 'x'});
      case 'POST s3/multipart/abort':
        _parts.remove(json['key']);
        return _ok({'status': 'success'});
      case 'POST s3/entries':
        final key = _objects.keys.firstWhere((key) => key.endsWith('/${json['filename']}'));
        final data = _objects.remove(key)!;
        final stored = _arrive(
          FakeFile(
            _next++,
            json['clientName'] as String,
            json['parentId'] as int,
            data: data,
            mime: json['clientMime'] as String,
            modified: json['lastModified'] as int,
          )..storedAs = _tags.remove(key),
        );
        if (stored.sha != json['fileHash'] || data.length != json['size']) {
          return (422, {'message': 'does not match'}, const {});
        }
        return _ok({'fileEntry': stored.json});
    }
    final parts = path.split('/');
    if (parts.length == 3 && parts[0] == 'file-entries') {
      if (parts[1] == 'download') {
        final file = files.values.where((file) => file.key == parts[2]).firstOrNull;
        return file == null ? _missing : (302, '', {'location': '$storage/api/v1/storage/file?id=${file.id}'});
      }
      final file = files[int.parse(parts[1])];
      if (file == null) {
        return _missing;
      }
      switch ('${request.method} ${parts[2]}') {
        case 'POST share':
          for (final email in (json['emails'] as List).cast<String>()) {
            (people[file.id] ??= []).add({
              'id': 20 + (people[file.id]?.length ?? 0),
              'email': email,
              'display_name': email.split('@').first,
              'entry_permissions': {'edit': (json['permissions'] as List).contains('edit')},
            });
          }
          return _ok({'status': 'success', 'users': _users(file.id)});
        case 'PUT change-permissions':
          people[file.id]!.firstWhere((user) => user['id'] == json['userId'])['entry_permissions'] = {
            'edit': (json['permissions'] as List).contains('edit'),
          };
          return _ok({'status': 'success', 'users': _users(file.id)});
        case 'POST unshare':
          if (json['userId'] == 'me') {
            sharedWithMe.remove(file.id);
          } else {
            people[file.id]!.removeWhere((user) => user['id'] == json['userId']);
          }
          return _ok({'status': 'success', 'users': _users(file.id)});
        case 'GET shareable-link':
          return _ok({'link': links[file.id]});
        case 'POST shareable-link':
          links[file.id] = {
            'hash': 'link${file.id}',
            'allow_download': json['allow_download'],
            'expires_at': json['expires_at'],
          };
          return _ok({'link': links[file.id]});
        case 'PUT shareable-link':
          links[file.id]!.addAll({'allow_download': json['allowDownload'], 'expires_at': json['expiresAt']});
          return _ok({'link': links[file.id]});
        case 'DELETE shareable-link':
          links.remove(file.id);
          return _ok({'status': 'success'});
      }
      switch (parts[2]) {
        case 'model' when '${file.space}' != (query['workspaceId'] ?? '0'):
          return _missing;
        case 'model':
          return _ok({'fileEntry': _json(file)});
        case 'metadata':
          file.metadata = json;
          return _ok({'status': 'success'});
        case 'verify-integrity':
          final verified = file.sha == json['sha256'] && !broken.contains(file.id) && !brokenNames.contains(file.name);
          return _ok({'verified': verified, 'serverHash': file.sha});
      }
    }
    if (parts.length == 2 && request.method == 'PUT' && files[int.tryParse(parts[1])] != null) {
      final file = files[int.parse(parts[1])]!;
      file.name = json['name'] as String;
      return _ok({'status': 'success', 'fileEntry': file.json});
    }
    refused.add('${request.method} $path');
    return _missing;
  }

  int pageSize = 1000;

  /// How often a whole file was loaded
  int downloads = 0;

  /// Files that are no longer what their hash says
  final broken = <int>{};
  final brokenNames = <String>{};

  (int, Object, Map<String, String>) _storage(HttpRequest request, String path, Uint8List bytes) {
    final query = request.uri.queryParameters;
    switch (path) {
      case 'storage/object':
        _objects[query['key']!] = bytes;
        return (200, '', {'etag': '"${md5.convert(bytes)}"'});
      case 'storage/part':
        _parts[query['key']]?[int.parse(query['n']!)] = bytes;
        return (200, '', {'etag': '"${md5.convert(bytes)}"'});
      default:
        final file = files[int.parse(query['id']!)]!;
        final range = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(request.headers.value('range') ?? '');
        if (range == null) {
          downloads++;
          return (200, file.data, const {'accept-ranges': 'bytes', 'content-type': 'application/octet-stream'});
        }
        final from = int.parse(range[1]!);
        final to = range[2]!.isEmpty ? file.data.length - 1 : min(int.parse(range[2]!), file.data.length - 1);
        return (
          206,
          Uint8List.sublistView(file.data, from, to + 1),
          {
            'accept-ranges': 'bytes',
            'content-range': 'bytes $from-$to/${file.data.length}',
            if (file.summed) 'etag': '"${file.storedAs ?? md5.convert(file.data)}"',
          },
        );
    }
  }

  /// As Drime: a renewal ends both old tokens at once, and a refresh token that comes twice ends everything.
  (int, Object, Map<String, String>) _token(Map<String, String> form) {
    if (form['client_id'] == _serverClient) {
      final proof = base64Url
          .encode(sha256.convert(utf8.encode(form['code_verifier'] ?? '')).bytes)
          .replaceAll('=', '');
      return form['code'] == 'for-server' && proof == serverChallenge
          ? _ok({
              'access_token': serverAccess,
              'refresh_token': 'server-refresh',
              'token_type': 'Bearer',
              'expires_in': 3600,
              'scope': 'files.write',
            })
          : (400, {'error': 'invalid_grant'}, const {});
    }
    if (form['grant_type'] == 'authorization_code') {
      final proof = base64Url.encode(sha256.convert(utf8.encode(form['code_verifier']!)).bytes).replaceAll('=', '');
      if (form['code'] != 'good' || proof != challenge) {
        return (400, {'error': 'invalid_grant'}, const {});
      }
    } else if (authorizationEnded || form['refresh_token'] != refresh) {
      authorizationEnded = true;
      access = 'none';
      return (400, {'error': 'invalid_grant'}, const {});
    }
    _generation++;
    access = 'access-$_generation';
    refresh = 'refresh-$_generation';
    return _ok({'access_token': access, 'refresh_token': refresh, 'expires_in': expiresIn, 'scope': scope});
  }
}
