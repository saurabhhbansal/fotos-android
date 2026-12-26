import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/app_update.dart';

void main() {
  Map<String, Object?> release(String tag, {bool draft = false, List<String> files = const ['fotos.apk']}) => {
    'tag_name': tag,
    'html_url': 'https://github.com/x/y/releases/tag/$tag',
    'draft': draft,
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
}
