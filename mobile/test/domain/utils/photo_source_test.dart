import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/utils/nearby.dart';
import 'package:immich_mobile/domain/utils/photo_source.dart';

void main() {
  PhotoSource? of(String name, {bool isVideo = false, String? make}) =>
      PhotoSource.of(name: name, isVideo: isVideo, make: make);

  test('screenshots and screen recordings, as Android and the iPhone name them', () {
    for (final name in ['Screenshot_20260704-093000.png', 'Bildschirmfoto 2026-07-04.png']) {
      expect(of(name), isA<Screenshot>(), reason: name);
    }
    for (final name in ['Screen_Recording_20260704.mp4', 'screen-20260704 screenrecorder.mp4', 'RPReplay_Final1.mov']) {
      expect(of(name, isVideo: true), isA<ScreenRecording>(), reason: name);
    }
    // the iPhone counts its screenshots like photos, but only they are PNG without a camera
    expect(of('IMG_0012.PNG'), isA<Screenshot>());
    expect(of('IMG_0012.PNG', make: 'Apple'), isNull);
  });

  test('pictures saved from other apps', () {
    expect(of('IMG-20260101-WA0001.jpg'), const SavedFrom('WhatsApp'));
    expect(of('VID-20260101-WA0002.mp4', isVideo: true), const SavedFrom('WhatsApp'));
    expect(of('FB_IMG_17000.jpg'), const SavedFrom('Facebook'));
    expect(of('signal-2026-01-01-120000.jpg'), const SavedFrom('Signal'));
    expect(of('photo_1_2026-01-01_12-00-00.jpg'), const SavedFrom('Telegram'));
    expect(of('snaptik_123.mp4', isVideo: true), const SavedFrom('TikTok'));
  });

  test('a photo of the camera says nothing', () {
    expect(of('IMG_20260704_093000.jpg', make: 'Google'), isNull);
    expect(of('PXL_20260704.mp4', isVideo: true), isNull);
    expect(of(''), isNull);
  });

  test('nearby reaches a kilometre to every side, also over the date line', () {
    final box = nearbyBounds(60, 10);
    expect(box.northeast.latitude - 60, closeTo(0.00898, 0.0001));
    // (a degree of longitude is half as long here)
    expect(box.northeast.longitude - 10, closeTo(0.01797, 0.0002));

    final far = nearbyBounds(0, 179.999);
    expect(far.southwest.longitude, closeTo(179.990, 0.001));
    expect(far.northeast.longitude, closeTo(-179.992, 0.001));
  });
}
