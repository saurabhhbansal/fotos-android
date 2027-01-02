import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:immich_mobile/drime/agents/agent_applier.dart';
import 'package:immich_mobile/drime/agents/agent_catalog.dart';
import 'package:immich_mobile/drime/agents/agent_drive.dart';
import 'package:immich_mobile/drime/agents/agent_format.dart';
import 'package:immich_mobile/drime/agents/agent_phones.dart';
import 'package:immich_mobile/drime/agents/cloudflare.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';

/// Keeps the keys of the server; encrypted on a phone
abstract interface class AgentVault {
  Future<String?> read();
  Future<void> write(String? text);
}

/// What the assistants' side needs from the library
abstract interface class AgentHost implements AgentLibrary {
  /// null: the library is not known yet
  /// [chosen]: IDs assistants gave to people they made → those of the library
  Future<AgentCatalog?> catalog(AgentSharing sharing, Map<String, String> chosen);

  /// Everything an assistant may know now
  Set<String> get visible;

  /// A small JPEG without anything about where and when
  Future<Uint8List?> picture(String item);

  /// The folder for assistants in Drime, made if need be
  Future<DrimeEntry> folder();

  /// This phone as the devices of the library know it
  ({String id, String name}) get phone;
}

enum _Purpose { setUp, update, remove }

/// The connection to the server in the person's Cloudflare account
class _Link {
  final Uri base;
  final int folder;

  /// The Cloudflare account, if the app made the server; null: made by hand
  final String? account;

  /// The server has its own sign-in at Drime, not a token made by hand
  final bool hasSignIn;

  const _Link(this.base, this.folder, this.account, {required this.hasSignIn});

  _Link.fromJson(Map<String, dynamic> json)
    : this(
        Uri.parse(json['base'] as String),
        json['folder'] as int,
        json['account'] as String?,
        hasSignIn: json['signIn'] == true,
      );

  Map<String, Object?> toJson() => {'base': '$base', 'folder': folder, 'account': account, 'signIn': hasSignIn};
}

/// A set-up that is not finished. It goes on after the app was closed.
class _Setup {
  final String? account;
  final String script;
  final Uri base;
  final String id;

  /// `cloudflare`: is being uploaded; `address`: waits for its address to answer; `drime`: needs its way into Drime
  final String step;

  const _Setup({required this.account, required this.script, required this.base, required this.id, required this.step});

  _Setup.fromJson(Map<String, dynamic> json)
    : this(
        account: json['account'] as String?,
        script: json['script'] as String,
        base: Uri.parse(json['base'] as String),
        id: json['id'] as String,
        step: json['step'] as String,
      );

  _Setup at(String step) => _Setup(account: account, script: script, base: base, id: id, step: step);

  Map<String, Object?> toJson() => {'account': account, 'script': script, 'base': '$base', 'id': id, 'step': step};
}

/// AI assistants: off until the person sets up a server in their own Cloudflare account. It answers assistants from a list
/// this app keeps in the person's Drime. This phone decides everything; assistants only ask (`AgentCenter.swift`,
/// `AgentCloudflare.swift`).
class AgentCenter {
  static const _every = Duration(hours: 3);
  static const _poll = Duration(minutes: 4);
  static const _linkLife = Duration(minutes: 16);
  static const _staleOnLeaving = Duration(minutes: 30);

  /// The Drime app of the server, not the one of this app: a fault there must not end the sign-in of this phone.
  static const drimeClient = 'foto_86a06ef1c60a99d5';
  static const _cancelledText = 'cancelled';
  static const _forgotten = 'This phone forgot the server. Nothing was removed in Cloudflare or in Drime.';
  static const _unreachable = 'The server cannot be reached. Try again.';
  static const _newer = 'The other phone has a newer version. Update this app first.';

  final DrimeApi api;
  final AgentHost host;
  final AgentVault vault;
  final Directory directory;

  /// A network the backup may use: what can wait goes over no other
  final Future<bool> Function() mayUseNetwork;

  /// Battery saver is on
  final Future<bool> Function() isSaving;

  /// Told how many proposals wait for the person, whenever that number changes
  final void Function(int)? onWaiting;
  final AgentServerCode? code;
  final AgentSend send;
  final Future<void> Function(Duration) pause;
  final String app;
  final DateTime Function() now;

  AgentSharing _sharing = const AgentSharing();
  _Link? _link;
  _Setup? _setup;
  AgentState _state = AgentState();
  String? _fingerprint;
  DateTime? _lastExport;
  DateTime? _renewed;
  DateTime? _linksEnd;
  bool _isDue = false;
  bool _isUrgent = false;
  bool _isSignedOut = false;

  /// The server no longer accepts this phone's key: somebody, mostly another phone, set it up anew. No list is written
  /// then, and nothing at the server is touched.
  bool _isTakenOver = false;

  /// "agent-writer-v1.json" as last read: the one phone that writes, once several use the server
  AgentWriter? _writer;

  /// A newer version of the app wrote that file
  bool _isWriterNewer = false;

  AgentKeys? _keys;
  AgentKeys? _newKeys;
  String? _setupSecret;

  /// What it is doing, for the page
  String? _doing;
  String? _said;
  Map<String, Object?>? _ask;
  CloudflarePlace? _asked;
  String? _syncProblem;

  /// The access to Cloudflare, in memory until the job is done
  ({String token, bool isPasted, _Purpose purpose})? _access;
  Timer? _limit;
  _Loopback? _loopback;

  Timer? _polling;
  Timer? _waiting;
  Future<void>? _syncing;
  Future<void> _last = Future.value();
  Set<String>? _exported;
  bool _isClosed = false;

  AgentCenter({
    required this.api,
    required this.host,
    required this.vault,
    required this.directory,
    required this.mayUseNetwork,
    this.isSaving = _never,
    this.onWaiting,
    required this.app,
    this.code,
    this.send = agentSend,
    this.pause = Future.delayed,
    this.now = DateTime.now,
  });

  static Future<bool> _never() async => false;

  File get _file => File('${directory.path}/agents.json');
  File get _exportedFile => File('${directory.path}/agents-exported.json');

  AgentApplier get _applier => AgentApplier(_state, host, _save);

  bool get isConnected => _link != null;

  /// Whether this phone writes the list, as far as the last look says
  AgentTurn get _turn =>
      _isWriterNewer ? AgentTurn.outdated : AgentTurn.of(_writer ?? const NoWriterFile(), host.phone.id);

  /// Another phone uses the server too
  bool get _isShared => switch (_writer) {
    final writer? => writer.isShared || writer.writer != null && writer.writer != host.phone.id,
    null => false,
  };

  Future<void> load() async {
    try {
      final json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      DateTime? time(String key) => switch (json[key]) {
        final int at => DateTime.fromMillisecondsSinceEpoch(at),
        _ => null,
      };
      _sharing = AgentSharing.fromJson(json['sharing'] as Map<String, dynamic>);
      _state = AgentState.fromJson(json['state'] as Map<String, dynamic>);
      _link = switch (json['link']) {
        final Map<String, dynamic> link => _Link.fromJson(link),
        _ => null,
      };
      _setup = switch (json['setup']) {
        final Map<String, dynamic> setup => _Setup.fromJson(setup),
        _ => null,
      };
      _fingerprint = json['fingerprint'] as String?;
      _lastExport = time('lastExport');
      _renewed = time('renewed');
      _linksEnd = time('linksEnd');
      _isDue = json['due'] == true;
      _isUrgent = json['urgent'] == true;
      _isSignedOut = json['signedOut'] == true;
      _isTakenOver = json['takenOver'] == true;
      _writer = switch (json['writer']) {
        final Map<String, dynamic> writer => AgentWriter.fromJson(writer),
        _ => null,
      };
      _isWriterNewer = json['writerNewer'] == true;
    } on FileSystemException {
      // never used
      return;
    } catch (_) {
      // kept for a look; what was asked for is not lost in Drime
      await _file.rename('${_file.path}.bad');
    }
    final secrets = switch (await vault.read()) {
      final String text => jsonDecode(text) as Map<String, dynamic>,
      null => const <String, dynamic>{},
    };
    AgentKeys? keys(String key) => switch (secrets[key]) {
      {'access': final String access, 'manage': final String manage, 'url': final String url} => (
        access: access,
        manage: manage,
        url: url,
      ),
      _ => null,
    };
    _keys = keys('keys');
    _newKeys = keys('newKeys');
    _setupSecret = secrets['setupSecret'] as String?;
    _tellWaiting();
    _start();
  }

  int _toldWaiting = 0;

  void _tellWaiting() {
    final waiting = _state.requests.length;
    if (waiting != _toldWaiting) {
      _toldWaiting = waiting;
      onWaiting?.call(waiting);
    }
  }

  Future<void> _saving = Future.value();

  Future<void> _save() {
    _tellWaiting();
    return _saving = _saving.then((_) async {
      final partial = File('${_file.path}.new');
      await partial.writeAsString(
        jsonEncode({
          'sharing': _sharing.toJson(),
          'state': _state.toJson(),
          'link': _link?.toJson(),
          'setup': _setup?.toJson(),
          'fingerprint': _fingerprint,
          'lastExport': _lastExport?.millisecondsSinceEpoch,
          'renewed': _renewed?.millisecondsSinceEpoch,
          'linksEnd': _linksEnd?.millisecondsSinceEpoch,
          'due': _isDue,
          'urgent': _isUrgent,
          'signedOut': _isSignedOut,
          'takenOver': _isTakenOver,
          'writer': _writer?.toJson(),
          'writerNewer': _isWriterNewer,
        }),
        flush: true,
      );
      await partial.rename(_file.path);
    });
  }

  Future<void> _keepSecrets() {
    Map<String, String>? json(AgentKeys? keys) =>
        keys == null ? null : {'access': keys.access, 'manage': keys.manage, 'url': keys.url};
    final secrets = {'keys': ?json(_keys), 'newKeys': ?json(_newKeys), 'setupSecret': ?_setupSecret};
    return vault.write(secrets.isEmpty ? null : jsonEncode(secrets));
  }

  Future<void> close() async {
    _isClosed = true;
    _polling?.cancel();
    _waiting?.cancel();
    _limit?.cancel();
    await _loopback?.close();
    await _syncing;
    // what is being written down is finished before the directory can go
    await _saving.then((_) {}, onError: (_) {});
  }

  // For the page

  Map<String, Object?> get state => {
    'sharing': _sharing.toJson(),
    'link': switch ((_link, _keys)) {
      (final link?, final keys?) => {
        'host': link.base.host,
        'url': keys.url,
        'key': keys.access,
        'isMade': link.account != null,
        'hasSignIn': link.hasSignIn,
      },
      _ => null,
    },
    'setup': switch (_setup) {
      final setup? => {'step': setup.step, 'host': setup.base.host},
      null => null,
    },
    'doing': _doing,
    'said': _said,
    'ask': _ask,
    'isSignedOut': _isSignedOut,
    'isTakenOver': _isTakenOver,
    if (_link != null) ...{'turn': _turn.name, 'isShared': _isShared, 'writerName': _writer?.name},
    'isSyncing': _syncing != null,
    'syncProblem': _syncProblem,
    'lastExport': _lastExport?.toUtc().toIso8601String(),
    'requests': [
      for (final request in _state.requests)
        {...request.toJson(), 'id': request.id, 'items': request.items.map(host.current).nonNulls.toList()},
    ],
    'history': [
      for (final batch in _state.batches.reversed)
        if (batch.isFinished)
          {
            'id': batch.id,
            'received': batch.received.millisecondsSinceEpoch,
            'client': batch.client,
            'note': batch.note,
            'status': batch.status,
            'canUndo': batch.canUndo,
            'results': [for (final result in batch.results) result.toJson()],
          },
    ],
  };

  /// `action` as the page asks for it. Long work goes on after the answer; the page looks at [state] meanwhile.
  Future<Map<String, Object?>> act(String action, Map<String, dynamic> how) async {
    final purpose = _Purpose.values.where((purpose) => purpose.name == how['purpose']).firstOrNull ?? _Purpose.setUp;
    switch (action) {
      case 'state':
        break;
      case 'sharing':
        await _share(AgentSharing.fromJson(how));
      case 'signIn':
        return {...state, 'url': '${await _signIn(purpose)}'};
      case 'paste':
        final token = Cloudflare.token('${how['token']}');
        if (token == null) {
          throw const DrimeException(400, 'This is not a Cloudflare token. Copy it in Cloudflare again.');
        }
        _work('Asking Cloudflare…', () => _begin((token: token, isPasted: true, purpose: purpose)));
      case 'choose':
        _ask = null;
        _work('Asking Cloudflare…', () => _look('${how['account']}'));
      case 'confirm':
        final (ask, place) = (_ask, _asked);
        if (ask == null || place == null) {
          break;
        }
        _ask = null;
        if (ask['kind'] == 'remove') {
          _work('Removing the server…', () => _remove(place));
        } else {
          _work('Making the server…', () => _install(place));
        }
      case 'cancel':
        _ask = null;
        _asked = null;
        _loopback?.cancel();
        await _release();
      case 'resume':
        if (_setup?.step == 'address') {
          _work('Waiting for the server…', _reach);
        }
      case 'byHand':
        final base = AgentWorker.address('${how['address']}');
        final secret = '${how['secret'] ?? ''}'.trim();
        if (base == null || secret.isEmpty) {
          throw const DrimeException(400, 'Enter the address of your server and its setup secret.');
        }
        _work('Connecting…', () => _byHand(base, secret));
      case 'allow':
        return {...state, 'url': '${await _allow()}'};
      case 'token':
        final token = '${how['token'] ?? ''}'.trim();
        if (token.isEmpty) {
          throw const DrimeException(400, 'Paste the token you made in Drime.');
        }
        _work(
          'Connecting…',
          () => _attach((worker, keys, folder) => worker.connect(keys, folder, token: token), false),
        );
      case 'startOver':
        _setup = null;
        _said = null;
        _newKeys = null;
        _setupSecret = null;
        await _keepSecrets();
        await _save();
      case 'join':
        final code =
            AgentJoinCode.read('${how['code']}') ?? (throw const DrimeException(400, 'This is not a code from Fotos.'));
        _work('Connecting…', () => _join(code));
      case 'joinCode':
        final code = await _told(_joinCode);
        return {...state, 'code': code};
      case 'takeOver':
        await _told(_takeOver);
      case 'leave':
        _said = null;
        _said = await _leave();
      case 'look':
        return {...state, ...await _lookAtServer()};
      case 'rotate':
        await _rotate();
      case 'disconnect':
        _said = null;
        _said = await _disconnect();
      case 'sync':
        _isDue = true;
        await sync();
      case 'wake':
        await _wake(isLeaving: how['isLeaving'] == true);
      case 'undo':
        final count = await _exclusive(() => _applier.undo('${how['id']}'));
        _soon(isDue: true);
        return {...state, 'undone': count};
      case 'resolve':
        await _exclusive(
          () => _applier.resolve(
            '${how['id']}',
            applied: how['applied'] as int? ?? 0,
            kept: how['kept'] as int? ?? 0,
            isDeclined: how['isDeclined'] == true,
          ),
        );
        _soon(isDue: true);
      default:
        throw const DrimeException(404, 'Unknown.');
    }
    return state;
  }

  Future<void> _share(AgentSharing sharing) async {
    final isLess = sharing.isLessThan(_sharing);
    _sharing = sharing;
    if (isLess) {
      _endLinks();
    }
    await _save();
    _soon(isDue: true, isUrgent: isLess);
  }

  Future<T> _exclusive<T>(Future<T> Function() work) {
    final mine = _last.then((_) => work());
    _last = mine.then((_) {}, onError: (_) {});
    return mine;
  }

  // Setting up

  void _work(String what, Future<void> Function() job) {
    if (_doing != null) {
      return;
    }
    _doing = what;
    _said = null;
    unawaited(() async {
      try {
        await job();
      } on AgentFailure catch (failure) {
        _said = failure.message == _cancelledText ? null : failure.message;
      } on DrimeException catch (error) {
        _said = error.message;
      } on Exception {
        _said = 'The connection was lost. Please try again.';
      }
      if (_ask == null) {
        await _release();
      }
      _doing = null;
      await _save();
    }());
  }

  /// Ends the access. A pasted token can only be deleted by the person.
  Future<void> _release() async {
    _limit?.cancel();
    final access = _access;
    _access = null;
    if (access != null && !access.isPasted) {
      await Cloudflare.revoke(send, access.token);
    }
  }

  void _question(Map<String, Object?> ask, [CloudflarePlace? place]) {
    _ask = ask;
    _asked = place;
    // one that nobody answers must not keep the access
    _limit?.cancel();
    _limit = Timer(const Duration(minutes: 10), () {
      _ask = null;
      _asked = null;
      unawaited(_release());
    });
  }

  Future<Uri> _signIn(_Purpose purpose) async {
    if (_doing != null) {
      throw const DrimeException(409, 'Something else is still going on. Please wait a moment.');
    }
    await _loopback?.close();
    final loopback = _loopback = await _Loopback.open(Cloudflare.ports);
    final verifier = Cloudflare.verifier();
    _work('Waiting for Cloudflare…', () async {
      final code = await loopback.code(
        refused:
            'Cloudflare did not connect the app. If you did not decline it yourself, your Cloudflare account may not allow '
            'it. Use a Cloudflare token instead.',
      );
      final token = await Cloudflare.exchange(send, code: code, verifier: verifier, redirect: loopback.redirect);
      await _begin((token: token, isPasted: false, purpose: purpose));
    });
    return Cloudflare.authorize(
      redirect: loopback.redirect,
      state: loopback.state,
      challenge: DrimeOAuth.challenge(verifier),
    );
  }

  CloudflareInstaller get _installer {
    final access = _access;
    if (access == null) {
      throw const AgentFailure('The access to Cloudflare has ended. Please try again.');
    }
    return CloudflareInstaller(
      CloudflareApi(access.token, send),
      code ?? (throw const AgentFailure('The server’s code is missing in this version of the app.')),
      (base) async {
        try {
          await AgentWorker(base, send).info();
          return true;
        } on AgentFailure {
          return false;
        }
      },
    );
  }

  Future<void> _begin(({String token, bool isPasted, _Purpose purpose}) access) async {
    _access = access;
    _doing = 'Asking Cloudflare…';
    if (access.purpose != _Purpose.setUp) {
      return _existing(access.purpose);
    }
    final accounts = await _installer.api.accounts();
    if (accounts.where((account) => account.id == _setup?.account).firstOrNull case final account?) {
      return _look(account.id);
    }
    if (accounts.isEmpty) {
      throw const AgentFailure(
        'This access shows no Cloudflare account. Make the token again and choose your account under Account Resources.',
      );
    }
    if (accounts.length == 1) {
      return _look(accounts.single.id);
    }
    _question({
      'kind': 'account',
      'accounts': [
        for (final (:id, :name) in accounts) {'id': id, 'name': name},
      ],
    });
  }

  Future<void> _look(String account) async {
    final unfinished = _setup?.account == account ? _setup?.script : null;
    final place = await _installer.look(account, unfinished: unfinished);
    if (place.isOurs && place.script != unfinished) {
      _question({'kind': 'existing', 'name': place.script}, place);
    } else {
      await _install(place);
    }
  }

  Future<void> _install(CloudflarePlace place) async {
    _doing = 'Making the server…';
    final installer = _installer;
    // the server gives its keys only for this
    final secret = _setupSecret = DrimeOAuth.random(32);
    _newKeys = null;
    await _keepSecrets();
    final setup = _setup = _Setup(
      account: place.account,
      script: place.script,
      base: await installer.addressOf(place),
      id: Cloudflare.letters(16),
      step: 'cloudflare',
    );
    await _save();
    await installer.upload(place, setupId: setup.id, secret: secret);
    _setup = setup.at('address');
    await _save();
    final wasPasted = _access?.isPasted ?? false;
    await _release();
    await _reach();
    if (wasPasted) {
      _said = 'You can delete the Cloudflare token now, under My Profile, API Tokens.';
    }
  }

  /// Seconds between the questions, together about ten minutes
  static final _pauses = [3, 3, 4, 5, 5, ...List.filled(10, 8), ...List.filled(11, 12), ...List.filled(18, 20)];

  /// A new address reaches Cloudflare's places one after the other: the next question can land where nobody knows it yet.
  static const _lagging = [3, 4, 5, 8, 8, 12, 12, 15, 15, 20, 20];
  static const _notYet = AgentFailure(
    'The server is uploaded, but its address does not answer yet. A new address can take a while, sometimes longer than '
    'ten minutes. Come back later and tap Continue; nothing is lost.',
    kind: AgentFailureKind.busy,
  );

  /// Until this very upload answers, not the version before it
  Future<void> _ready(AgentWorker worker, String setupId) async {
    // first the pause: an address asked for too early may be remembered as missing
    for (final seconds in _pauses) {
      await pause(Duration(seconds: seconds));
      if (_isClosed) {
        throw _notYet;
      }
      try {
        if ((await worker.info()).setupId == setupId) {
          return;
        }
      } on AgentFailure {
        continue;
      }
    }
    throw _notYet;
  }

  /// Waits for the address, then swaps the setup secret for the server's keys.
  Future<void> _reach() async {
    final setup = _setup;
    if (setup == null || setup.step != 'address') {
      return;
    }
    final secret = _setupSecret;
    if (secret == null) {
      _setup = setup.at('cloudflare');
      throw const AgentFailure('The set-up has to start again; nothing is lost.');
    }
    _doing = 'Waiting for the server… A new address can take a few minutes. You can keep using the app.';
    final worker = AgentWorker(setup.base, send);
    await _ready(worker, setup.id);
    // The part that checks the secret can be a moment behind the address. The server allows five tries in ten minutes.
    final again = [6, 15];
    final late = [..._lagging];
    AgentKeys? keys;
    while (keys == null) {
      try {
        keys = await worker.setUp(secret);
      } on AgentFailure catch (failure) {
        final rest = switch (failure) {
          AgentFailure(kind: AgentFailureKind.unheard) => late,
          AgentFailure(code: 'wrong_secret' || 'no_setup_secret') => again,
          _ => const <int>[],
        };
        if (rest.isEmpty) {
          throw failure.kind == AgentFailureKind.unheard ? _notYet : failure;
        }
        await pause(Duration(seconds: rest.removeAt(0)));
      }
    }
    await _hasKeys(setup, keys);
  }

  Future<void> _hasKeys(_Setup setup, AgentKeys keys) async {
    _newKeys = keys;
    _setupSecret = null;
    await _keepSecrets();
    _setup = setup.at('drime');
    await _save();
  }

  Future<void> _byHand(Uri base, String secret) async {
    final worker = AgentWorker(base, send);
    await worker.info();
    final setup = _Setup(account: null, script: '', base: base, id: '', step: 'drime');
    await _hasKeys(setup, await worker.setUp(secret));
  }

  /// The person's "Allow" at Drime for their own server. Only the server ever redeems it, so its tokens are never here.
  Future<Uri> _allow() async {
    if (_doing != null) {
      throw const DrimeException(409, 'Something else is still going on. Please wait a moment.');
    }
    await _loopback?.close();
    final loopback = _loopback = await _Loopback.open(const [0]);
    final verifier = DrimeOAuth.random(48);
    _work('Waiting for Drime…', () async {
      final code = await loopback.code(
        refused:
            'Drime did not allow the server in. If you did not decline it yourself, use a Drime token instead: Drime limits '
            'how many people can use this before it has reviewed it.',
      );
      final consent = {
        'code': code,
        'code_verifier': verifier,
        'redirect_uri': loopback.redirect,
        'client_id': drimeClient,
      };
      _doing = 'Connecting…';
      final hadToken = _link?.hasSignIn == false;
      await _attach((worker, keys, folder) => worker.connect(keys, folder, consent: consent), true);
      if (hadToken) {
        _said =
            'The server now has its own access. You can delete the token you made for it in Drime under Settings, '
            'Developers.';
      }
    });
    // what lets the server write; reading comes with it
    return DrimeOAuth.authorize(
      site: api.site,
      redirect: loopback.redirect,
      state: loopback.state,
      challenge: DrimeOAuth.challenge(verifier),
      scopes: const ['files.write'],
      client: drimeClient,
    );
  }

  /// Gives the server the folder and its way into Drime: the last step of a set-up, or again for a connected one.
  Future<void> _attach(
    Future<void> Function(AgentWorker worker, AgentKeys keys, int folder) connect,
    bool hasSignIn,
  ) async {
    final (setup, link) = (_setup, _link);
    final isNew = setup?.step == 'drime';
    final keys = isNew ? _newKeys : _keys;
    final base = isNew ? setup!.base : link?.base;
    if (keys == null || base == null) {
      _setup = setup?.at('cloudflare');
      throw const AgentFailure('The server’s keys are not on this phone. Make it again; nothing is lost.');
    }
    // a connection keeps the folder it was made with
    final folder = !isNew && link != null ? await api.entry(link.folder) : await host.folder();
    final drive = AgentDrive(api, folder, directory);
    await drive.prepare();
    final worker = AgentWorker(base, send);
    // What follows works once, so the address of a server that is only minutes old is asked first.
    for (final seconds in const [2, 3, 5, 8, 12]) {
      try {
        await worker.info();
        break;
      } on AgentFailure catch (failure) {
        if (failure.kind != AgentFailureKind.unheard) {
          rethrow;
        }
        await pause(Duration(seconds: seconds));
      }
    }
    await connect(worker, keys, folder.id);
    if (isNew) {
      // set up here: this phone writes the list, whoever did before
      final mine = _ownWriter(isFromNow: true);
      await drive.writeWriter(mine);
      _noteWriter(mine);
    }
    _keys = keys;
    if (isNew) {
      _newKeys = null;
      _setup = null;
      _fingerprint = null;
      _lastExport = null;
    }
    await _keepSecrets();
    _link = _Link(base, folder.id, isNew ? setup!.account : link!.account, hasSignIn: hasSignIn);
    _isSignedOut = false;
    _isTakenOver = false;
    _renewed = now();
    await _save();
    _start();
    _soon(isDue: true);
  }

  /// Updates or removes the connected server.
  Future<void> _existing(_Purpose purpose) async {
    final link = _link;
    final account = link?.account;
    if (link == null || account == null) {
      return;
    }
    final installer = _installer;
    final place = await installer.find(link.base, account);
    if (place != null && !await _isStillOurs(link)) {
      throw const AgentFailure(
        'Another phone uses this server now, so nothing was changed. Disconnect here, or set it up again to take it back.',
      );
    }
    if (place == null) {
      if (purpose == _Purpose.update) {
        throw const AgentFailure(
          'The server is no longer in your Cloudflare account. Remove it here, then set it up again.',
        );
      }
      _said = await _disconnect(isServerGone: true);
    } else if (purpose == _Purpose.remove) {
      _question({'kind': 'remove', 'name': place.script}, place);
    } else {
      _doing = 'Updating the server…';
      final id = Cloudflare.letters(16);
      await installer.upload(place, setupId: id);
      await _release();
      try {
        await _ready(AgentWorker(link.base, send), id);
        _said = 'The server is up to date. Your assistants stay connected.';
      } on AgentFailure {
        _said = 'The new version is uploaded. It can take a few minutes until the server uses it.';
      }
    }
  }

  Future<void> _remove(CloudflarePlace place) async {
    final installer = _installer;
    bool? revoked;
    if ((_link, _keys) case (final link?, final keys?) when link.hasSignIn) {
      // while it is still there it ends its own sign-in at Drime
      try {
        revoked = await AgentWorker(link.base, send).disconnect(keys);
      } on AgentFailure {
        revoked = null;
      }
    }
    await installer.api.delete(place.account, place.script);
    _said = await _disconnect(isServerGone: true, revoked: revoked);
  }

  Future<void> _rotate() async {
    if ((_link, _keys) case (final link?, final keys?)) {
      _keys = await _told(() => AgentWorker(link.base, send).rotate(keys));
      await _keepSecrets();
    }
  }

  static Future<T> _told<T>(Future<T> Function() ask) async {
    try {
      return await ask();
    } on AgentFailure catch (failure) {
      throw DrimeException(502, failure.message);
    }
  }

  /// When an assistant last asked, whether the server's code is older than this app's, and whether it can be allowed at Drime
  Future<Map<String, Object?>> _lookAtServer() async {
    final link = _link;
    final base = link?.base ?? (_setup?.step == 'drime' ? _setup!.base : null);
    if (base == null) {
      return const {};
    }
    final worker = AgentWorker(base, send);
    try {
      final info = await worker.info();
      DateTime? used;
      if ((link, _keys) case (final link?, final keys?) when !_isTakenOver) {
        try {
          final status = await worker.status(keys);
          used = status.lastUsed;
          await _note(link, isSignedOut: status.isSignedOut);
        } on AgentFailure catch (failure) {
          if (!await _noteRefusal(link, keys, failure)) {
            rethrow;
          }
        }
        await _lookAtWriter(link);
      }
      return {
        'canAllow': info.hasSignIn,
        'hasUpdate': link?.account != null && info.build != null && code != null && info.build != code!.build,
        'lastUsed': used?.toUtc().toIso8601String(),
      };
    } on AgentFailure catch (failure) {
      return {'problem': failure.message};
    }
  }

  /// Whether [failure] says that the key this phone [asked] with is worth nothing now
  Future<bool> _noteRefusal(_Link link, AgentKeys asked, AgentFailure failure) async {
    if (failure.code != 'wrong_key') {
      return false;
    }
    // a key replaced meanwhile says nothing about the one held now
    if (_link == link && _keys == asked && !_isTakenOver) {
      _isTakenOver = true;
      _linksEnd = null;
      await _standDown();
    }
    return true;
  }

  /// true: the server takes this phone's key. false: it refuses it ([_isTakenOver]), or it could not be asked.
  Future<bool> _takesKey(_Link link, AgentKeys keys) async {
    try {
      await _note(link, isSignedOut: (await AgentWorker(link.base, send).status(keys)).isSignedOut);
      return true;
    } on AgentFailure catch (failure) {
      await _noteRefusal(link, keys, failure);
      return false;
    }
  }

  /// false: the server is another phone's now. One that can't be asked is taken to be this phone's.
  Future<bool> _isStillOurs(_Link link) async {
    final keys = _keys;
    if (!_isTakenOver && keys != null) {
      await _takesKey(link, keys);
    }
    return !_isTakenOver;
  }

  Future<void> _note(_Link asked, {required bool isSignedOut}) async {
    if (_link == asked && _isSignedOut != isSignedOut) {
      _isSignedOut = isSignedOut;
      await _save();
    }
  }

  /// Ends the connection, and moves what was written for assistants to Drime's trash. Returns what is left to do.
  Future<String?> _disconnect({bool isServerGone = false, bool? revoked}) async {
    final link = _link;
    if (link == null) {
      return null;
    }
    _link = null;
    await _syncing;
    final said = <String>[if (isServerGone) 'The server is removed.'];
    var isEnded = revoked;
    var isTold = true;
    if (!isServerGone && _isTakenOver) {
      // the server and its list may be another phone's: both stay
      await _forgetLink();
      return _forgotten;
    }
    if (!isServerGone && _keys != null) {
      try {
        isEnded = await AgentWorker(link.base, send).disconnect(_keys!);
      } on AgentFailure catch (failure) {
        if (failure.code == 'wrong_key') {
          // another phone's server and list by now
          await _forgetLink();
          return _forgotten;
        }
        isTold = false;
        said.add(
          link.hasSignIn
              ? 'The server could not be reached and still has its access. End it in Drime under Settings, Devices & apps.'
              : 'The server could not be reached and still has its token. Delete the token in Drime under Settings, Developers.',
        );
      }
    }
    try {
      await AgentDrive(api, await api.entry(link.folder), directory).clear();
    } on DrimeException {
      said.add('The list in Drime could not be removed. Delete the folder “$folderName” there.');
    }
    if (isTold && !link.hasSignIn) {
      said.add('Now delete the token you made for this server in Drime under Settings, Developers.');
    } else if (isTold && isEnded != true) {
      said.add('If Drime still lists the server under Settings, Devices & apps, disconnect it there.');
    }
    await _forgetLink();
    return said.isEmpty ? null : said.join(' ');
  }

  /// Another one than the iPhone app's, so that the two never tidy up each other's lists
  static const folderName = 'AI Assistants (Android)';

  Future<void> _forgetLink() async {
    _polling?.cancel();
    _polling = null;
    _waiting?.cancel();
    _link = null;
    _keys = null;
    _fingerprint = null;
    _lastExport = null;
    _renewed = null;
    _linksEnd = null;
    _isDue = false;
    _isUrgent = false;
    _isSignedOut = false;
    _isTakenOver = false;
    _writer = null;
    _isWriterNewer = false;
    _exported = null;
    await _keepSecrets();
    if (_exportedFile.existsSync()) {
      await _exportedFile.delete();
    }
    await _save();
  }

  /// This phone is signed out of Drime: every way in is closed.
  Future<void> signedOut() async {
    if (_link == null && _setup == null && !_file.existsSync()) {
      return;
    }
    // a server other phones use stays theirs
    if ((_link, _keys) case (final link?, final keys?) when !_isTakenOver && !_isShared) {
      try {
        await AgentWorker(link.base, send).disconnect(keys).timeout(const Duration(seconds: 10));
      } on Exception {
        // the page in Drime ends it as well
      }
    }
    _setup = null;
    _newKeys = null;
    _setupSecret = null;
    _sharing = const AgentSharing();
    _state = AgentState()..generation = _state.generation;
    _said = null;
    _ask = null;
    await _forgetLink();
    if (_file.existsSync()) {
      await _file.delete();
    }
  }

  // Several phones (section 8b of the contract)

  AgentWriter _ownWriter({bool isFromNow = false, bool isShared = false}) {
    final (:id, :name) = host.phone;
    return AgentWriter(
      writer: id,
      name: name,
      platform: 'android',
      since: isFromNow ? now().millisecondsSinceEpoch ~/ 1000 : null,
      isShared: isShared,
    );
  }

  void _noteWriter(AgentWriterFile file) {
    _isWriterNewer = file is NewerWriterFile;
    switch (file) {
      case NoWriterFile():
        _writer = null;
      case AgentWriter():
        _writer = file;
      case UnreadableWriterFile():
        _writer = const AgentWriter();
      case NewerWriterFile():
        break;
    }
  }

  Future<void> _lookAtWriter(_Link link) async {
    try {
      final found = await AgentDrive(api, await api.entry(link.folder), directory).writer();
      if (_link == link) {
        _noteWriter(found.file);
        await _save();
      }
    } on DrimeException {
      // the next round says what is wrong
    } on IOException {
      // same
    }
  }

  /// This phone does not write the list (any longer): nothing it wrote counts, and what waited for an answer is withdrawn.
  Future<void> _standDown() async {
    await _exclusive(_applier.withdrawAll);
    _fingerprint = null;
    _lastExport = null;
    _isDue = false;
    _isUrgent = false;
    _exported = null;
    if (_exportedFile.existsSync()) {
      await _exportedFile.delete();
    }
    await _save();
  }

  /// Whether this phone is to write the list and take the changes now. null: it is not. Else: how to ask again before
  /// anything is replaced.
  Future<AgentHolds?> _myTurn(AgentDrive drive, _Link link) async {
    final keys = _keys;
    if (keys == null) {
      return null;
    }
    final isTaken = await _takesKey(link, keys);
    if (_isTakenOver) {
      return null;
    }
    final found = await drive.writer();
    var entry = found.entry;
    _noteWriter(found.file);
    switch (AgentTurn.of(found.file, host.phone.id)) {
      case AgentTurn.mine:
        break;
      case AgentTurn.claim:
        // only with a key the server takes: else another phone may have made the server its own
        if (!isTaken) {
          return null;
        }
        final mine = _ownWriter();
        entry = await drive.writeWriter(mine);
        _noteWriter(mine);
      case AgentTurn.another:
        // a file that cannot be read stops the writing, but says nothing about another phone
        if (found.file is AgentWriter) {
          await _standDown();
        }
        return null;
      case AgentTurn.outdated:
        return null;
    }
    final seen = entry;
    return () async => await drive.writerEntry() == seen;
  }

  /// Runs [work] where a round of the sync would run, so that none starts on a folder that is half changed.
  Future<T> _betweenRounds<T>(Future<T> Function() work) async {
    while (_syncing != null) {
      await _syncing;
    }
    final job = work();
    _syncing = job.then((_) {}, onError: (_) {});
    try {
      return await job;
    } finally {
      _syncing = null;
    }
  }

  /// The code for another phone. The file that names the writer is there before the code is.
  Future<String> _joinCode() async {
    final (link, keys) = (_link, _keys);
    if (link == null || keys == null) {
      throw const AgentFailure('Connect the server first.');
    }
    await _betweenRounds(() async => _myTurn(AgentDrive(api, await api.entry(link.folder), directory), link));
    await _save();
    if (_isTakenOver || _writer == null) {
      throw const AgentFailure(_unreachable);
    }
    return AgentJoinCode(
      url: keys.url,
      access: keys.access,
      manage: keys.manage,
      folder: link.folder,
      account: link.account,
    ).text;
  }

  /// Takes the connection another phone made, with its code. The server keeps it as it is, and assistants go on seeing
  /// that phone's library.
  Future<void> _join(AgentJoinCode code) async {
    final worker = AgentWorker(code.base, send);
    await worker.info();
    final ({bool isConnected, bool hasSignIn, bool isSignedOut, DateTime? lastUsed}) status;
    try {
      status = await worker.status(code.keys);
    } on AgentFailure catch (failure) {
      if (failure.code != 'wrong_key') {
        rethrow;
      }
      throw const AgentFailure('This code no longer works. Show a new one on the other phone.');
    }
    if (!status.isConnected) {
      throw const AgentFailure('This server has no access to Drime. Allow it again on the other phone.');
    }
    const elsewhere = AgentFailure(
      'This code is for another Drime account, or the list there is gone. Use the same Drime account on both phones.',
    );
    final DrimeEntry folder;
    try {
      folder = await api.entry(code.folder);
    } on DrimeException catch (error) {
      if (error.status != 403 && error.status != 404) {
        rethrow;
      }
      throw elsewhere;
    }
    final drive = AgentDrive(api, folder, directory);
    if (!await drive.isOwn()) {
      throw elsewhere;
    }
    final file = switch ((await drive.writer()).file) {
      NewerWriterFile() => throw const AgentFailure(_newer),
      final AgentWriter writer => writer.shared(),
      _ => throw const AgentFailure('Show a new code on the other phone.'),
    };
    await drive.writeWriter(file);

    await _betweenRounds(() async {
      if (_link != null) {
        await _forgetLink();
      }
      // whatever was begun the other way
      _setup = null;
      _newKeys = null;
      _setupSecret = null;
      _keys = code.keys;
      await _keepSecrets();
      _noteWriter(file);
      _link = _Link(code.base, folder.id, code.account, hasSignIn: status.hasSignIn);
      _isSignedOut = status.isSignedOut;
      _renewed = now();
      await _save();
    });
    _start();
  }

  /// The owner's word: from now on assistants see this phone's library.
  Future<void> _takeOver() async {
    final (link, keys) = (_link, _keys);
    if (link == null || keys == null) {
      return;
    }
    await _betweenRounds(() async {
      if (!await _takesKey(link, keys)) {
        throw AgentFailure(_isTakenOver ? 'This phone is no longer connected to the server.' : _unreachable);
      }
      final drive = AgentDrive(api, await api.entry(link.folder), directory);
      if ((await drive.writer()).file is NewerWriterFile) {
        throw const AgentFailure(_newer);
      }
      final mine = _ownWriter(isFromNow: true, isShared: true);
      await drive.writeWriter(mine);
      _noteWriter(mine);
      _fingerprint = null;
      _state.isUnsent = true;
      await _save();
    });
    _soon(isDue: true, isUrgent: true);
  }

  /// Removes the server from this phone only: it keeps its connection, and the other phones their assistants. Returns
  /// what to say.
  Future<String?> _leave() async {
    final link = _link;
    if (link == null) {
      return null;
    }
    return _betweenRounds(() async {
      String? problem;
      if (!_isTakenOver) {
        try {
          final drive = AgentDrive(api, await api.entry(link.folder), directory);
          if ((await drive.writer()).file case AgentWriter(:final writer) when writer == host.phone.id) {
            // nobody's now, and said first: another phone takes over when its owner asks
            await drive.writeWriter(const AgentWriter(isShared: true));
            await drive.removeList();
          }
        } on Exception {
          problem =
              'This phone’s list is still in Drime. On the other phone, choose “Use this phone’s library” to replace it.';
        }
      }
      await _exclusive(_applier.withdrawAll);
      await _forgetLink();
      return [_forgotten, ?problem].join(' ');
    });
  }

  // Going back and forth with Drime

  void _start() {
    if (_link != null && !_isClosed) {
      _polling ??= Timer.periodic(_poll, (_) => unawaited(sync()));
      _soon();
    }
  }

  void _soon({bool isDue = false, bool isUrgent = false}) {
    if (_link == null || _isClosed) {
      return;
    }
    _isDue |= isDue || isUrgent;
    _isUrgent |= isUrgent;
    _waiting?.cancel();
    _waiting = Timer(const Duration(seconds: 8), () => unawaited(sync()));
  }

  /// The library changed. Something that is no longer shown must leave the list at once.
  void libraryChanged() {
    if (_link != null && !_isClosed) {
      unawaited(_checkGone());
    }
  }

  Future<void> _checkGone() async {
    var exported = _exported;
    if (exported == null) {
      try {
        exported = (jsonDecode(await _exportedFile.readAsString()) as List).cast<String>().toSet();
      } on FileSystemException {
        exported = {};
      } on FormatException {
        exported = {};
      }
      _exported = exported;
    }
    final visible = host.visible;
    // an empty library is one that was not read yet
    if (visible.isEmpty || visible.containsAll(exported)) {
      return;
    }
    // counted once, until the next list is written
    _exported = const {};
    if (_sharing.originals) {
      _endLinks();
    }
    _soon(isUrgent: true);
    await _save();
  }

  void _endLinks() {
    if (_link != null) {
      _linksEnd = now();
      unawaited(_endServerLinks());
    }
  }

  /// Tried again with every round, until the links would have run out anyway
  Future<void> _endServerLinks() async {
    final since = _linksEnd;
    if ((_link, _keys) case (final link?, final keys?) when since != null) {
      if (now().difference(since) < _linkLife) {
        try {
          await AgentWorker(link.base, send).endLinks(keys);
        } on AgentFailure {
          return;
        }
      }
      if (_linksEnd == since) {
        _linksEnd = null;
      }
    }
  }

  Future<void> sync() => _syncing ??= _sync().whenComplete(() => _syncing = null);

  /// From the work in the background, and when the app is left: takes what assistants changed, and waits for that. A list
  /// that is not fresh is written anew when the app is left, if it says something else by now. Nothing with battery saver
  /// on.
  Future<void> _wake({required bool isLeaving}) async {
    if (_link == null || await isSaving()) {
      return;
    }
    final age = _lastExport == null ? _every : now().difference(_lastExport!);
    if (isLeaving && age >= _staleOnLeaving) {
      _isDue = true;
    }
    await sync();
  }

  Future<void> _sync() async {
    final link = _link;
    if (link == null || _isTakenOver || host.visible.isEmpty) {
      return;
    }
    unawaited(_keepSignIn(link));
    try {
      final drive = AgentDrive(api, await api.entry(link.folder), directory);
      await _endServerLinks();
      // one phone at a time: the others read no changes and write nothing
      if (await _myTurn(drive, link) case final holds?) {
        await _round(link, drive, holds);
      }
      _syncProblem = null;
    } on AgentTurnLost {
      // another phone took over in the middle: the next round stands down
      _soon();
    } on DrimeException catch (error) {
      _syncProblem = error.message;
    } on IOException {
      _syncProblem = 'Drime could not be reached.';
    }
    await _save();
    if (_link == link) {
      await _checkGone();
    }
  }

  /// Takes the changes, says what became of them and brings the list up to date
  Future<void> _round(_Link link, AgentDrive drive, AgentHolds holds) async {
    final finished = await _takeChanges(drive);
    if (_state.isUnsent) {
      _state.isUnsent = false;
      try {
        await drive.writeResults(_state.results(now()));
      } catch (_) {
        _state.isUnsent = true;
        rethrow;
      }
    }
    final age = _lastExport == null ? _every : now().difference(_lastExport!);
    final (isUrgent, isDue) = (_isUrgent, _isDue);
    final isAllowed = await mayUseNetwork();
    // an assistant at work makes many small changes: the list follows every few minutes, not after each. What must no
    // longer be named leaves the list on any network.
    final isWanted = isDue && age >= const Duration(minutes: 2) || age >= _every;
    if (_link == link && (isUrgent || isAllowed && isWanted)) {
      _isDue = false;
      _isUrgent = false;
      try {
        await _export(drive, holds, withPictures: isAllowed, isUrgent: isUrgent);
      } catch (_) {
        _isDue |= isDue;
        _isUrgent |= isUrgent;
        rethrow;
      }
    }
    await drive.remove(finished);
  }

  /// Applies what waits in Drime. Returns the files that are finished.
  Future<List<DrimeEntry>> _takeChanges(AgentDrive drive) async {
    final finished = <DrimeEntry>[];
    final fresh = <(DrimeEntry, AgentChange)>[];
    for (final entry in await drive.changes()) {
      final id = AgentChange.idOf(entry.name);
      if (id != null && _state.isDone(id)) {
        finished.add(entry);
        continue;
      }
      // a queue nobody cleared: the rest in the next round
      if (fresh.length >= 500) {
        break;
      }
      try {
        final change = await drive.read(entry);
        if (_writer?.outdates(change.base) ?? false) {
          await _applier.refuse(change, 'The list now comes from another phone. Ask again.', now());
          finished.add(entry);
        } else if (_sharing.changes) {
          fresh.add((entry, change));
        } else {
          await _applier.refuse(change, 'Changes are switched off in the app.', now());
          finished.add(entry);
        }
      } on AgentRejected catch (rejected) {
        await _applier.reject(rejected, now());
        finished.add(entry);
      }
    }
    if (fresh.isNotEmpty) {
      await _exclusive(() => _applier.apply([for (final (_, change) in fresh) change], now()));
      _isDue = true;
    }
    return [
      ...finished,
      for (final (entry, change) in fresh)
        if (_state.isDone(change.id)) entry,
    ];
  }

  Future<void> _export(AgentDrive drive, AgentHolds holds, {required bool withPictures, required bool isUrgent}) async {
    // Taken before reading: whatever is applied from now on gets a higher number, so no list claims to have it.
    final seconds = now().millisecondsSinceEpoch ~/ 1000;
    final generation = _state.generation = seconds > _state.generation ? seconds : _state.generation + 1;
    await _save();
    final catalog = await host.catalog(_sharing, _state.personIds);
    if (catalog == null) {
      _isDue = true;
      return;
    }
    // From here on these may be in Drime. Noted first, so that an export that breaks off is not forgotten.
    final exported = _exported = {for (final row in catalog.rows) row.id};
    await _exportedFile.writeAsString(jsonEncode(exported.toList()), flush: true);
    final (:print, :isComplete) = await drive.export(
      catalog,
      isUrgent: isUrgent,
      generation: generation,
      now: now(),
      app: app,
      last: _fingerprint,
      picture: withPictures ? host.picture : null,
      holds: holds,
    );
    _fingerprint = print;
    _lastExport = now();
    // what is missing is tried again with one of the next rounds
    _isDue |= !isComplete;
  }

  /// An unused sign-in of the server ends after 90 days: once a day it gets to look after it.
  Future<void> _keepSignIn(_Link link) async {
    final keys = _keys;
    final last = _renewed;
    if (!link.hasSignIn || _isSignedOut || keys == null) {
      return;
    }
    if (last != null && now().difference(last).abs() < const Duration(days: 1)) {
      return;
    }
    _renewed = now();
    try {
      await _note(link, isSignedOut: (await AgentWorker(link.base, send).renew(keys)).isSignedOut);
    } on AgentFailure catch (failure) {
      await _noteRefusal(link, keys, failure);
    }
  }
}

/// Hears the answer of a sign-in page that is open in the browser
class _Loopback {
  final HttpServer _server;
  final state = DrimeOAuth.random();
  final _answer = Completer<({String? code, String? error})>();

  _Loopback._(this._server);

  String get redirect => DrimeOAuth.redirect(_server.port);

  static Future<_Loopback> open(List<int> ports) async {
    for (final port in ports) {
      try {
        final loopback = _Loopback._(await HttpServer.bind(InternetAddress.loopbackIPv4, port));
        loopback._server.listen((request) => unawaited(loopback._serve(request)));
        return loopback;
      } on SocketException {
        continue;
      }
    }
    throw const DrimeException(409, 'Another app is in the way of the sign-in. Use a token instead.');
  }

  Future<void> _serve(HttpRequest request) async {
    final query = request.uri.queryParametersAll;
    final said = query['state'];
    final isRight =
        request.method == 'GET' &&
        request.uri.path == DrimeOAuth.callbackPath &&
        said != null &&
        said.length == 1 &&
        DrimeOAuth.same(said.single, state);
    final code = query['code']?.firstOrNull;
    final error = query['error']?.firstOrNull;
    if (isRight && !_answer.isCompleted && (error != null || code != null && code.isNotEmpty)) {
      _answer.complete((code: code, error: error));
    }
    final response = request.response
      ..statusCode = isRight ? HttpStatus.found : HttpStatus.badRequest
      ..headers.set(HttpHeaders.contentTypeHeader, 'text/plain; charset=utf-8')
      ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
      ..headers.set('Referrer-Policy', 'no-referrer');
    if (isRight) {
      response.headers.set(HttpHeaders.locationHeader, DrimeOAuth.doneUrl);
    }
    response.write(isRight ? 'Done. Return to the app.' : 'This answer does not belong to this sign-in.');
    await response.close();
  }

  Future<String> code({required String refused}) async {
    try {
      final answer = await _answer.future.timeout(
        const Duration(minutes: 10),
        onTimeout: () => throw const AgentFailure('The sign-in took too long. Please try again.'),
      );
      if (answer.error == AgentCenter._cancelledText) {
        throw const AgentFailure(AgentCenter._cancelledText);
      }
      return answer.error == null ? answer.code! : throw AgentFailure(refused, kind: AgentFailureKind.refused);
    } finally {
      // after the browser has its answer
      Timer(const Duration(seconds: 2), () => unawaited(close()));
    }
  }

  void cancel() {
    if (!_answer.isCompleted) {
      _answer.complete((code: null, error: AgentCenter._cancelledText));
    }
  }

  Future<void> close() async {
    cancel();
    await _server.close(force: true);
  }
}
