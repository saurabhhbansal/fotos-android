import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/shared_notes.dart';

DrimeEntry file(int id, String name, {String mime = 'image/jpeg', int? parent}) =>
    DrimeEntry(id: id, name: name, type: 'file', hash: 'f$id', mime: mime, parentId: parent);

void main() {
  test('notes of the iPhone app are read, and what makes no sense is left out', () {
    final notes = SharedNotes.read(
      utf8.encode(
        '{"version":1,"writer":7,"writerName":"An\\u202ena\\n","items":['
        '{"entry":5,"added":1780000000.5,"taken":1700000000,"offset":19800,"ratio":1.5,"live":6},'
        '{"entry":"x"},{"entry":-1},7,{"entry":8,"taken":9e99,"offset":999999,"ratio":0,"durationMs":-1,"live":8}]}',
      ),
    )!;
    expect(notes.writer, 7);
    expect(notes.writerName, 'Anna');
    expect(notes.items, hasLength(2));
    expect(notes.items.first.taken, 1700000000);
    expect(notes.items.first.offset, 19800);
    final odd = notes.items.last;
    expect([odd.taken, odd.offset, odd.ratio, odd.durationMs, odd.live], everyElement(isNull));
    expect(SharedNotes.read(utf8.encode('[]')), null);
    expect(SharedNotes.read(const [0xff, 0xfe]), null);
    final again = SharedNotes.read(utf8.encode(jsonEncode(notes.toJson())))!;
    expect(again.items, notes.items);
  });

  test('the earliest note counts, whatever the order of the files', () {
    SharedNote note({double? added, double? taken, double? ratio, int writer = 1}) => (
      entry: 5,
      added: added,
      taken: taken,
      offset: null,
      ratio: ratio,
      durationMs: null,
      live: null,
      writer: writer,
    );
    final a = SharedNotes(writer: 1, items: [note(added: 2, taken: 100, ratio: 2)]);
    final b = SharedNotes(writer: 2, items: [note(added: 1, ratio: 1, writer: 2)]);
    final merged = SharedNotes.merge([a, b])[5]!;
    expect(merged, SharedNotes.merge([b, a])[5]);
    expect([merged.writer, merged.taken, merged.ratio], [2, 100, 1]);
  });

  test('photos of an album: only what is in the folder, with Live Photos as one', () {
    final photos = SharedPhoto.build(
      [
        file(3, 'IMG_1 (copy).HEIC', mime: 'image/heic'),
        file(4, 'IMG_1 (copy 2).MOV', mime: 'video/quicktime'),
        file(5, 'b.jpg'),
        file(6, 'other.mov', mime: 'video/quicktime'),
        file(7, 'drime-photos-album-7.json', mime: 'application/json'),
      ],
      {
        5: (entry: 5, added: 1, taken: 1000, offset: 3600, ratio: null, durationMs: null, live: 6, writer: 9),
        99: (entry: 99, added: 1, taken: 1000, offset: null, ratio: null, durationMs: null, live: null, writer: 9),
      },
    );
    expect(photos.map((photo) => (photo.entry.id, photo.motion?.id)), [(3, 4), (5, 6)]);
    expect(photos.last.clock, DateTime.utc(1970, 1, 1, 1, 16, 40));
  });

  test('names and addresses', () {
    expect(SharedText.fileName('IMG_1 (copy).HEIC'), 'IMG_1.HEIC');
    expect(SharedText.fileName('IMG_1 (copy 2) (1).HEIC'), 'IMG_1.HEIC');
    expect(SharedText.folderName('../a/b', 'x'), '-a-b');
    expect(SharedText.folderName(' ... ', 'x'), 'x');
    expect(SharedText.title('a' * 500, 'x'), hasLength(80));
    expect(SharedText.email(' Anna@Example.ORG '), 'Anna@example.org');
    for (final wrong in ['a@b', 'a b@c.de', 'a@b.de, c@d.de', 'a@-b.de', 'a@@b.de', '', 'ä@b.de']) {
      expect(SharedText.email(wrong), null, reason: wrong);
    }
  });

  test('only copies in the album count, and only they may go', () {
    expect(SharedSafety.check({1, 2}, [file(3, 'a', parent: 9), file(4, 'b', parent: 9)], 9).isRight, true);
    expect(SharedSafety.check({1, 2}, [file(3, 'a', parent: 9)], 9).isRight, false);
    expect(SharedSafety.check({1}, [file(1, 'a', parent: 9)], 9).stray, isEmpty);
    expect(SharedSafety.check({1}, [file(3, 'a', parent: 8)], 9).stray, [3]);
    expect(SharedSafety.removable({1, 2, 3}, {2, 3}, (id) => id == 3), [2]);
  });
}
