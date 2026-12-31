typedef FeaturedPhoto = ({int id, DateTime date, bool isFavorite});

/// Which photos "Featured Photos" shows, as on the iPhone (`FeaturedRules.swift`).
abstract final class FeaturedRules {
  static const most = 200;

  /// Below this, photos taken right after one another are shown too (a small library).
  static const few = 30;

  /// One of each burst, favourites first in line for half of the places. The same `seed` always gives the same photos (one
  /// deleted or added changes nothing else), another one others.
  static List<int> pick(Iterable<FeaturedPhoto> photos, {required String seed, int max = most}) {
    if (max <= 0) {
      return const [];
    }
    final kept = <FeaturedPhoto>[];
    final near = <FeaturedPhoto>[];
    for (final photo in photos.toList()..sort((a, b) => a.date.compareTo(b.date))) {
      final isNear = kept.isNotEmpty && photo.date.difference(kept.last.date) < const Duration(seconds: 45);
      (isNear && !photo.isFavorite ? near : kept).add(photo);
    }
    List<int> ranked(Iterable<FeaturedPhoto> list) {
      final ranks = {for (final photo in list) photo.id: _rank('drime-${photo.id}', seed)};
      return ranks.keys.toList()..sort((a, b) {
        final order = (ranks[a]! ^ _sign).compareTo(ranks[b]! ^ _sign);
        return order != 0 ? order : a.compareTo(b);
      });
    }

    final favorites = ranked(kept.where((photo) => photo.isFavorite));
    final others = ranked(kept.where((photo) => !photo.isFavorite));
    final places = max - others.length > max ~/ 2 ? max - others.length : max ~/ 2;
    final picked = favorites.take(places).toList();
    picked.addAll(others.take(max - picked.length));
    final least = few < max ? few : max;
    if (picked.length < least) {
      picked.addAll(ranked(near).take(least - picked.length));
    }
    return picked;
  }

  /// Like a photographed letter, form or menu
  static bool isTextHeavy(String text) => text.length >= 80 || text.split('\n').length >= 6;

  /// Numbers are compared as if they had no sign, as on the iPhone.
  static const _sign = 1 << 63;

  /// Looks random, but is the same at every start, and the same as on the iPhone.
  static int _rank(String id, String seed) {
    var hash = 0xcbf29ce484222325;
    for (final unit in '$seed$id'.codeUnits) {
      hash = (hash ^ unit) * 0x100000001b3;
    }
    hash = (hash ^ (hash >>> 30)) * 0xbf58476d1ce4e5b9;
    hash = (hash ^ (hash >>> 27)) * 0x94d049bb133111eb;
    return hash ^ (hash >>> 31);
  }
}
