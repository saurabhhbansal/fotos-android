import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_library.dart';
import 'package:immich_mobile/drime/drime_records.dart';

void main() {
  final noon = DateTime.utc(2026, 7, 4, 12);

  DrimeEntry file(int id, String name, {DateTime? taken, String type = 'image'}) =>
      DrimeEntry(id: id, name: name, type: type, hash: 'h$id', parentId: 1, capturedAt: taken ?? noon);

  /// Photo → the files shown as it
  Map<String, List<String>> items(List<DrimeEntry> files) => {
    for (final item in DrimeItem.build([for (final file in files) (file, 'Camera')], const [], DrimeHidden()))
      if (item.copyOf == null) item.entry.name: [for (final copy in item.copies) copy.entry.name],
  };

  test('a small copy is part of its original, also renamed by another app', () {
    expect(
      items([
        file(1, 'IMG_1.heic'),
        file(2, 'IMG_1 (Drime preview).jpg'),
        file(3, 'IMG_1_(Drime_preview) (1).jpg', taken: noon.add(const Duration(seconds: 1))),
        file(4, 'IMG_2.jpg'),
      ]),
      {
        'IMG_1.heic': ['IMG_1 (Drime preview).jpg', 'IMG_1_(Drime_preview) (1).jpg'],
        'IMG_2.jpg': <String>[],
      },
    );
  });

  test('a small copy without its original, or of another moment, stays a photo', () {
    final found = items([
      file(1, 'IMG_1.jpg', taken: noon.add(const Duration(minutes: 5))),
      file(2, 'IMG_1 (Drime preview).jpg'),
      file(3, 'IMG_9 (Drime preview).jpg'),
    ]);

    expect(found.keys, ['IMG_1.jpg', 'IMG_1 (Drime preview).jpg', 'IMG_9 (Drime preview).jpg']);
  });

  test('RAW files and videos are known by their ending', () {
    for (final name in ['a.ARW', 'a.cr3', 'a.nef', 'a.orf', 'a.raf', 'a.rw2', 'a.mts', 'a.3g2', 'a.wmv', 'a.mpg']) {
      expect(DrimeMedia.mime(name), isNot('application/octet-stream'), reason: name);
      // (Drime calls a file it was told nothing about a plain one)
      expect(DrimeMedia.isMedia(file(1, name, type: 'text')), isTrue, reason: name);
    }
    expect(DrimeMedia.isVideo(file(1, 'a.MTS', type: 'text')), isTrue);
    expect(DrimeMedia.isMedia(file(1, 'notes.txt', type: 'text')), isFalse);
  });

  test('a mark of the hidden list that cannot be read does not take the others with it', () {
    final hidden = DrimeHidden.read([
      (
        id: 1,
        written: 1,
        json: {
          'marks': [
            {'e': 'seven', 't': 'now'},
            {'e': 7, 't': 2, 's': 12},
          ],
        },
      ),
    ]);

    expect(hidden.hides(file(7, 'a.jpg')), isTrue);
  });

  group('a photo that Drime does not have yet', () {
    final sha = 'ab' * 32;
    DrimeCopy copy(Map<String, dynamic> json, {int id = 1}) => (id: id, written: id.toDouble(), json: json);
    bool hides(DrimeHidden hidden) => (jsonDecode(jsonEncode(hidden.toJson()))['hashes'] as List).contains(sha);

    test('stays shown after it was hidden and shown again, also beside an older list', () {
      final hidden = DrimeHidden()..setHash(sha, true, noon);
      final older = jsonDecode(jsonEncode(hidden.toJson())) as Map<String, dynamic>;
      expect(hides(DrimeHidden.read([copy(older)])), isTrue);

      hidden.setHash(sha, false, noon.add(const Duration(minutes: 1)));
      final newer = jsonDecode(jsonEncode(hidden.toJson())) as Map<String, dynamic>;
      for (final copies in [
        [copy(newer)],
        [copy(older), copy(newer, id: 2)],
        [copy(newer), copy(older, id: 2)],
      ]) {
        expect(hides(DrimeHidden.read(copies)), isFalse);
      }
    });

    test('stays hidden when the list is of a version that does not say since when', () {
      final hidden = DrimeHidden.read([
        copy({
          'version': 2,
          'hashes': [sha],
          'marks': <Object>[],
        }),
      ]);

      expect(hides(hidden), isTrue);
      expect(hides(DrimeHidden.read([copy(hidden.toJson())])), isTrue);
    });
  });
}
