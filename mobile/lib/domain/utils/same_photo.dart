/// A photo as far as it is known without reading it
typedef PhotoLook = ({String id, String name, bool isVideo, int? size, DateTime taken, bool isRead});

/// Which photos of this phone are probably those in Drime, by name and size or name and moment (`CatalogRules.swift` and
/// `BackupEngine.matchByNameAndSize` in the iPhone app). Good enough for showing and counting, never for removing anything.
abstract final class SamePhoto {
  static final _copy = RegExp(r'^(.+) \(\d+\)$');
  static final _edited = RegExp(r'^img_e(\d+)$');

  /// Without the ending, " (1)" and Apple's sign for an edited picture
  static String stem(String name) {
    final dot = name.lastIndexOf('.');
    var stem = (dot <= 0 ? name : name.substring(0, dot)).toLowerCase();
    stem = _copy.firstMatch(stem)?[1] ?? stem;
    final edited = _edited.firstMatch(stem);
    return edited == null ? stem : 'img_${edited[1]}';
  }

  /// Time zones that are not whole hours, in minutes
  static const _oddZones = [150, 210, 270, 330, 345, 390, 525, 570, 630, 765, 825];

  /// Within two seconds. Some apps store the local time as if it were UTC, so the difference of a real time zone counts too.
  static bool sameMoment(DateTime a, DateTime b) {
    const slack = 2000;
    const hour = 3600000;
    final distance = a.difference(b).inMilliseconds.abs();
    if (distance > 14 * hour + slack) {
      return false;
    }
    final rest = distance % hour;
    return rest <= slack ||
        rest >= hour - slack ||
        _oddZones.any((minutes) => (distance - minutes * 60000).abs() <= slack);
  }

  /// Photo of the phone → item in Drime. Each item is that of one photo at most, so that none is missing because of
  /// another one. When one of the phone was read already, its content is not the same as that of an item Drime knows the
  /// content of; for the others the same moment is not enough.
  static Map<String, String> match(Iterable<PhotoLook> phone, Iterable<PhotoLook> drime) {
    String named(PhotoLook photo) => '${photo.name.toLowerCase()}|${photo.isVideo}|${photo.size}';
    String called(PhotoLook photo) => '${stem(photo.name)}|${photo.isVideo}';

    final found = <String, String>{};
    final taken = <String>{};
    final byName = <String, List<PhotoLook>>{};
    final byStem = <String, List<PhotoLook>>{};
    for (final item in drime) {
      if ((item.size ?? 0) > 0) {
        (byName[named(item)] ??= []).add(item);
      }
      (byStem[called(item)] ??= []).add(item);
    }

    void look(PhotoLook photo, List<PhotoLook>? items) {
      if (found.containsKey(photo.id) || items == null) {
        return;
      }
      Duration distance(PhotoLook item) => item.taken.difference(photo.taken).abs();
      PhotoLook? best;
      for (final item in items) {
        if (!taken.contains(item.id) &&
            !(photo.isRead && item.isRead) &&
            (best == null || distance(item) < distance(best))) {
          best = item;
        }
      }
      if (best != null) {
        found[photo.id] = best.id;
        taken.add(best.id);
      }
    }

    for (final photo in phone) {
      if ((photo.size ?? 0) > 0) {
        look(photo, byName[named(photo)]);
      }
    }
    for (final photo in phone) {
      if (!photo.isRead) {
        look(photo, byStem[called(photo)]?.where((item) => sameMoment(item.taken, photo.taken)).toList());
      }
    }
    return found;
  }
}
