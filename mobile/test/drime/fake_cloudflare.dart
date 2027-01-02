import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/drime/agents/cloudflare.dart';

class FakeScript {
  final List<String> tags;
  String? migration;
  String code;
  Map<String, String> bindings;
  bool isOpen = false;

  FakeScript({this.tags = const [], this.migration, this.code = '', this.bindings = const {}});
}

/// Cloudflare as far as the app uses it: signing in, Workers, and what answers at their addresses. That is a small server
/// that only knows its keys, or the real one in workerd (agent_worker.mjs).
class FakeCloudflare {
  static const pasted = 'pasted-token-0123456789';
  static const account = 'a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1';

  /// The keys of the small server, shaped like the real ones
  static String accessKey(int number) => 'hrk_key-${number}_0123456789abcdef';
  static const manageKey = 'hrm_manage-1_0123456789abcdef';

  final accounts = {account: 'Somebody'};
  final scripts = <String, FakeScript>{};
  String? subdomain;
  String? challenge;
  int _granted = 0;
  final access = <String>{pasted};
  final revoked = <String>[];
  final calls = <String>[];

  /// How often a new address is not known yet
  int unknown = 2;

  // the small server
  String? key;
  String? manage;
  Object? credential;
  int? folder;
  int linksEnded = 0;

  Process? _process;
  int? _port;

  /// Where the packages of the iPhone app's `worker` folder are installed; null: only the small server
  static String? get packages => switch (Platform.environment['FOTOS_WORKER']) {
    final String path when Directory('$path/node_modules/miniflare').existsSync() => path,
    _ => null,
  };

  bool get isReal => _port != null;

  Future<void> useReal(Uri drime, Uri storage) async {
    final process = _process = await Process.start('node', [
      'test/drime/agent_worker.mjs',
      packages!,
      drime.toString(),
      storage.toString(),
    ]);
    process.stderr.transform(utf8.decoder).listen(stderr.write);
    final lines = process.stdout.transform(utf8.decoder).transform(const LineSplitter()).asBroadcastStream();
    _port = int.parse(await lines.first);
  }

  Future<void> stop() async => _process?.kill();

  static (int, List<int>) _json(int status, Object? json) => (status, utf8.encode(jsonEncode(json)));
  static (int, List<int>) _ok(Object? result) => _json(200, {'success': true, 'errors': <Object>[], 'result': result});
  static (int, List<int>) _no(int status, int code, String message) => _json(status, {
    'success': false,
    'errors': [
      {'code': code, 'message': message},
    ],
  });

  Future<(int, List<int>)> send(String method, Uri uri, Map<String, String> headers, List<int>? body) async {
    calls.add('$method ${uri.host}${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}');
    if (uri.scheme != 'https') {
      throw StateError('not encrypted');
    }
    if (uri.host == 'dash.cloudflare.com') {
      return _sign(uri.path, Uri.splitQueryString(utf8.decode(body!)));
    }
    if (uri.host == 'api.cloudflare.com') {
      return _api(method, uri, headers, body);
    }
    final script = scripts[uri.host.split('.').first];
    if (uri.host.split('.')[1] != subdomain || script == null || !script.isOpen || unknown-- > 0) {
      return (404, utf8.encode('There is nothing here yet'));
    }
    unknown = 0;
    return isReal ? _pass(method, uri, headers, body) : _serve('$method ${uri.path}', script, headers, body);
  }

  (int, List<int>) _sign(String path, Map<String, String> form) {
    if (path == '/oauth2/revoke') {
      access.remove(form['token']);
      revoked.add(form['token']!);
      return (200, const []);
    }
    final proof = base64Url.encode(sha256.convert(utf8.encode(form['code_verifier']!)).bytes).replaceAll('=', '');
    if (form['code'] != 'good' || proof != challenge || form['client_id'] != Cloudflare.clientId) {
      return _json(400, {'error': 'invalid_grant', 'secret': 'never shown'});
    }
    final token = 'cloudflare-access-${++_granted}-0123456789';
    access.add(token);
    return _json(200, {'access_token': token, 'scope': 'workers-scripts.admin', 'token_type': 'bearer'});
  }

  Future<(int, List<int>)> _api(String method, Uri uri, Map<String, String> headers, List<int>? body) async {
    if (!access.contains(headers['Authorization']?.replaceFirst('Bearer ', ''))) {
      return _no(403, 10000, 'Authentication error');
    }
    final path = uri.path.replaceFirst('/client/v4/accounts', '').split('/').skip(1).toList();
    if (path.isEmpty) {
      return _ok([
        for (final MapEntry(:key, :value) in accounts.entries) {'id': key, 'name': value},
      ]);
    }
    switch ((method, path.skip(1).toList())) {
      case ('GET', ['workers', 'scripts']):
        return _ok([
          for (final MapEntry(:key, :value) in scripts.entries)
            {'id': key, 'tags': value.tags, 'migration_tag': ?value.migration},
        ]);
      case ('GET', ['workers', 'subdomain']):
        return subdomain == null ? _no(404, 10007, 'No subdomain') : _ok({'subdomain': subdomain});
      case ('PUT', ['workers', 'subdomain']):
        subdomain = (jsonDecode(utf8.decode(body!)) as Map)['subdomain'] as String;
        return _ok({'subdomain': subdomain});
      case ('PUT', ['workers', 'scripts', final name]):
        final boundary = headers['Content-Type']!.split('boundary=').last;
        final parts = utf8.decode(body!).split('--$boundary');
        String content(String part) => part.substring(part.indexOf('\r\n\r\n') + 4, part.length - 2);
        final metadata = jsonDecode(content(parts[1])) as Map<String, dynamic>;
        final before = scripts[name];
        final migrations = metadata['migrations'] as Map?;
        if (migrations != null && migrations['old_tag'] != before?.migration) {
          return _no(412, 10079, 'Migration tag precondition failed');
        }
        final bindings = <String, String>{};
        for (final binding in (metadata['bindings'] as List).cast<Map<String, dynamic>>()) {
          switch (binding['type']) {
            case 'inherit':
              if (before?.bindings[binding['name']] case final kept?) {
                bindings[binding['name'] as String] = kept;
              } else if (uri.queryParameters['bindings_inherit'] == 'strict') {
                return _no(400, 10021, 'No binding to inherit');
              }
            case 'secret_text' || 'plain_text':
              bindings[binding['name'] as String] = binding['text'] as String;
          }
        }
        final script = scripts[name] = FakeScript(
          tags: (metadata['tags'] as List).cast<String>(),
          migration: migrations?['new_tag'] as String? ?? before?.migration,
          code: content(parts[2]),
          bindings: bindings,
        )..isOpen = before?.isOpen ?? false;
        if (_port case final port?) {
          await _http(
            'POST',
            Uri.parse('http://127.0.0.1:$port/deploy'),
            const {},
            utf8.encode(jsonEncode({'script': script.code, 'bindings': script.bindings})),
          );
        }
        return _ok({'id': name});
      case ('POST', ['workers', 'scripts', final name, 'subdomain']):
        scripts[name]!.isOpen = true;
        return _ok(const <String, Object?>{});
      case ('DELETE', ['workers', 'scripts', final name]):
        scripts.remove(name);
        return _ok(null);
    }
    throw StateError('$method $uri');
  }

  static Future<(int, List<int>)> _http(String method, Uri uri, Map<String, String> headers, List<int>? body) async {
    final client = HttpClient();
    try {
      final request = await client.openUrl(method, uri);
      headers.forEach(request.headers.set);
      if (body != null) {
        request.contentLength = body.length;
        request.add(body);
      }
      final response = await request.close();
      final bytes = BytesBuilder();
      await response.forEach(bytes.add);
      if (response.statusCode == 599) {
        throw StateError(utf8.decode(bytes.takeBytes()));
      }
      return (response.statusCode, bytes.takeBytes());
    } finally {
      client.close(force: true);
    }
  }

  Future<(int, List<int>)> _pass(String method, Uri uri, Map<String, String> headers, List<int>? body) =>
      _http(method, Uri.parse('http://127.0.0.1:$_port/'), {...headers, 'x-url': '$uri'}, body);

  (int, List<int>) _serve(String call, FakeScript script, Map<String, String> headers, List<int>? body) {
    final json = body == null || body.isEmpty ? const {} : jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    (int, List<int>) no(int status, String code) => _json(status, {
      'error': {'code': code, 'message': 'The server says no.'},
    });
    final name = scripts.entries.firstWhere((entry) => entry.value == script).key;
    final host = 'https://$name.$subdomain.workers.dev';
    switch (call) {
      case 'GET /api/info':
        return _json(200, {
          'service': 'homeroll-agents',
          'api': 1,
          'build': script.bindings['BUILD'],
          'setup_id': script.bindings['SETUP_ID'],
          'drime_sign_in': true,
        });
      case 'POST /api/setup':
        if (json['secret'] != script.bindings['SETUP_SECRET']) {
          return no(403, 'wrong_secret');
        }
        key = accessKey(1);
        manage = manageKey;
        credential = null;
        return _json(200, {'access_key': key, 'manage_key': manage, 'mcp_url': '$host/mcp'});
    }
    if (headers['Authorization'] != 'Bearer $key') {
      return no(401, 'wrong_key');
    }
    if (call == 'GET /api/status' || call == 'POST /api/renew') {
      return _json(200, {'connected': credential != null, 'sign_in': credential is Map});
    }
    if (headers['Homeroll-Manage-Key'] != manage) {
      return no(403, 'forbidden');
    }
    switch (call) {
      case 'POST /api/connect':
        credential = json['token'] ?? json['consent'];
        folder = json['folder_id'] as int;
        return _json(200, const {'connected': true});
      case 'POST /api/rotate':
        key = accessKey(2);
        return _json(200, {'access_key': key, 'mcp_url': '$host/mcp'});
      case 'DELETE /api/links':
        linksEnded++;
        return _json(200, const <String, Object?>{});
      case 'DELETE /api/connection':
        final had = credential is Map;
        key = null;
        credential = null;
        return _json(200, {if (had) 'revoked': true});
    }
    throw StateError(call);
  }
}
