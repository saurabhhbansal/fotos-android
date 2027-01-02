import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/services/offline_previews.service.dart';

void main() {
  final wanted = [for (var i = 0; i < 100; i++) '$i'];
  late Set<String> kept;
  late List<int> asked;
  late bool isOn;
  late bool mayLoad;
  late bool Function(String id) loads;

  setUp(() {
    kept = {};
    asked = [];
    isOn = true;
    mayLoad = true;
    loads = (_) => true;
  });

  OfflinePreviews sut() => OfflinePreviews(
    wanted: () async => wanted,
    kept: (ids, {keep = false}) async {
      if (keep) {
        asked.add(ids.length);
        kept.addAll(ids.where(loads));
      }
      return (kept: ids.where(kept.contains).toSet(), bytes: kept.length);
    },
    mayLoad: () async => mayLoad,
    isOn: () => isOn,
  );

  test('loads what is missing, a batch at a time', () async {
    kept = {'0', '1'};
    await sut().run();

    expect(asked, [40, 40, 18]);
    expect(await sut().state(), (total: 100, stored: 100, bytes: 100));
  });

  test('loads nothing while it is off, or while that would cost too much', () async {
    isOn = false;
    await sut().run();
    isOn = true;
    mayLoad = false;
    await sut().run();

    expect(asked, isEmpty);
  });

  test('ends when the time is up, and when nothing of a batch could be loaded', () async {
    await sut().run(isTimeUp: () => asked.isNotEmpty);
    expect(asked, [40]);

    asked.clear();
    loads = (_) => false;
    await sut().run();
    expect(asked, [40]);
  });
}
