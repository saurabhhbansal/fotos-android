import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/providers/app_shortcuts.provider.dart';

void main() {
  test('the albums opened most come first, three at most, and none that was never opened', () {
    final albums = [
      for (final name in ['a', 'b', 'c', 'd', 'e', '']) (id: 'id-$name', name: name),
    ];

    final offered = mostOpened(albums, {'id-a': 1, 'id-b': 5, 'id-c': 3, 'id-d': 2, 'id-': 9, 'gone': 7});

    expect(offered.map((album) => album.name), ['b', 'c', 'd']);
  });
}
