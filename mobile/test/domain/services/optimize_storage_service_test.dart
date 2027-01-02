import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/config/cleanup_config.dart';
import 'package:immich_mobile/domain/services/optimize_notice.service.dart';
import 'package:immich_mobile/domain/services/optimize_storage.service.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/infrastructure/repositories/optimize.repository.dart';
import 'package:immich_mobile/services/cleanup.service.dart';
import 'package:mocktail/mocktail.dart';

class _MockProof extends Mock implements DrimeProof {}

class _MockCleanup extends Mock implements CleanupService {}

class _MockNotice extends Mock implements OptimizeNotice {}

void main() {
  late Directory directory;
  late OptimizeRepository store;
  late _MockProof proof;
  late _MockCleanup cleanup;
  late _MockNotice notice;
  late CleanupConfig config;
  late List<String> candidates;
  late Set<String> changed;
  late Set<String> unprovable;
  late Set<String> lost;
  late List<List<String>> asked;
  late bool isRestoring;
  late bool isReachable;
  late DateTime now;
  late OptimizeStorage sut;

  /// 100 MB each
  ProvenFile proven(String id) => (
    remoteId: 'r$id',
    sha256: 's$id',
    file: (path: '/$id', size: 100 * 1000 * 1000, modified: DateTime(2026), changed: DateTime(2026, 2)),
  );

  setUpAll(() {
    registerFallbackValue(<String, ProvenFile>{});
    registerFallbackValue((count: 0, bytes: 0));
  });

  setUp(() {
    directory = Directory.systemTemp.createTempSync();
    store = OptimizeRepository(() async => File('${directory.path}/optimize.json'));
    proof = _MockProof();
    cleanup = _MockCleanup();
    notice = _MockNotice();
    config = const CleanupConfig(optimize: true);
    candidates = [for (var i = 0; i < 50; i++) '$i'];
    changed = {};
    unprovable = {};
    lost = {};
    asked = [];
    isRestoring = false;
    isReachable = true;
    now = DateTime(2027);
    when(() => proof.proven(any())).thenAnswer((call) async {
      final ids = call.positionalArguments.first as List<String>;
      asked.add(ids);
      return {
        for (final id in ids)
          if (!unprovable.contains(id)) id: proven(id),
      };
    });
    when(() => proof.unchanged(any(), any())).thenAnswer(
      (call) async =>
          (call.positionalArguments.first as Iterable<String>).where((id) => !changed.contains(id)).toList(),
    );
    when(() => proof.stillTrue(any(), any())).thenAnswer((call) async {
      if (!isReachable) {
        throw const DrimeException(0, 'offline');
      }
      return (call.positionalArguments.first as Iterable<String>).where((id) => !lost.contains(id)).toList();
    });
    when(() => notice.show(any())).thenAnswer((_) async {});
    when(() => notice.clear()).thenAnswer((_) async {});
    sut = OptimizeStorage(
      store: store,
      proof: proof,
      cleanup: cleanup,
      notice: notice,
      config: () => config,
      candidates: () async => candidates,
      isRestoring: () async => isRestoring,
      isReachable: () async => isReachable,
      now: () => now,
    );
  });

  tearDown(() => directory.deleteSync(recursive: true));

  Future<List<String>> listed() async => (await store.read()).ready.keys.toList();

  test('checks a limited number a run, and those that failed before come last', () async {
    unprovable = {'0'};
    await sut.prepare(limit: 25);

    expect(asked.map((part) => part.length), [20, 5]);
    expect(await listed(), [for (var i = 1; i < 25; i++) '$i']);

    asked.clear();
    unprovable = {};
    await sut.prepare(limit: 30);

    expect(asked.expand((part) => part), [for (var i = 25; i < 50; i++) '$i', '0']);
    expect((await sut.ready()).count, 50);
  });

  test('what was compared is kept for the next start', () async {
    await sut.prepare(limit: 1);

    final read = await OptimizeRepository(() async => File('${directory.path}/optimize.json')).read();
    expect(read.ready, {'0': proven('0')});
  });

  test('drops what no longer qualifies or was changed', () async {
    await sut.prepare(limit: 3);
    candidates = ['0', '1'];
    changed = {'1'};
    await sut.prepare(limit: 0);

    expect(await listed(), ['0']);
  });

  test('what Drime no longer holds is compared again, and all stays while it can not be asked', () async {
    await sut.prepare(limit: 3);
    lost = {'1'};
    isReachable = false;
    await sut.prepare(limit: 0);
    expect(await listed(), ['0', '1', '2']);

    isReachable = true;
    asked.clear();
    await sut.prepare(limit: 1);

    expect(asked, [
      ['1'],
    ]);
    expect(await listed(), ['0', '2', '1']);
  });

  test('checks nothing while it is off or originals are being restored', () async {
    config = const CleanupConfig();
    await sut.prepare(limit: 10);
    config = const CleanupConfig(optimize: true);
    isRestoring = true;
    await sut.prepare(limit: 10);

    expect(asked, isEmpty);
  });

  test('without Drime nothing is held against the photos', () async {
    unprovable = candidates.toSet();
    isReachable = false;
    await sut.prepare(limit: 50);

    expect(asked, hasLength(1));
    expect((await store.read()).failed, isEmpty);
  });

  test('offers from the chosen amount on, and not while snoozed', () async {
    await sut.prepare(limit: 4);
    expect(await sut.offer(), isNull);

    await sut.prepare(limit: 1);
    expect(await sut.offer(), (count: 5, bytes: 500 * 1000 * 1000));

    await sut.later(const Duration(days: 1));
    expect(await sut.offer(), isNull);
    now = now.add(const Duration(days: 2));
    expect(await sut.offer(), isNotNull);
  });

  test('tells once, and again when the list grew by half', () async {
    config = const CleanupConfig(optimize: true, optimizeReminder: OptimizeReminder.both);
    await sut.prepare(limit: 10, announce: true);
    await sut.prepare(limit: 2, announce: true);
    verify(() => notice.show((count: 10, bytes: 1000 * 1000 * 1000))).called(1);
    verifyNoMoreInteractions(notice);

    await sut.prepare(limit: 10, announce: true);
    verify(() => notice.show((count: 22, bytes: 2200 * 1000 * 1000))).called(1);
  });

  test('no notification when the person wants the card only', () async {
    await sut.prepare(limit: 10, announce: true);

    verifyZeroInteractions(notice);
  });

  test('removes what was reviewed and still qualifies, and keeps the rest of the list', () async {
    await sut.prepare(limit: 3);
    final batch = await sut.batch();
    expect(batch.keys, ['0', '1', '2']);

    await sut.prepare(limit: 2);
    // made a favorite since it was shown
    candidates = [...candidates]..remove('1');
    when(
      () => cleanup.removeProven(
        any(),
        smallCopies: any(named: 'smallCopies'),
        onFreed: any(named: 'onFreed'),
      ),
    ).thenAnswer((call) async {
      final removed = (call.positionalArguments.first as Map<String, ProvenFile>).keys.toSet();
      expect(removed, {'0', '2'});
      candidates = [...candidates]..removeWhere(removed.contains);
      (call.namedArguments[#onFreed] as void Function(int))(200);
      return (deleted: 2, kept: 0);
    });

    expect(await sut.freeUp(batch), (deleted: 2, kept: 1, bytes: 200));
    // (1 was dropped by the review: it no longer qualifies)
    expect(await listed(), ['3', '4']);
  });

  test('turning it off forgets the list', () async {
    await sut.prepare(limit: 3);
    await sut.clear();

    expect(await listed(), isEmpty);
  });
}
