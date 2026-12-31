/// What Hide took off this phone. (The index is stored: add new ones at the end.)
enum HiddenForm { original, smallCopy }

/// A photo or video that left this phone because Drime has it, as it was here
class FreedAsset {
  /// Its ID on this phone. For a small copy of an earlier version, which kept no record: `copy:` and the ID of the copy
  final String id;
  final String remoteId;
  final String checksum;
  final String name;

  /// The phone album it was in
  final String? albumId;
  final String? albumName;
  final DateTime takenAt;

  /// null when it is not known (see [id])
  final DateTime? freedAt;

  /// The small copy that took its place, by its ID in the phone's photos, and its size in bytes
  final String? copyId;
  final int? copySize;
  final HiddenForm? hidden;

  const FreedAsset({
    required this.id,
    required this.remoteId,
    required this.checksum,
    required this.name,
    this.albumId,
    this.albumName,
    required this.takenAt,
    this.freedAt,
    this.copyId,
    this.copySize,
    this.hidden,
  });

  @override
  bool operator ==(Object other) =>
      other is FreedAsset &&
      other.id == id &&
      other.remoteId == remoteId &&
      other.checksum == checksum &&
      other.name == name &&
      other.albumId == albumId &&
      other.albumName == albumName &&
      other.takenAt == takenAt &&
      other.freedAt == freedAt &&
      other.copyId == copyId &&
      other.copySize == copySize &&
      other.hidden == hidden;

  @override
  int get hashCode =>
      Object.hash(id, remoteId, checksum, name, albumId, albumName, takenAt, freedAt, copyId, copySize, hidden);
}
