import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/utils/slow_motion.dart';

void main() {
  test('from 100 pictures a second on, a quarter at 120 and an eighth at 240', () {
    double? factor(double? frames) => SlowMotion.of(framesPerSecond: frames, duration: 10)?.factor;
    expect([factor(null), factor(0), factor(30), factor(60), factor(99.9)], everyElement(isNull));
    expect([factor(100), factor(120), factor(239.8), factor(960)], [3, 4, 8, 8]);
    expect(SlowMotion.of(framesPerSecond: 240, duration: 0.5), isNull);
  });

  test('the ends play normally, and times are found again', () {
    final slow = SlowMotion.of(framesPerSecond: 240, duration: 10)!;
    expect((slow.from, slow.to), (0.6, 9.4));
    expect(slow.play(10), closeTo(0.6 + 8.8 * 8 + 0.6, 0.001));
    expect([slow.speedAt(0.5), slow.speedAt(5), slow.speedAt(9.4)], [1, 0.125, 1]);
    for (final moment in [0.0, 0.3, 0.6, 4.2, 9.4, 9.9]) {
      expect(slow.source(slow.play(moment)), closeTo(moment, 0.0001));
    }
    expect(SlowMotion.of(framesPerSecond: 120, duration: 2)!.from, closeTo(0.24, 0.0001));
  });
}
