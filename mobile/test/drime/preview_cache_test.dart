import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/preview_cache.dart';

void main() {
  late Directory directory;
  late PreviewCache previews;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('previews');
    previews = PreviewCache(Directory('${directory.path}/previews'), limit: 30);
  });

  tearDown(() => directory.delete(recursive: true));

  Future<void> put(String name, {int age = 0}) async {
    final file = await previews.put(name, (path) async {
      await File(path).writeAsBytes(List.filled(10, 0));
      return true;
    });
    await file!.setLastModified(DateTime.now().subtract(Duration(minutes: age)));
  }

  Future<List<String>> kept() async => [
    for (final name in ['a', 'b', 'c', 'd'])
      if (File('${previews.directory.path}/$name.jpg').existsSync()) name,
  ];

  test('beyond its limit the longest unseen go first', () async {
    await put('a', age: 30);
    await put('b', age: 20);
    await put('c', age: 10);
    // seen again
    await previews.get('a');

    await put('d');

    expect(await kept(), ['a', 'd']);
  });

  test('keeps nothing of what could not be made', () async {
    final file = await previews.put('a', (path) async {
      await File(path).writeAsBytes([1]);
      return false;
    });

    expect(file, isNull);
    expect(previews.directory.listSync(), isEmpty);
    expect(await previews.get('a'), isNull);
  });

  test('forgets those that are gone', () async {
    await put('a');
    await put('b');

    await previews.removeWhere((name) => name == 'a');

    expect(await kept(), ['b']);
    await previews.clear();
    expect(await kept(), isEmpty);
  });
}
