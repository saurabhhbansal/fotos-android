import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/services/secret_clipboard.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  String? held;
  var isReadable = true;
  late DateTime now;
  late SecretClipboard clipboard;

  setUp(() {
    held = null;
    isReadable = true;
    now = DateTime(2027);
    clipboard = SecretClipboard(put: (text) async => held = text, now: () => now);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        return isReadable ? {'text': held} : null;
      }
      if (call.method == 'Clipboard.setData') {
        held = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
  });

  tearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

  test('takes the key off the clipboard after ten minutes, not before', () async {
    await clipboard.copy('key');
    now = now.add(const Duration(minutes: 9));
    await clipboard.clear();
    expect(held, 'key');

    now = now.add(const Duration(minutes: 2));
    await clipboard.clear();
    expect(held, '');
  });

  test('leaves what was copied since', () async {
    await clipboard.copy('key');
    held = 'an address';
    now = now.add(const Duration(minutes: 11));
    await clipboard.clear();
    expect(held, 'an address');
  });

  test('tries again once the clipboard can be read', () async {
    await clipboard.copy('key');
    now = now.add(const Duration(minutes: 11));
    isReadable = false;
    await clipboard.clear();
    expect(held, 'key');

    isReadable = true;
    await clipboard.clear();
    expect(held, '');
  });
}
