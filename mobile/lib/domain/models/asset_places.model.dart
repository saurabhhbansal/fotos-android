/// What this phone holds of a photo or video
enum OnPhone { original, smallCopy, nothing }

/// What Drime holds of it
enum InDrime { safe, inTrash, missing }

/// Where a photo or video is, as the details show it
class AssetPlaces {
  final OnPhone phone;

  /// The size of what is on the phone; null when there is nothing, or it is not known
  final int? phoneBytes;

  final InDrime drime;

  /// A small copy stands beside the original, left over from an earlier Free Up Space
  final bool hasExtraCopy;

  const AssetPlaces({required this.phone, this.phoneBytes, required this.drime, this.hasExtraCopy = false});

  @override
  bool operator ==(Object other) =>
      other is AssetPlaces &&
      other.phone == phone &&
      other.phoneBytes == phoneBytes &&
      other.drime == drime &&
      other.hasExtraCopy == hasExtraCopy;

  @override
  int get hashCode => Object.hash(phone, phoneBytes, drime, hasExtraCopy);

  @override
  String toString() => 'AssetPlaces(${phone.name}, $phoneBytes, ${drime.name}, $hasExtraCopy)';
}
