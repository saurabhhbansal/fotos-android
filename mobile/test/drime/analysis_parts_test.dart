import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/smart/analysis_parts.dart';
import 'package:immich_mobile/drime/smart/smart_phone.dart';

void main() {
  test('a part has the device and its number in its name, and nothing else is one', () {
    const device = '0b7c1c0e-6f0e-8a53-aa55-6c1f0e6f5a11';
    final name = AnalysisParts.name(device, 7);
    expect(name, 'analysis-v2-$device-0007.deflate');
    expect(AnalysisParts.parse(name)?.device, device);
    expect(AnalysisParts.parse(name)?.part, 7);
    for (final other in ['analysis-v1.lzfse', 'analysis-v2-.deflate', 'analysis-v2-$device-0007.json', 'a.jpg']) {
      expect(AnalysisParts.parse(other), null, reason: other);
    }
    expect(AnalysisParts.isOlder('analysis-v1.lzfse'), true);
  });

  test('a part comes back as it was packed; a broken one is none', () {
    final part = {
      'version': 2,
      'items': {
        'ab': <String, dynamic>{'text': 'Grüße 山'},
      },
      'later': [1, 2],
    };
    final bytes = AnalysisParts.pack(part);
    expect(AnalysisParts.unpack(bytes), part);
    expect(AnalysisParts.unpack([1, 2, 3]), null);
    expect(AnalysisParts.unpack(bytes.sublist(0, bytes.length ~/ 2)), null);
  });

  test('without people everything else stays', () {
    final part = <String, dynamic>{
      'version': 2,
      'items': {
        'ab': <String, dynamic>{'text': 'x', 'faces': 2},
      },
      'clip': {'ab': 'AA'},
      'faces': {
        'ab': [
          <String, dynamic>{'x': 0.1},
        ],
      },
      'people': [
        <String, dynamic>{'id': 'a', 'name': 'Anna'},
      ],
      'finds': ['text', 'faces'],
      'later': 1,
    };
    expect(AnalysisParts.hasPeople(part), true);
    final without = AnalysisParts.withoutPeople(part)!;
    expect(AnalysisParts.hasPeople(without), false);
    expect((without['clip'] as Map)['ab'], 'AA');
    expect(without['later'], 1);
    expect('$without', isNot(contains('Anna')));
    expect(AnalysisParts.withoutPeople(without), null, reason: 'nothing to take out');
  });

  test('a device keeps its ID, and it does not say what it was made from', () {
    final id = AndroidSmartPhone.deviceIdOf('9774d56d682e549c');
    expect(id, AndroidSmartPhone.deviceIdOf('9774d56d682e549c'));
    expect(id, isNot(AndroidSmartPhone.deviceIdOf('9774d56d682e549d')));
    expect(id, matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')));
    expect(id, isNot(contains('9774d56d')));
  });
}
