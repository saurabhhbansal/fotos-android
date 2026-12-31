import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/utils/same_photo.dart';

void main() {
  final noon = DateTime.utc(2026, 5, 1, 12);
  PhotoLook look(String id, String name, {int? size, DateTime? taken, bool isRead = false, bool isVideo = false}) =>
      (id: id, name: name, isVideo: isVideo, size: size, taken: taken ?? noon, isRead: isRead);

  test('the name without ending, copy number and Apple’s sign for an edit', () {
    expect(SamePhoto.stem('IMG_1234.HEIC'), 'img_1234');
    expect(SamePhoto.stem('IMG_E1234.JPG'), 'img_1234');
    expect(SamePhoto.stem('PXL_1.MP (2).jpg'), 'pxl_1.mp');
    expect(SamePhoto.stem('IMG_Evening.jpg'), 'img_evening');
    expect(SamePhoto.stem('noending'), 'noending');
  });

  test('the same moment, also when a time zone got lost', () {
    bool same(Duration distance) => SamePhoto.sameMoment(noon, noon.add(distance));
    expect(same(const Duration(seconds: 2)), isTrue);
    expect(same(const Duration(seconds: -2)), isTrue);
    expect(same(const Duration(seconds: 3)), isFalse);
    expect(same(const Duration(hours: 2)), isTrue);
    expect(same(const Duration(hours: 5, minutes: 30)), isTrue);
    expect(same(const Duration(minutes: 30)), isFalse);
    expect(same(const Duration(hours: 15)), isFalse);
  });

  test('by name and size, or name and moment', () {
    final later = noon.add(const Duration(days: 40));
    expect(
      SamePhoto.match(
        [
          look('size', 'a.jpg', size: 10),
          look('moment', 'b.heic', size: 10),
          look('other time', 'c.jpg', size: 10),
          look('film', 'd.jpg', size: 10),
        ],
        [
          look('1', 'A.jpg', size: 10, taken: later),
          look('2', 'B.jpg', size: 7, taken: noon.add(const Duration(hours: 1))),
          look('3', 'c.jpg', size: 11, taken: later),
          look('4', 'd.jpg', size: 10, isVideo: true),
        ],
      ),
      {'size': '1', 'moment': '2'},
    );
  });

  test('an item is that of one photo only, the closest is taken', () {
    final item = look('item', 'a.jpg', size: 10);
    expect(SamePhoto.match([look('1', 'a.jpg', size: 10), look('2', 'a.jpg', size: 10)], [item]), {'1': 'item'});
    expect(
      SamePhoto.match(
        [look('1', 'a.jpg', size: 10)],
        [look('far', 'a.jpg', size: 10, taken: noon.add(const Duration(days: 1))), item],
      ),
      {'1': 'item'},
    );
  });

  test('one that was read is that of an item without a hash only, and only with the same size', () {
    final read = look('1', 'a.jpg', size: 10, isRead: true);
    expect(SamePhoto.match([read], [look('item', 'a.jpg', size: 10, isRead: true)]), isEmpty);
    expect(SamePhoto.match([read], [look('item', 'a.jpg', size: 11)]), isEmpty);
    expect(SamePhoto.match([read], [look('item', 'a.jpg', size: 10)]), {'1': 'item'});
  });
}
