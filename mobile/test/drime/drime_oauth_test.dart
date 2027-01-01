import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_oauth.dart';

import 'memory_store.dart';

void main() {
  final now = DateTime.utc(2026, 12, 26, 12);

  DrimeTokens tokens({String access = 'a1', Duration left = const Duration(hours: 1)}) =>
      DrimeTokens(access: access, refresh: 'r1', expires: now.add(left), scope: 'files.write folders.write');

  String reply(String access, String refresh) =>
      jsonEncode({'access_token': access, 'refresh_token': refresh, 'expires_in': 3600});

  test('the PKCE challenge is the one of RFC 7636', () {
    expect(
      DrimeOAuth.challenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
      'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
    );
  });

  test('a write scope brings its read scope', () {
    expect(DrimeOAuth.missing(['files.read', 'folders.write'], 'files.write'), ['folders.write']);
  });

  test('asks for all Drime scopes upfront and falls back on invalid_scope', () {
    expect(DrimeOAuth.scopes, ['files.write', 'folders.write', 'sharing.write', 'analytics.read', 'workspaces.read']);
    final attempts = DrimeOAuth.attempts;
    expect(attempts.first, DrimeOAuth.scopes);
    expect(attempts.last, DrimeOAuth.needed);
    for (final attempt in attempts) {
      expect(DrimeOAuth.missing(DrimeOAuth.needed, attempt.join(' ')), isEmpty);
    }
    final all = DrimeTokens(
      access: 'a',
      refresh: 'r',
      expires: DateTime.utc(2030),
      scope: 'files.write folders.write sharing.write analytics.read workspaces.read',
    );
    expect(all.mayReadUsage, isTrue);
    expect(all.mayShare, isTrue);
    expect(tokens().mayReadUsage, isFalse);
    expect(tokens().mayShare, isFalse);
  });

  test('ten callers at once cause one renewal, stored before it is used', () async {
    final store = MemoryStore(tokens(left: const Duration(minutes: 1)));
    var asked = 0;
    final answer = Completer<void>();
    final keeper = DrimeTokenKeeper(store, (fields) async {
      asked++;
      expect(fields['refresh_token'], 'r1');
      await answer.future;
      return (200, reply('a2', 'r2'));
    }, now: () => now);

    final all = Future.wait([
      for (var i = 0; i < 10; i++) keeper.valid().then((token) => (token, store.tokens?.access)),
    ]);
    await Future<void>.delayed(Duration.zero);
    answer.complete();
    expect((await all).toSet(), {('a2', 'a2')});
    expect(asked, 1);
    expect(store.tokens?.refresh, 'r2');
  });

  test('a caller with an old token gets the present one without another renewal', () async {
    var asked = 0;
    final keeper = DrimeTokenKeeper(MemoryStore(tokens(access: 'a2')), (_) async {
      asked++;
      return (200, reply('a3', 'r3'));
    }, now: () => now);
    expect(await keeper.after('a1'), 'a2');
    expect(asked, 0);
    expect(await keeper.after('a2'), 'a3');
    expect(asked, 1);
  });

  test('without a connection a valid token is still used', () async {
    final keeper = DrimeTokenKeeper(
      MemoryStore(tokens(left: const Duration(minutes: 2))),
      (_) async => throw TimeoutException('offline'),
      now: () => now,
    );
    expect(await keeper.valid(), 'a1');
  });

  test('a page of a proxy does not end the sign-in, invalid_grant does', () async {
    final store = MemoryStore(tokens(left: Duration.zero));
    var answer = (403, '<html>');
    final keeper = DrimeTokenKeeper(store, (_) async => answer, now: () => now);
    await expectLater(
      keeper.valid(),
      throwsA(isA<DrimeSignInException>().having((e) => e.failure, 'failure', DrimeSignInFailure.temporary)),
    );
    expect(store.tokens?.ended, false);
    answer = (400, '{"error":"invalid_grant"}');
    await expectLater(
      keeper.valid(),
      throwsA(isA<DrimeSignInException>().having((e) => e.failure, 'failure', DrimeSignInFailure.ended)),
    );
    expect(store.tokens?.ended, true);
  });

  test('a renewal that returns after signing out stores nothing', () async {
    final store = MemoryStore(tokens(left: Duration.zero));
    final answer = Completer<void>();
    final keeper = DrimeTokenKeeper(store, (_) async {
      await answer.future;
      return (200, reply('a2', 'r2'));
    }, now: () => now);
    final waiting = expectLater(keeper.valid(), throwsA(isA<DrimeSignInException>()));
    await Future<void>.delayed(Duration.zero);
    await keeper.replace(null);
    answer.complete();
    await waiting;
    expect(store.tokens, null);
  });

  test('whose library it is decides what a sign-in may do', () {
    DrimeOwner owner(int? known, {bool hasLibrary = true}) =>
        DrimeOAuth.owner(known: known, account: 7, hasLibrary: hasLibrary);
    expect(owner(7), DrimeOwner.same);
    expect(owner(7, hasLibrary: false), DrimeOwner.same);
    expect(owner(8), DrimeOwner.other);
    expect(owner(8, hasLibrary: false), DrimeOwner.other);
    expect(owner(null, hasLibrary: false), DrimeOwner.first);
    expect(owner(null), DrimeOwner.unknown);
    expect(owner(0), DrimeOwner.unknown);
  });

  test('tokens that come after signing out are ended, those after a new sign-in are not touched', () async {
    for (final next in [null, tokens(access: 'b1')]) {
      final store = MemoryStore(tokens(left: Duration.zero));
      final answer = Completer<void>();
      final orphans = <String>[];
      final keeper = DrimeTokenKeeper(store, (_) async {
        await answer.future;
        return (200, reply('a2', 'r2'));
      }, now: () => now)..orphaned = (tokens) => orphans.add(tokens.access);
      final waiting = expectLater(keeper.valid(), throwsA(isA<DrimeSignInException>()));
      await Future<void>.delayed(Duration.zero);
      await keeper.replace(next);
      answer.complete();
      await waiting;
      expect(store.tokens?.access, next?.access);
      expect(orphans, next == null ? ['a2'] : isEmpty);
    }
  });

  test('an ended sign-in is told, a page of a proxy is not', () async {
    var told = 0;
    var answer = (403, '<html>');
    final keeper = DrimeTokenKeeper(MemoryStore(tokens(left: Duration.zero)), (_) async => answer, now: () => now)
      ..ended = () => told++;
    await expectLater(keeper.valid(), throwsA(isA<DrimeSignInException>()));
    expect(told, 0);
    answer = (400, '{"error":"invalid_grant"}');
    await expectLater(keeper.valid(), throwsA(isA<DrimeSignInException>()));
    expect(told, 1);
  });

  test('after Drime refused the app it is not asked again for an hour', () async {
    var time = now;
    var asked = 0;
    var told = 0;
    final keeper = DrimeTokenKeeper(MemoryStore(tokens(left: const Duration(minutes: 2))), (_) async {
      asked++;
      return (401, '{"error":"invalid_client"}');
    }, now: () => time)..refused = () => told++;
    final refused = throwsA(isA<DrimeSignInException>().having((e) => e.failure, 'failure', DrimeSignInFailure.client));

    // the token there is goes on being used as long as it lasts
    expect(await keeper.valid(), 'a1');
    expect(await keeper.valid(), 'a1');
    expect((asked, told), (1, 1));
    expect(await keeper.needsSignIn(), isFalse);

    time = now.add(const Duration(minutes: 3));
    await expectLater(keeper.valid(), refused);
    expect(asked, 1);
    expect(await keeper.needsSignIn(), isTrue);

    time = now.add(const Duration(minutes: 61));
    await expectLater(keeper.valid(), refused);
    expect(asked, 2);

    // a new sign-in ends the wait
    await keeper.replace(tokens(access: 'b1', left: Duration.zero));
    await expectLater(keeper.valid(), refused);
    expect(asked, 3);
  });

  test('a renewal whose answer stops in the middle ends, and the next call renews again', () async {
    final drime = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => drime.close(force: true));
    var asked = 0;
    drime.listen((request) async {
      await request.drain<void>();
      final response = request.response;
      if (++asked == 1) {
        // the headers and the start of the answer, and then nothing
        response.contentLength = 1000;
        response.write('{"access_token":');
        await response.flush();
      } else {
        response.write(reply('a2', 'r2'));
        await response.close();
      }
    });
    final api = DrimeApi(MemoryStore(null), site: Uri.parse('http://127.0.0.1:${drime.port}'));
    final keeper = DrimeTokenKeeper(
      MemoryStore(tokens(left: Duration.zero)),
      (fields) => api.form('/oauth/token', fields, limit: const Duration(milliseconds: 500)),
      now: () => now,
    );

    await expectLater(keeper.valid(), throwsA(isA<TimeoutException>()));
    expect(await keeper.valid(), 'a2');
    expect(asked, 2);
  });

  test('a personal access token is never renewed', () async {
    final keeper = DrimeTokenKeeper(MemoryStore(DrimeTokens.personal('p')), (_) => fail('renewed'), now: () => now);
    expect(await keeper.valid(), 'p');
    expect(await keeper.after('p'), null);
  });
}
