enum GroupAssetsBy { day, month, auto, none }

/// What All Photos shows, in the iPhone's order (`LibraryFilter`)
enum TimelineFilter {
  all,
  favorites,
  edited,
  capturedByMe(isKind: true),
  notInAlbum,
  photos,
  videos,
  screenshots(isKind: true),
  livePhotos(isKind: true),
  portrait(isKind: true);

  /// Whether it is told by the name, the folder or the camera (`PhotoKind`, kept in `PhotoKindEntity`)
  final bool isKind;
  const TimelineFilter({this.isKind = false});

  static const main = [all, favorites, edited, capturedByMe, notInAlbum];
  static const media = [photos, videos, screenshots, livePhotos, portrait];
}

enum HeaderType { none, month, day, monthAndDay }

enum SortAssetsBy { taken, uploaded }

class Bucket {
  final int assetCount;

  const Bucket({required this.assetCount});

  @override
  bool operator ==(covariant Bucket other) {
    return assetCount == other.assetCount;
  }

  @override
  int get hashCode => assetCount.hashCode;
}

class TimeBucket extends Bucket {
  final DateTime date;

  const TimeBucket({required this.date, required super.assetCount});

  @override
  bool operator ==(covariant TimeBucket other) {
    return super == other && date == other.date;
  }

  @override
  int get hashCode => super.hashCode ^ date.hashCode;
}
