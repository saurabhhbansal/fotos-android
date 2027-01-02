import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/whats_new.model.dart';
import 'package:immich_mobile/domain/services/whats_new.service.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/presentation/widgets/whats_new/whats_new_items.widget.dart';

final _list = File('assets/whats-new.json').readAsStringSync();

/// A list with a finished version, and a beta on either side of it
final _three = jsonEncode([
  for (final version in ['1.1.0-beta.1', '1.0.0', '1.0.0-beta.1'])
    {'version': version, 'name': 'Fotos $version', 'items': <Object>[]},
]);

class _App {
  String version;
  String? seen;
  _App(this.version, {this.seen});

  WhatsNewService get service => WhatsNewService(
    version: () async => version,
    list: () async => _three,
    read: () => seen,
    write: (shown) async => seen = shown,
  );
}

void main() {
  group('the list in the app', () {
    final all = [for (final entry in jsonDecode(_list) as List) WhatsNew.fromJson(entry as Map<String, dynamic>)];
    final own = RegExp(
      r'^version: ([^+\s]+)',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1)!;

    test('has an entry for the version being built', () {
      expect(all.first.version, own, reason: 'add one to assets/whats-new.json, in words for everyone');
    });

    test('has the newest version first, each once', () {
      for (var i = 1; i < all.length; i++) {
        expect(isNewer(all[i - 1].version, all[i].version), isTrue, reason: all[i].version);
      }
    });

    test('stays short', () {
      final firstFinished = all.where((entry) => !entry.isBeta).lastOrNull;
      for (final entry in all) {
        // the first version tells what the app can do; after that a finished version sums up its betas
        final most = entry == all.last || entry == firstFinished ? 16 : (entry.isBeta ? 4 : 6);
        expect(entry.items.length, inInclusiveRange(1, most), reason: entry.name);
        for (final item in entry.items) {
          expect(whatsNewIcons, contains(item.icon), reason: item.title);
          expect(item.title.length, inInclusiveRange(1, 34), reason: item.title);
          expect(item.text.length, inInclusiveRange(1, 110), reason: item.text);
        }
      }
    });
  });

  group('after an update', () {
    test('the news are shown once', () async {
      final app = _App('1.0.0', seen: '0.9.0');

      final due = await app.service.takeDue();

      expect(due!.news.version, '1.0.0');
      expect(due.isWelcome, isFalse);
      expect(await app.service.takeDue(), isNull);
    });

    test('somebody who never saw any gets the newest', () async {
      expect((await _App('1.0.0').service.takeDue())!.news.version, '1.0.0');
    });

    test('a newer version without news of its own says nothing', () async {
      expect(await _App('1.0.1', seen: '1.0.0').service.takeDue(), isNull);
    });

    test('a finished version hears of finished versions only', () async {
      final versions = await _App('1.1.0').service.versions();

      expect(versions.map((entry) => entry.version), ['1.0.0']);
    });

    test('a beta hears of both', () async {
      final app = _App('1.1.0-beta.1', seen: '1.0.0');

      expect((await app.service.takeDue())!.news.version, '1.1.0-beta.1');
    });

    test('news of a version that is not installed yet wait', () async {
      expect(await _App('1.0.0-beta.2', seen: '1.0.0-beta.1').service.takeDue(), isNull);
    });
  });

  test('somebody new gets what the app can do, once', () async {
    final app = _App('1.1.0-beta.1');
    await app.service.welcomeNewcomer();

    final due = await app.service.takeDue();

    expect(due!.isWelcome, isTrue);
    expect(due.news.version, '1.0.0-beta.1');
    expect(await app.service.takeDue(), isNull);
  });

  test('signing in again is not being new', () async {
    final app = _App('1.0.0', seen: '1.0.0');

    await app.service.welcomeNewcomer();

    expect(await app.service.takeDue(), isNull);
  });
}
