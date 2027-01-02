import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/app_update.dart';

void main() {
  Map<String, Object?> release(
    String tag, {
    bool draft = false,
    bool prerelease = false,
    List<String> files = const ['fotos.apk'],
  }) => {
    'tag_name': tag,
    'html_url': 'https://github.com/x/y/releases/tag/$tag',
    'draft': draft,
    'prerelease': prerelease,
    'assets': [
      for (final file in files) {'name': file},
    ],
  };

  test('a beta comes before its release, and betas count up', () {
    expect(isNewer('v0.1.0-beta.2', '0.1.0-beta.1'), isTrue);
    expect(isNewer('v0.1.0-beta.10', '0.1.0-beta.9'), isTrue);
    expect(isNewer('0.1.0', '0.1.0-beta.9'), isTrue);
    expect(isNewer('0.1.0-beta.9', '0.1.0'), isFalse);
    expect(isNewer('0.1.0-beta.1', '0.1.0-beta.1'), isFalse);
    expect(isNewer('nightly', '0.1.0'), isFalse);
  });

  test('the newest version with an app is offered, and only a newer one', () {
    final releases = [
      release('v0.4.0', draft: true),
      release('v0.3.0', files: ['notes.txt']),
      release('v0.1.0'),
      release('v0.2.0-beta.1'),
    ];
    expect(newest(releases, '0.1.0-beta.1')?.version, '0.2.0-beta.1');
    expect(newest(releases, '0.2.0-beta.1'), isNull);
    expect(newest(const [], '0.1.0'), isNull);
  });

  test('a finished version is offered finished versions only, a beta both', () {
    final releases = [release('v1.3'), release('v1.4-beta.2'), release('v1.5', prerelease: true)];
    expect(newest(releases, '1.2.0')?.version, '1.3');
    expect(newest(releases, '1.3.0'), isNull);
    expect(newest(releases, '1.3.0-beta.1')?.version, '1.5');
  });

  test('short names mean the same as long ones', () {
    expect(isNewer('v1.3', '1.3.0'), isFalse);
    expect(isNewer('1.3.0', 'v1.3'), isFalse);
    expect(isNewer('v1.3', '1.2.9'), isTrue);
    expect(isNewer('v2', '1.9'), isTrue);
    expect(isNewer('1.3.', '1.0'), isFalse);
  });

  group('the check', () {
    late DateTime now;
    late List<Object?> published;
    late bool isOffline;
    String? kept;
    var version = '1.0.0';

    UpdateCheck check() => UpdateCheck(
      current: () async => version,
      releases: () async => isOffline ? throw const SocketException('offline') : published,
      read: () => kept,
      write: (found) async => kept = found,
      now: () => now,
    );

    setUp(() {
      now = DateTime(2027);
      published = [release('v1.1')];
      isOffline = false;
      kept = null;
      version = '1.0.0';
    });

    test('is due again after six hours', () async {
      final updates = check();
      expect(updates.isDue, isTrue);
      await updates.find();
      now = now.add(const Duration(hours: 5));
      expect(updates.isDue, isFalse);
      now = now.add(const Duration(hours: 1));
      expect(updates.isDue, isTrue);
    });

    test('remembers what it found until that is installed', () async {
      expect((await check().find())?.version, '1.1');
      isOffline = true;
      expect((await check().find())?.version, '1.1');

      version = '1.1.0';
      await expectLater(check().find(), throwsA(isA<SocketException>()));
    });

    test('forgets one that was taken back', () async {
      await check().find();
      published = [];
      expect(await check().find(), isNull);
      expect(kept, isNull);
    });
  });
}
