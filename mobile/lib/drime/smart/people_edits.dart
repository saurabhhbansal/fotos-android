import 'package:immich_mobile/drime/smart/face_groups.dart';
import 'package:immich_mobile/drime/smart/people.dart';
import 'package:immich_mobile/drime/smart/people_fit.dart';

/// Which face an assistant means when it only says "this person is on that photo" (`PeopleEdits.swift`)
abstract final class PeopleEdits {
  static const noFace = 'No face was recognised in these items.';
  static const someoneElse = 'The faces there belong to other people. Say from whom (from_person).';
  static const unclear = 'Several unknown faces in the item, and it is not clear which one is meant.';
  static const ownerSaidNo = 'The owner said this is somebody else.';

  /// Faces of nobody an assistant knows. [listed]: the people it can see
  static bool isUnknown(KnownFace face, Set<String> listed, Set<String> hidden) =>
      face.person == null || !listed.contains(face.person) && !hidden.contains(face.person);

  /// The face of [person] on each photo. Of several unknown ones the one that clearly looks like them, else none.
  static ({List<int> chosen, int already, Map<String, int> refused}) choose(
    List<KnownFace> all,
    List<int> photos,
    String person, {
    required Set<String> listed,
    required Set<String> hidden,
    String? from,
  }) {
    final byPhoto = <int, List<KnownFace>>{};
    for (final face in all) {
      (byPhoto[face.photo] ??= []).add(face);
    }
    final chosen = <KnownFace>[];
    final open = <List<KnownFace>>[];
    final refused = <String, int>{};
    void refuse(String why) => refused.update(why, (count) => count + 1, ifAbsent: () => 1);
    var already = 0;
    for (final photo in photos) {
      final faces = byPhoto[photo] ?? const <KnownFace>[];
      final free = faces.where((face) => from == null ? isUnknown(face, listed, hidden) : face.person == from).toList();
      final may = free.where((face) => !face.notPeople.contains(person)).toList();
      if (faces.isEmpty) {
        refuse(noFace);
      } else if (faces.any((face) => face.person == person)) {
        already++;
      } else if (free.isEmpty) {
        refuse(someoneElse);
      } else if (may.isEmpty) {
        refuse(ownerSaidNo);
      } else if (free.length == 1) {
        chosen.add(may.single);
      } else {
        open.add(may);
      }
    }
    if (open.isNotEmpty) {
      final known = [
        for (final face in [...all.where((face) => face.person == person), ...chosen])
          if (face.vector != null) face,
      ];
      final looks = FaceGrouping.groups(
        [for (final face in known) face.vector!],
        [for (final (i, _) in known.indexed) i],
        threshold: PeopleFit.link,
      );
      for (final faces in open) {
        final fits = [
          for (final face in faces)
            (
              face: face,
              fit: face.vector == null
                  ? -1.0
                  : looks.fold(-1.0, (best, look) {
                      final fit = dot(look.sum, face.vector!) / look.count;
                      return fit > best ? fit : best;
                    }),
            ),
        ]..sort((a, b) => b.fit.compareTo(a.fit));
        if (fits.first.fit >= PeopleFit.link && (fits.length == 1 || fits.first.fit - fits[1].fit >= PeopleFit.lead)) {
          chosen.add(fits.first.face);
        } else {
          refuse(unclear);
        }
      }
    }
    return (chosen: [for (final face in chosen) face.id], already: already, refused: refused);
  }
}
