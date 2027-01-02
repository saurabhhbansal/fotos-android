import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/background_visit.dart';
import 'package:immich_mobile/infrastructure/repositories/background_history.repository.dart';

void main() {
  late Directory directory;
  late BackgroundHistoryRepository sut;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('history');
    sut = BackgroundHistoryRepository(() async => directory);
  });

  tearDown(() => directory.delete(recursive: true));

  final began = DateTime(2027, 1, 2, 10, 0, 0, 5, 7);

  test('keeps the end of a run in place of its start', () async {
    await sut.note(BackgroundVisit(.check, began));
    await sut.note(BackgroundVisit(.check, began, length: const Duration(seconds: 70), saved: 3));

    final visit = (await sut.read()).single;
    expect((visit.kind, visit.length, visit.saved), (BackgroundVisitKind.check, const Duration(seconds: 70), 3));
  });

  test('keeps the last 40, newest first', () async {
    for (var i = 0; i < 45; i++) {
      await sut.note(BackgroundVisit(.look, began.add(Duration(hours: i))));
    }

    final visits = await sut.read();
    expect(visits, hasLength(BackgroundHistoryRepository.kept));
    expect(visits.first.at.difference(visits.last.at), const Duration(hours: 39));
  });

  test('a run without an end was stopped by Android, once it is older than such work may take', () async {
    final visit = BackgroundVisit(.check, began);
    final soon = began.add(const Duration(minutes: 1));
    final later = began.add(const Duration(hours: 1));

    expect((visit.isRunning(soon), visit.wasCutShort(soon)), (true, false));
    expect((visit.isRunning(later), visit.wasCutShort(later)), (false, true));
  });

  test('a file that can not be read is no record, and does not stop anything', () async {
    await File('${directory.path}/background-history.json').writeAsString('not json');

    expect(await sut.read(), isEmpty);
    await sut.note(BackgroundVisit(.continued, began));
    expect(await sut.read(), hasLength(1));
  });
}
