import 'dart:typed_data';

import 'package:immich_mobile/drime/smart/face_groups.dart';
import 'package:immich_mobile/drime/smart/smart_brain.dart';
import 'package:immich_mobile/drime/smart/smart_store.dart';

/// Words for what is on a picture, so that an assistant can find it without looking at it. The iPhone has them from the
/// system; here each picture is compared with these words.
class AgentLabels {
  static const words = [
    'beach',
    'sea',
    'lake',
    'river',
    'waterfall',
    'swimming pool',
    'mountain',
    'snow',
    'forest',
    'tree',
    'flower',
    'garden',
    'park',
    'field',
    'desert',
    'sky',
    'cloud',
    'sunset',
    'night',
    'moon',
    'fireworks',
    'rainbow',
    'city',
    'street',
    'building',
    'skyscraper',
    'house',
    'bridge',
    'tower',
    'castle',
    'church',
    'temple',
    'mosque',
    'statue',
    'museum',
    'market',
    'shop',
    'restaurant',
    'cafe',
    'bar',
    'kitchen',
    'bedroom',
    'bathroom',
    'living room',
    'office',
    'classroom',
    'hospital',
    'airport',
    'train station',
    'stadium',
    'playground',
    'car',
    'motorcycle',
    'bicycle',
    'bus',
    'train',
    'airplane',
    'boat',
    'truck',
    'dog',
    'cat',
    'bird',
    'horse',
    'cow',
    'fish',
    'insect',
    'butterfly',
    'elephant',
    'monkey',
    'baby',
    'child',
    'group of people',
    'crowd',
    'portrait',
    'selfie',
    'wedding',
    'birthday party',
    'birthday cake',
    'christmas tree',
    'concert',
    'dancing',
    'graduation',
    'festival',
    'food',
    'pizza',
    'burger',
    'salad',
    'dessert',
    'ice cream',
    'bread',
    'fruit',
    'coffee',
    'drink',
    'beer',
    'wine',
    'football',
    'cricket',
    'basketball',
    'tennis',
    'swimming',
    'running',
    'hiking',
    'skiing',
    'gym',
    'camping',
    'computer',
    'phone',
    'television',
    'book',
    'document',
    'receipt',
    'handwriting',
    'whiteboard',
    'map',
    'poster',
    'drawing',
    'painting',
    'toy',
    'clothes',
    'shoes',
    'jewellery',
    'watch',
    'furniture',
    'plant',
    'tool',
    'medicine',
    'money',
    'ticket',
    'qr code',
    'screenshot',
  ];

  // see [SmartStore.like]
  static const _minimum = 0.22;
  static const _window = 0.03;
  static const _most = 5;

  List<Float32List>? _vectors;
  final Map<int, List<String>> _known = {};

  /// Those that fit, best first. A picture is looked up once.
  Future<Map<int, List<String>>> of(Iterable<int> entries, SmartStore store, SmartLooker looker) async {
    final all = entries.toList();
    if (all.every((entry) => _known.containsKey(entry) || store.vector(entry) == null)) {
      return _known;
    }
    final vectors = _vectors ??= [
      for (final word in words)
        switch (await looker.sentence('a photo of a $word')) {
          final vector? => vector,
          // no model: no words
          null => Float32List(0),
        },
    ];
    for (final (count, entry) in all.indexed) {
      if (count % 200 == 199) {
        // the app asks this server for pictures meanwhile
        await Future<void>.delayed(Duration.zero);
      }
      if (_known.containsKey(entry)) {
        continue;
      }
      final picture = store.vector(entry);
      if (picture == null) {
        continue;
      }
      final scores = [for (final (i, vector) in vectors.indexed) (word: words[i], score: dot(picture, vector))]
        ..sort((a, b) => b.score.compareTo(a.score));
      _known[entry] = [
        for (final (:word, :score) in scores.take(_most))
          if (score >= _minimum && score >= scores.first.score - _window) word,
      ];
    }
    return _known;
  }
}
