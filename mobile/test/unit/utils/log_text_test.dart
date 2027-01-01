import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/services/immich_logger.service.dart';
import 'package:immich_mobile/utils/log_text.dart';

void main() {
  group('LogText', () {
    test('takes names of files, albums and people out of a line', () {
      const rows = {
        'Could not read IMG_0042.HEIC': 'Could not read <file>',
        'Album "Holiday in Goa" was not found': 'Album <name> was not found',
        'Cannot open /storage/emulated/0/My Pictures/x (denied)': 'Cannot open <file> (denied)',
        'Reading content://media/external/images/media/12 failed': 'Reading <file> failed',
        'Signed in as someone@example.com': 'Signed in as <mail>',
        'Authorization: Bearer abc.def': 'Authorization: <key>',
        'Device 3f2a9c1e-1b2d-4c5e-9f00-aabbccddeeff joined': 'Device <id> joined',
        'Token a1B2c3D4e5F6g7H8i9J0k1L2m3N4 ended': 'Token <key> ended',
      };
      for (final MapEntry(key: line, value: clean) in rows.entries) {
        expect(LogText.message(line), clean);
      }
    });

    test('leaves what says what happened', () {
      const line = 'The backup waits: wifi. 3 of 12 failed, status 507 after 30000ms';
      expect(LogText.message(line), line);
    });

    test('leaves a stack readable', () {
      const stack = '#0 main (package:immich_mobile/main.dart:12:3)\n#1 "quoted" (file:///data/user/0/app/x.db)';
      expect(LogText.stack(stack), '#0 main (package:immich_mobile/main.dart:12:3)\n#1 "quoted" (<file>)');
    });

    test('cuts a long line', () {
      expect(LogText.message('a ' * 1000).length, 601);
    });
  });

  group('ImmichLogger.newest', () {
    // as the log is kept: newest first
    const lines = ['third', 'second', 'first'];

    test('writes the oldest line first', () {
      expect(ImmichLogger.newest(lines, null), 'first\nsecond\nthird\n');
    });

    test('leaves out the oldest lines of a report that may not be long', () {
      expect(ImmichLogger.newest(lines, 13), 'second\nthird\n');
      expect(ImmichLogger.newest(lines, -1), isEmpty);
    });
  });
}
