import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/utils/upload_pool.dart';

void main() {
  test('two at a time and one video at most, and photos pass a waiting video', () async {
    final under = <String, Completer<void>>{};
    final begun = <String>[];
    final pool = runInPool<String>(
      ['video1', 'video2', 'photo1', 'photo2', 'video3'],
      isHeavy: (item) => item.startsWith('video'),
      atATime: 2,
      run: (item) {
        begun.add(item);
        return (under[item] = Completer<void>()).future;
      },
    );

    Future<void> end(String item) async {
      under.remove(item)!.complete();
      await pumpEventQueue();
    }

    await pumpEventQueue();
    expect(under.keys, ['video1', 'photo1']);
    await end('photo1');
    expect(under.keys, ['video1', 'photo2']);
    await end('video1');
    expect(under.keys, ['photo2', 'video2']);
    await end('photo2');
    expect(under.keys, ['video2']);
    await end('video2');
    await end('video3');
    await pool;

    expect(begun, ['video1', 'photo1', 'photo2', 'video2', 'video3']);
  });

  test('once it should stop, nothing further begins', () async {
    final begun = <int>[];
    await runInPool<int>(
      [1, 2, 3, 4, 5],
      isHeavy: (_) => false,
      atATime: 1,
      shouldStop: () => begun.length == 2,
      run: (item) async => begun.add(item),
    );

    expect(begun, [1, 2]);
  });
}
