import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/providers/infrastructure/categories.provider.dart';

void main() {
  Set<PhotoKind> file(
    String name, {
    String? folder,
    bool isVideo = false,
    bool isLive = false,
    int? width,
    int? height,
    String? make,
    String? model,
    String? lens,
    String? codec,
    bool isSpatial = false,
    bool isRead = false,
  }) => CategoryRules.ofFile((
    name: name,
    folder: folder,
    isVideo: isVideo,
    isLive: isLive,
    width: width,
    height: height,
    make: make,
    model: model,
    lens: lens,
    codec: codec,
    isSpatial: isSpatial,
    isRead: isRead,
  ));

  test('photos by their name, their camera and their shape', () {
    expect(file('IMG_1.HEIC', make: 'Apple', lens: 'iPhone 15 front camera 2.69mm f/1.9'), {
      PhotoKind.selfies,
      PhotoKind.capturedByMe,
    });
    expect(file('IMG_1.HEIC', make: 'Apple', isLive: true), {PhotoKind.livePhotos, PhotoKind.capturedByMe});
    expect(file('PXL_20260102_030405678.PORTRAIT-01.COVER.jpg'), {PhotoKind.portrait});
    expect(file('portrait of mum.jpg'), isEmpty);
    expect(file('00000IMG_00000_BURST20260102030405678_COVER.jpg'), {PhotoKind.bursts});
    expect(file('20260102_030405_Burst01.jpg', make: 'samsung'), {PhotoKind.bursts, PhotoKind.capturedByMe});
    expect(file('a.jpg', make: 'Apple', width: 9000, height: 3000), {PhotoKind.panoramas, PhotoKind.capturedByMe});
    // a long picture from the web
    expect(file('a.jpg', width: 700, height: 3000), isEmpty);
    expect(file('PXL_2026.dng', make: 'Google'), {PhotoKind.raw, PhotoKind.capturedByMe});
    expect(file('funny.GIF'), {PhotoKind.animated});
  });

  test('screenshots are nobody’s photos', () {
    for (final name in ['Screenshot_20260102-030405.png', 'Screenshot 2026-01-02.jpg', 'IMG_0001.PNG']) {
      expect(file(name, folder: 'Pixel/Camera'), {PhotoKind.screenshots}, reason: name);
    }
    expect(file('1.jpg', folder: 'Pixel/Screenshots'), {PhotoKind.screenshots});
    expect(file('drawing.png'), isEmpty);
  });

  test('videos', () {
    expect(file('VID_1.mp4', isVideo: true, folder: 'Pixel/Camera'), {PhotoKind.videos, PhotoKind.capturedByMe});
    expect(file('VID-20260102-WA0001.mp4', isVideo: true, folder: 'Pixel/WhatsApp Video'), {PhotoKind.videos});
    for (final name in ['screen-20260102-030405.mp4', 'a.mp4']) {
      expect(file(name, isVideo: true, folder: 'x'), {PhotoKind.videos}, reason: name);
    }
    for (final name in ['Screen_Recording_20260102.mp4', 'ScreenRecorder.mp4', 'RPReplay_Final1.MP4']) {
      expect(file(name, isVideo: true, folder: 'x'), {PhotoKind.videos, PhotoKind.screenRecordings}, reason: name);
    }
    expect(file('hyperlapse_1.mp4', isVideo: true), {PhotoKind.videos, PhotoKind.timeLapse});
    expect(file('Slow_motion-1.mp4', isVideo: true), {PhotoKind.videos, PhotoKind.sloMo});
    expect(file('slomo.mp4', isVideo: true), {PhotoKind.videos, PhotoKind.sloMo});
  });

  test('spatial, long exposure and ProRes', () {
    expect(file('IMG_1.HEIC', make: 'Apple', isSpatial: true), {PhotoKind.spatial, PhotoKind.capturedByMe});
    expect(file('PXL_20260102_030405678.LONG_EXPOSURE-01.COVER.jpg', make: 'Google'), {
      PhotoKind.longExposure,
      PhotoKind.capturedByMe,
    });
    expect(file('IMG_1.MOV', isVideo: true, make: 'Apple', codec: 'apch', isSpatial: true), {
      PhotoKind.videos,
      PhotoKind.spatial,
      PhotoKind.proRes,
      PhotoKind.capturedByMe,
    });
    expect(file('IMG_1.MOV', isVideo: true, make: 'Apple', codec: 'hvc1'), {PhotoKind.videos, PhotoKind.capturedByMe});
  });

  test('imports: not taken with a phone, as far as the file has told', () {
    for (final (make, model) in [
      ('Canon', 'EOS R6'),
      ('NIKON CORPORATION', 'Z 6'),
      ('SONY', 'ILCE-7M4'),
      (null, null),
    ]) {
      expect(file('a.jpg', make: make, model: model, isRead: true), {PhotoKind.imports}, reason: make);
    }
    for (final (make, model) in [('samsung', 'SM-S931B'), ('Sony', 'XQ-DQ54'), ('Apple', 'iPhone 17')]) {
      expect(file('a.jpg', make: make, model: model, isRead: true), {PhotoKind.capturedByMe}, reason: make);
    }
    expect(file('a.jpg'), isEmpty);
    expect(file('Screenshot_1.png', isRead: true), {PhotoKind.screenshots});
    expect(file('VID_1.mp4', isVideo: true, folder: 'Pixel/Camera', isRead: true), {
      PhotoKind.videos,
      PhotoKind.capturedByMe,
    });
    expect(file('VID-1-WA0001.mp4', isVideo: true, folder: 'Pixel/WhatsApp Video', isRead: true), {
      PhotoKind.videos,
      PhotoKind.imports,
    });
  });

  test('photos that are only on the phone count, too', () {
    LocalAsset photo(String name, {AssetType type = AssetType.image, DateTime? taken, bool isLive = false}) =>
        LocalAsset(
          id: name,
          name: name,
          type: type,
          createdAt: taken ?? DateTime(2020),
          updatedAt: DateTime(2020),
          playbackStyle: isLive ? AssetPlaybackStyle.livePhoto : AssetPlaybackStyle.image,
          isEdited: false,
        );
    final found = kindsOnPhone([
      (asset: photo('VID_1.mp4', type: AssetType.video), folder: 'Camera', details: null),
      (asset: photo('1.jpg'), folder: 'Screenshots', details: null),
      (asset: photo('PXL_1.MP.jpg', isLive: true, taken: DateTime.now()), folder: 'Camera', details: null),
    ]);
    expect(found.map((kind, photos) => MapEntry(kind, photos.map((photo) => photo.id).toList())), {
      PhotoKind.videos: ['VID_1.mp4'],
      PhotoKind.screenshots: ['1.jpg'],
      PhotoKind.livePhotos: ['PXL_1.MP.jpg'],
      PhotoKind.capturedByMe: ['VID_1.mp4', 'PXL_1.MP.jpg'],
      PhotoKind.recentlySaved: ['PXL_1.MP.jpg'],
    });
  });

  test('the text says what a picture is', () {
    expect(CategoryRules.ofText('corner shop\nmilk 2.50\nbread 1.20\ntotal 3.70\ncash 5.00'), {PhotoKind.receipts});
    expect(CategoryRules.ofText([for (var i = 0; i < 40; i++) 'word'].join(' ')), {PhotoKind.documents});
    expect(CategoryRules.ofText('hotel sunrise\ntotal 184.50'), isEmpty);
  });

  test('identity documents', () {
    expect(
      CategoryRules.isIdentityDocument('p<utoeriksson<<anna<maria<<<<<<<<<<<<<<<<<<<\nl898902c36uto7408122'),
      isTrue,
    );
    expect(
      CategoryRules.isIdentityDocument('driving licence\nname a b\ndate of birth 1.2.2000\nvalid till 2040'),
      isTrue,
    );
    expect(CategoryRules.isIdentityDocument('father\'s name x\ndob: 1/2/2000\npermanent account number card'), isTrue);
    // a page about them, and a sign
    expect(CategoryRules.isIdentityDocument('passport date of birth nationality ${'word ' * 150}'), isFalse);
    expect(CategoryRules.isIdentityDocument('passport control this way please'), isFalse);
  });

  test('by the look: the best one counts, and nothing else may fit better', () {
    final found = CategoryRules.byLook(
      {
        PhotoKind.receipts: {1: 0.25, 2: 0.3, 3: 0.21},
        PhotoKind.documents: {1: 0.28, 4: 0.26},
      },
      [
        {2: 0.2, 4: 0.27},
      ],
    );
    expect(found, {1: PhotoKind.documents, 2: PhotoKind.receipts});
  });
}
