import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/catalog_rules.dart';

/// The cases of the iPhone app's `scripts/check-catalog.swift`
void main() {
  final start = DateTime.utc(2025, 6, 15, 15, 6, 40);
  DateTime after(double seconds) => start.add(Duration(milliseconds: (seconds * 1000).round()));

  CatalogFile file(
    int id,
    String name,
    double? seconds, {
    double megabytes = 3,
    String folder = 'Phone',
    bool dated = true,
  }) => (
    id: id,
    folder: folder,
    name: name,
    size: (megabytes * 1000000).round(),
    date: seconds == null ? null : after(seconds),
    isDated: dated,
  );

  test('names', () {
    for (final (name, stem) in const [
      ('IMG_1234.HEIC', 'img_1234'),
      ('IMG_E1234.JPG', 'img_1234'),
      ('img_1234 (12).heic', 'img_1234'),
      ('IMG_E1234 (1).MOV', 'img_1234'),
      ('IMG_Eiffel.jpg', 'img_eiffel'),
      ('Paris (a).jpg', 'paris (a)'),
      ('a (b) (2).jpg', 'a (b)'),
      ('x().jpg', 'x()'),
      ('noext', 'noext'),
    ]) {
      expect(CatalogRules.stem(name), stem, reason: name);
    }
    expect(CatalogRules.isEdited('IMG_E1234 (1).JPG'), isTrue);
    expect(CatalogRules.isEdited('IMG_1234 (1).JPG'), isFalse);
  });

  test('moments', () {
    for (final seconds in const <double>[0, 1.5, 3600, 7199, 19800, 20702, 50400, 34200]) {
      expect(CatalogRules.sameMoment(start, after(seconds)), isTrue, reason: 'same $seconds');
      expect(CatalogRules.sameMoment(after(seconds), start), isTrue, reason: 'same $seconds');
    }
    for (final seconds in const <double>[3, 60, 900, 1800, 2700, 4500, 18900, 54000, 86400]) {
      expect(CatalogRules.sameMoment(start, after(seconds)), isFalse, reason: 'other $seconds');
    }
  });

  test('the motion of a Live Photo', () {
    final picture = file(1, 'IMG_1234.HEIC', 0);
    int? of(CatalogFile video, [List<CatalogFile>? pictures]) =>
        CatalogRules.pairMotions([video], pictures ?? [picture]).pictureOf[video.id];
    const day = 86400.0;
    expect(of(file(2, 'IMG_1234.MOV', 1)), 1);
    expect(of(file(2, 'img_1234.mov', 3.5, folder: 'Phone/Paris')), 1, reason: 'another folder');
    expect(of(file(2, 'IMG_E1234.MOV', 0)), 1, reason: 'edited');
    expect(of(file(2, 'IMG_1234 (1).MOV', 5.5 * 3600)), 1, reason: 'numbered, another zone');
    // real videos that share the number
    expect(of(file(2, 'IMG_1234.MOV', 400 * day)), isNull, reason: 'another year');
    expect(of(file(2, 'IMG_1234.MOV', 60)), isNull, reason: 'a minute later');
    expect(of(file(2, 'IMG_1234.MOV', 0, megabytes: 80)), isNull, reason: 'too big');
    expect(of(file(2, 'IMG_1235.MOV', 0)), isNull, reason: 'another name');
    // only the date of the file: the same folder and name, and small
    expect(of(file(2, 'IMG_1234.MOV', 9 * day, dated: false)), 1);
    expect(of(file(2, 'IMG_1234.MOV', null)), 1);
    expect(of(file(2, 'IMG_1234.MOV', null, megabytes: 20)), isNull);
    expect(of(file(2, 'IMG_1234.MOV', null, megabytes: 0)), isNull);
    expect(of(file(2, 'IMG_1234.MOV', null, folder: 'Other')), isNull);
    // a picture and its edit, each with its motion; a copy of the motion in another folder is no video either
    final pairs = CatalogRules.pairMotions(
      [
        file(4, 'IMG_E1234.MOV', 0),
        file(3, 'IMG_1234.MOV', 0),
        file(5, 'IMG_1234.MOV', 0, folder: 'Album'),
      ],
      [picture, file(2, 'IMG_E1234.JPG', 0)],
    );
    expect(pairs.pictureOf, {3: 1, 4: 2, 5: 1});
    expect(pairs.motionOf, {1: 3, 2: 4});
    // the right year among two pictures
    final two = [file(1, 'IMG_1234.HEIC', 400 * day), file(2, 'IMG_1234.HEIC', 0, folder: 'Album')];
    expect(of(file(9, 'IMG_1234.MOV', 1), two), 2);
  });
}
