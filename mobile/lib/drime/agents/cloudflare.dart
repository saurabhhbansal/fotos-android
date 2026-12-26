import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:immich_mobile/drime/agents/agent_format.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';

/// Setting up the server in the person's own Cloudflare account, as `Cloudflare.swift` of the iPhone app does (section 8a
/// of the contract).

enum AgentFailureKind { refused, busy, unheard, other }

class AgentFailure implements Exception {
  final String message;
  final AgentFailureKind kind;

  /// The server's own word for what is wrong
  final String? code;

  const AgentFailure(this.message, {this.kind = AgentFailureKind.other, this.code});

  static const unexpected = AgentFailure('The server sent an unexpected reply.');

  @override
  String toString() => message;
}

/// Method, address, headers and body → status and body. Never follows a redirect: keys travel in the headers.
typedef AgentSend =
    Future<(int, List<int>)> Function(String method, Uri uri, Map<String, String> headers, List<int>? body);

Future<(int, List<int>)> agentSend(String method, Uri uri, Map<String, String> headers, List<int>? body) async {
  if (uri.scheme != 'https') {
    throw const AgentFailure('Only HTTPS addresses are allowed.');
  }
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..userAgent = 'Fotos';
  try {
    final request = await client.openUrl(method, uri);
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    if (body != null) {
      request.contentLength = body.length;
      request.add(body);
    }
    final response = await request.close().timeout(const Duration(seconds: 90));
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 60))) {
      bytes.add(chunk);
      if (bytes.length > 4000000) {
        throw AgentFailure.unexpected;
      }
    }
    return (response.statusCode, bytes.takeBytes());
  } finally {
    client.close(force: true);
  }
}

/// `assets/agent-server.js`: the server's code, and what Cloudflare has to know about it
class AgentServerCode {
  final List<int> file;
  final String build;
  final String compatibilityDate;
  final List<({String tag, List<String>? classes})> migrations;

  const AgentServerCode._(this.file, this.build, this.compatibilityDate, this.migrations);

  factory AgentServerCode(List<int> file) {
    final about = utf8
        .decode(file.take(4000).toList(), allowMalformed: true)
        .split('\n')
        .firstWhere((line) => line.startsWith('// about: '));
    final json = jsonDecode(about.substring(10)) as Map<String, dynamic>;
    return AgentServerCode._(file, json['build'] as String, json['compatibility_date'] as String, [
      for (final item in json['migrations'] as List)
        (tag: item['tag'] as String, classes: (item['new_sqlite_classes'] as List?)?.cast<String>()),
    ]);
  }
}

abstract final class Cloudflare {
  /// "Set up with Cloudflare", the same public client as the iPhone app's
  static const clientId = '9a7d3ae522a79402731d8a38b2a47072';
  static const scope = 'workers-scripts.admin';

  /// The only ones that are registered with the client
  static const ports = [52741, 52742, 52743];
  static final _dash = Uri.parse('https://dash.cloudflare.com');
  static final api = Uri.parse('https://api.cloudflare.com/client/v4/');

  /// The form for a token, filled in: the person only confirms and copies.
  static final tokenPage = _dash.replace(
    path: '/profile/api-tokens',
    queryParameters: {
      'permissionGroupKeys': '[{"key":"workers_scripts","type":"edit"}]',
      'accountId': '*',
      'zoneId': 'all',
      'name': 'Fotos',
    },
  );

  static const name = 'fotos-agents';

  /// Of servers made by early versions of the iPhone app
  static const nameBefore = 'homeroll-agents';
  static const tags = [name, nameBefore];

  static bool isName(String text) => RegExp(r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(text);
  static bool isAccount(String text) => RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(text);

  static Uri address(String script, String subdomain) => Uri.parse('https://$script.$subdomain.workers.dev');

  static String letters(int count) {
    const all = 'abcdefghijkmnpqrstuvwxyz23456789';
    final random = Random.secure();
    return [for (var i = 0; i < count; i++) all[random.nextInt(all.length)]].join();
  }

  /// Cloudflare has trouble with a challenge that begins with "-" or "_".
  static String verifier() {
    while (true) {
      final verifier = DrimeOAuth.random(48);
      if (RegExp('^[A-Za-z0-9]').hasMatch(DrimeOAuth.challenge(verifier))) {
        return verifier;
      }
    }
  }

  static Uri authorize({required String redirect, required String state, required String challenge}) => _dash.replace(
    path: '/oauth2/auth',
    queryParameters: {
      'response_type': 'code',
      'client_id': clientId,
      'redirect_uri': redirect,
      'scope': scope,
      'state': state,
      'code_challenge': challenge,
      'code_challenge_method': 'S256',
    },
  );

  static Future<(int, List<int>)> _form(AgentSend send, String path, Map<String, String> fields) => send(
    'POST',
    _dash.replace(path: path),
    const {'Content-Type': 'application/x-www-form-urlencoded', 'Accept': 'application/json'},
    utf8.encode(Uri(queryParameters: fields).query),
  );

  /// Says no more than that it did not work: the answer can hold secrets.
  static Future<String> exchange(
    AgentSend send, {
    required String code,
    required String verifier,
    required String redirect,
  }) async {
    final (status, body) = await _form(send, '/oauth2/token', {
      'grant_type': 'authorization_code',
      'code': code,
      'redirect_uri': redirect,
      'client_id': clientId,
      'code_verifier': verifier,
    });
    final json = _json(body);
    final access = json['access_token'];
    if (status != 200 || access is! String || token(access) == null) {
      throw const AgentFailure('Cloudflare did not complete the sign-in. Please try again.');
    }
    if (json['scope'] case final String granted when !granted.split(' ').contains(scope)) {
      throw const AgentFailure(
        'The permission to edit Workers was not given. The server can’t be made without it.',
        kind: AgentFailureKind.refused,
      );
    }
    return access;
  }

  /// Ends the access. Without a connection it runs out by itself.
  static Future<void> revoke(AgentSend send, String token) async {
    for (var i = 0; i < 2; i++) {
      try {
        final fields = {'token': token, 'token_type_hint': 'access_token', 'client_id': clientId};
        if ((await _form(send, '/oauth2/revoke', fields)).$1 == 200) {
          return;
        }
      } on Exception {
        continue;
      }
    }
  }

  /// What was pasted, if it can be a token at all
  static String? token(String text) {
    final trimmed = text.trim();
    return RegExp(r'^[\x21-\x7E]{20,4096}$').hasMatch(trimmed) ? trimmed : null;
  }

  static Map<String, dynamic> _json(List<int> body) {
    try {
      final json = jsonDecode(utf8.decode(body));
      return json is Map<String, dynamic> ? json : const {};
    } on FormatException {
      return const {};
    }
  }
}

typedef CloudflareAccount = ({String id, String name});
typedef CloudflareScript = ({String id, List<String> tags, String? migration});

/// Cloudflare's API with one access, which is kept in memory only
class CloudflareApi {
  final String _token;
  final AgentSend _send;

  const CloudflareApi(this._token, this._send);

  Future<(int, Map<String, dynamic>)> _ask(
    String method,
    String path, {
    Object? json,
    (String, List<int>)? body,
  }) async {
    final (status, answer) = await _send(method, Cloudflare.api.resolve(path), {
      'Authorization': 'Bearer $_token',
      'Accept': 'application/json',
      if (json != null) 'Content-Type': 'application/json',
      if (body != null) 'Content-Type': body.$1,
    }, json == null ? body?.$2 : utf8.encode(jsonEncode(json)));
    if (status == 401 || status == 403) {
      throw const AgentFailure(
        'Cloudflare did not accept this access. It needs the permission “Workers Scripts: Edit” for your account, and '
        'your role there must allow it.',
        kind: AgentFailureKind.refused,
      );
    }
    if (status == 429) {
      throw const AgentFailure('Cloudflare is busy. Try again in a few minutes.', kind: AgentFailureKind.busy);
    }
    return (status, Cloudflare._json(answer));
  }

  void _check(int status, Map<String, dynamic> json, {String? secret}) {
    if (status >= 200 && status < 300 && json['success'] != false) {
      return;
    }
    final errors = json['errors'];
    final error = errors is List
        ? errors.whereType<Map>().where((e) => '${e['message'] ?? ''}'.isNotEmpty).firstOrNull
        : null;
    if (error == null) {
      throw AgentFailure('Cloudflare answered with error $status.');
    }
    // its own sentence, without anything secret in it
    var words = '${error['message']}'.replaceAll(_token, '…');
    if (secret != null) {
      words = words.replaceAll(secret, '…');
    }
    throw AgentFailure('Cloudflare says: ${AgentText.line(words, 240)} (${error['code']})');
  }

  Future<Object?> _value(String method, String path, {Object? json}) async {
    final (status, answer) = await _ask(method, path, json: json);
    _check(status, answer);
    return answer['result'] ?? (throw const AgentFailure('Cloudflare sent an unexpected reply.'));
  }

  static String _id(String account) =>
      Cloudflare.isAccount(account) ? account : throw const AgentFailure('This is not a Cloudflare account.');

  static String _script(String name) =>
      Cloudflare.isName(name) ? name : throw const AgentFailure('This is not a name for a Worker.');

  Future<List<CloudflareAccount>> accounts() async => [
    for (final item in (await _value('GET', 'accounts?per_page=50'))! as List)
      if (Cloudflare.isAccount('${item['id']}')) (id: '${item['id']}', name: AgentText.line('${item['name']}', 80)),
  ];

  Future<List<CloudflareScript>> scripts(String account) async => [
    for (final item in (await _value('GET', 'accounts/${_id(account)}/workers/scripts'))! as List)
      (
        id: '${item['id']}',
        tags: (item['tags'] as List? ?? const []).whereType<String>().toList(),
        migration: item['migration_tag'] as String?,
      ),
  ];

  /// null: the account has no address below workers.dev yet
  Future<String?> subdomain(String account) async {
    final (status, json) = await _ask('GET', 'accounts/${_id(account)}/workers/subdomain');
    final errors = json['errors'];
    if (status == 404 || errors is List && errors.any((error) => error is Map && error['code'] == 10007)) {
      return null;
    }
    _check(status, json);
    final name = json['result'] is Map ? '${json['result']['subdomain'] ?? ''}' : '';
    return Cloudflare.isName(name) ? name : null;
  }

  /// Only for an account without one, because all its Workers share it
  Future<String> makeSubdomain(String account) async {
    for (var tries = 0; ; tries++) {
      try {
        final name = 'fotos-${Cloudflare.letters(10)}';
        final path = 'accounts/${_id(account)}/workers/subdomain';
        final result = await _value('PUT', path, json: {'subdomain': name});
        if (result is Map && Cloudflare.isName('${result['subdomain']}')) {
          return '${result['subdomain']}';
        }
        throw const AgentFailure('Cloudflare sent an unexpected reply.');
      } on AgentFailure catch (failure) {
        // the name may be taken
        if (failure.kind != AgentFailureKind.other || tries == 2) {
          rethrow;
        }
      }
    }
  }

  static const _newer = AgentFailure(
    'The server in your Cloudflare account is newer than this app. Update the app first.',
  );

  /// What the server's storage still has to go through; null: nothing. A migration is never sent twice.
  static Map<String, Object?>? migration(String? before, List<({String tag, List<String>? classes})> all) {
    final at = all.indexWhere((step) => step.tag == before);
    if (before != null && at < 0) {
      throw _newer;
    }
    final rest = all.sublist(at + 1);
    if (rest.isEmpty) {
      return null;
    }
    final steps = [
      for (final step in rest) {'new_sqlite_classes': ?step.classes},
    ];
    return {if (steps.length == 1) ...steps.single else 'steps': steps, 'new_tag': rest.last.tag, 'old_tag': ?before};
  }

  /// Without a [secret] the server keeps the one it has.
  Future<void> upload({
    required String account,
    required String script,
    required AgentServerCode code,
    required String setupId,
    String? migrated,
    String? secret,
  }) async {
    final metadata = jsonEncode({
      'main_module': 'index.js',
      'compatibility_date': code.compatibilityDate,
      'bindings': [
        {'type': 'durable_object_namespace', 'name': 'CONNECTION', 'class_name': 'Connection'},
        {'type': 'plain_text', 'name': 'SETUP_ID', 'text': setupId},
        {'type': 'plain_text', 'name': 'BUILD', 'text': code.build},
        if (secret == null)
          {'type': 'inherit', 'name': 'SETUP_SECRET'}
        else
          {'type': 'secret_text', 'name': 'SETUP_SECRET', 'text': secret},
      ],
      'tags': Cloudflare.tags,
      'observability': {'enabled': false},
      'migrations': ?migration(migrated, code.migrations),
    });
    final boundary = 'fotos-${Cloudflare.letters(24)}';
    final body = BytesBuilder(copy: false)
      ..add(
        utf8.encode(
          '--$boundary\r\nContent-Disposition: form-data; name="metadata"\r\nContent-Type: application/json\r\n\r\n'
          '$metadata\r\n--$boundary\r\nContent-Disposition: form-data; name="index.js"; filename="index.js"\r\n'
          'Content-Type: application/javascript+module\r\n\r\n',
        ),
      )
      ..add(code.file)
      ..add(utf8.encode('\r\n--$boundary--\r\n'));
    // strict: without the secret it kept, this fails instead of leaving a server nobody can set up
    final query = secret == null ? '?bindings_inherit=strict' : '';
    final (status, json) = await _ask(
      'PUT',
      'accounts/${_id(account)}/workers/scripts/${_script(script)}$query',
      body: ('multipart/form-data; boundary=$boundary', body.takeBytes()),
    );
    _check(status, json, secret: secret);
  }

  /// Gives it its address below workers.dev
  Future<void> open(String account, String script) async {
    final (status, json) = await _ask(
      'POST',
      'accounts/${_id(account)}/workers/scripts/${_script(script)}/subdomain',
      json: const {'enabled': true, 'previews_enabled': false},
    );
    _check(status, json);
  }

  Future<void> delete(String account, String script) async {
    final (status, json) = await _ask('DELETE', 'accounts/${_id(account)}/workers/scripts/${_script(script)}');
    if (status != 404) {
      _check(status, json);
    }
  }
}

/// Where the server goes. `isOurs`: it is one made by this app or the iPhone app, with the last migration Cloudflare did.
typedef CloudflarePlace = ({String account, String script, bool isOurs, String? migrated});

class CloudflareInstaller {
  final CloudflareApi api;
  final AgentServerCode code;

  /// Is a server for assistants at this address?
  final Future<bool> Function(Uri base) probe;

  const CloudflareInstaller(this.api, this.code, this.probe);

  /// A Worker that is not ours is never touched: the server gets another name then.
  Future<CloudflarePlace> look(String account, {String? unfinished}) async {
    final all = await api.scripts(account);
    final ours = all.where((script) => script.tags.any(Cloudflare.tags.contains)).toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    CloudflareScript? named(String? name) => ours.where((script) => script.id == name).firstOrNull;
    final mine = named(unfinished) ?? named(Cloudflare.name) ?? named(Cloudflare.nameBefore) ?? ours.firstOrNull;
    if (mine != null) {
      return (account: account, script: mine.id, isOurs: true, migrated: mine.migration);
    }
    // without our mark: made by hand from the same code, or something else of that name
    for (final same in all.where((script) => Cloudflare.tags.contains(script.id))) {
      final subdomain = await api.subdomain(account);
      if (subdomain != null && await probe(Cloudflare.address(same.id, subdomain))) {
        return (account: account, script: same.id, isOurs: true, migrated: same.migration);
      }
    }
    var name = Cloudflare.name;
    while (all.any((script) => script.id == name)) {
      name = '${Cloudflare.name}-${Cloudflare.letters(6)}';
    }
    return (account: account, script: name, isOurs: false, migrated: null);
  }

  Future<Uri> addressOf(CloudflarePlace place) async =>
      Cloudflare.address(place.script, await api.subdomain(place.account) ?? await api.makeSubdomain(place.account));

  Future<void> upload(CloudflarePlace place, {required String setupId, String? secret}) async {
    await api.upload(
      account: place.account,
      script: place.script,
      code: code,
      setupId: setupId,
      migrated: place.migrated,
      secret: secret,
    );
    await api.open(place.account, place.script);
  }

  /// The server at [base] that the app made in [account]; null: it is no longer there. Throws for any other one.
  Future<CloudflarePlace?> find(Uri base, String account) async {
    final parts = base.host.split('.');
    const foreign = AgentFailure('The Worker at this address is not the one the app made. The app does not touch it.');
    if (parts.length != 4 || parts[2] != 'workers' || parts[3] != 'dev') {
      throw foreign;
    }
    if (!(await api.accounts()).any((known) => known.id == account)) {
      throw const AgentFailure('The server is in another Cloudflare account. Sign in to that one.');
    }
    final script = (await api.scripts(account)).where((script) => script.id == parts[0]).firstOrNull;
    if (script == null) {
      return null;
    }
    if (!script.tags.any(Cloudflare.tags.contains) || await api.subdomain(account) != parts[1]) {
      throw foreign;
    }
    return (account: account, script: script.id, isOurs: true, migrated: script.migration);
  }
}

/// The keys of a connection: for assistants, and the one only this app has
typedef AgentKeys = ({String access, String manage, String url});

/// The server in the person's own Cloudflare account (section 8 of the contract)
class AgentWorker {
  final Uri base;
  final AgentSend _send;

  const AgentWorker(this.base, this._send);

  /// An HTTPS address without anything that does not belong there; null: it is none
  static Uri? address(String text) {
    var trimmed = text.trim();
    if (!trimmed.contains('://')) {
      trimmed = 'https://$trimmed';
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'https' || !uri.host.contains('.') || uri.userInfo.isNotEmpty) {
      return null;
    }
    final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    return Uri(scheme: 'https', host: uri.host, port: uri.hasPort ? uri.port : null, path: path);
  }

  Future<Map<String, dynamic>> _call(
    String method,
    String path, {
    Object? body,
    AgentKeys? keys,
    bool isManaging = false,
  }) async {
    final int status;
    final List<int> answer;
    try {
      (status, answer) = await _send(method, base.replace(path: '${base.path}/api/$path'), {
        'Accept': 'application/json',
        if (body != null) 'Content-Type': 'application/json',
        if (keys != null) 'Authorization': 'Bearer ${keys.access}',
        if (keys != null && isManaging) 'Homeroll-Manage-Key': keys.manage,
      }, body == null ? null : utf8.encode(jsonEncode(body)));
    } on AgentFailure {
      rethrow;
    } on Exception {
      throw const AgentFailure('The server could not be reached.', kind: AgentFailureKind.unheard);
    }
    final json = Cloudflare._json(answer);
    if (status < 200 || status >= 300) {
      // its own refusals carry a code; others are Cloudflare's, for an address that is not known everywhere yet
      final error = json['error'];
      final code = error is Map && error['code'] is String ? error['code'] as String : null;
      throw AgentFailure(
        error is Map && error['message'] is String
            ? AgentText.line(error['message'] as String, 200)
            : 'The server answered with error $status.',
        code: code,
        kind: code == null && (status == 404 || status >= 500) ? AgentFailureKind.unheard : AgentFailureKind.other,
      );
    }
    return json;
  }

  Future<({String? setupId, String? build, bool hasSignIn})> info() async {
    final json = await _call('GET', 'info');
    if (json['service'] != 'homeroll-agents') {
      throw const AgentFailure('There is no Fotos server at this address.');
    }
    if (json['api'] != 1) {
      throw const AgentFailure('This server needs another version of the app.');
    }
    return (
      setupId: json['setup_id'] as String?,
      build: json['build'] as String?,
      hasSignIn: json['drime_sign_in'] == true,
    );
  }

  AgentKeys _keys(Map<String, dynamic> json, {String? manage}) {
    final (access, managing, url) = (json['access_key'], json['manage_key'] ?? manage, json['mcp_url']);
    if (access is! String || managing is! String || url is! String || address(url)?.host != base.host) {
      throw AgentFailure.unexpected;
    }
    return (access: access, manage: managing, url: url);
  }

  /// Ends an earlier connection.
  Future<AgentKeys> setUp(String secret) async => _keys(await _call('POST', 'setup', body: {'secret': secret}));

  /// Gives the server the folder and its way into Drime: a `token`, or the person's `consent`, which the server redeems.
  Future<void> connect(AgentKeys keys, int folder, {String? token, Map<String, String>? consent}) async {
    final body = {'token': ?token, 'consent': ?consent, 'folder_id': folder};
    try {
      final answer = await _call('POST', 'connect', body: body, keys: keys, isManaging: true);
      if (answer['connected'] == true) {
        return;
      }
    } on AgentFailure catch (failure) {
      // only the answer was lost? A consent works once, so asking saves the person another round.
      if (consent == null || failure.kind != AgentFailureKind.unheard) {
        rethrow;
      }
      final now = await status(keys);
      if (now.isConnected && now.hasSignIn) {
        return;
      }
      rethrow;
    }
    throw AgentFailure.unexpected;
  }

  static ({bool isConnected, bool hasSignIn, bool isSignedOut, DateTime? lastUsed}) _status(
    Map<String, dynamic> json,
  ) => (
    isConnected: json['connected'] == true,
    hasSignIn: json['sign_in'] == true,
    isSignedOut: json['signed_out'] == true,
    lastUsed: DateTime.tryParse('${json['last_used'] ?? ''}'),
  );

  Future<({bool isConnected, bool hasSignIn, bool isSignedOut, DateTime? lastUsed})> status(AgentKeys keys) async =>
      _status(await _call('GET', 'status', keys: keys));

  /// Lets the server renew its sign-in if it has been idle for long
  Future<({bool isConnected, bool hasSignIn, bool isSignedOut, DateTime? lastUsed})> renew(AgentKeys keys) async =>
      _status(await _call('POST', 'renew', body: const <String, Object?>{}, keys: keys));

  Future<AgentKeys> rotate(AgentKeys keys) async => _keys(
    await _call('POST', 'rotate', body: const <String, Object?>{}, keys: keys, isManaging: true),
    manage: keys.manage,
  );

  Future<void> endLinks(AgentKeys keys) => _call('DELETE', 'links', keys: keys, isManaging: true);

  /// Whether the server's own sign-in at Drime was ended; null: it had none
  Future<bool?> disconnect(AgentKeys keys) async =>
      (await _call('DELETE', 'connection', keys: keys, isManaging: true))['revoked'] as bool?;
}
