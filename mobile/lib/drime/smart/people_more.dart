import 'package:immich_mobile/drime/smart/face_groups.dart';
import 'package:immich_mobile/drime/smart/people.dart';

/// A face nobody has, or somebody else's group ([person]), that may be the person as well. [face] is the one to show.
typedef PersonMatch = ({int face, String? person, int photos, double score});

/// A few people who are often in photos together. `id`: of one that somebody made, else [PeopleTogether.key]
typedef PeopleGroup = ({String id, List<String> people, String? name});

/// What is worth asking about somebody (`PeopleSuggestions` of the iPhone app)
abstract final class PeopleMore {
  /// Below this two faces are hardly the same person.
  static const _suggest = 0.22;
  static const _enough = 60;

  static Map<String, List<FaceGroup>> _looks(Iterable<KnownFace> faces) {
    final byPerson = <String, List<KnownFace>>{};
    for (final face in faces) {
      if (face.person case final person? when face.vector != null) {
        (byPerson[person] ??= []).add(face);
      }
    }
    return {for (final MapEntry(key: id, value: own) in byPerson.entries) id: PeopleSorter.looksOf(own)};
  }

  /// Others who may be [person], most alike first
  static List<({String person, double score})> alike(String person, List<KnownFace> faces) {
    final looks = _looks(faces);
    final mine = looks[person];
    return mine == null
        ? const []
        : ([
            for (final MapEntry(key: other, value: theirs) in looks.entries)
              if (other != person) (person: other, score: PeopleSorter.likeness(mine, theirs)),
          ]..sort((a, b) => a.score != b.score ? b.score.compareTo(a.score) : a.person.compareTo(b.person)));
  }

  /// Everything to ask for "Review more photos", most alike first. [faces]: only those on photos that are shown
  static List<PersonMatch> review(String person, List<KnownFace> faces, List<KnownPerson> people) {
    final known = {for (final person in people) person.id: person};
    final me = known[person];
    if (me == null) {
      return const [];
    }
    final photos = <String, Set<int>>{};
    final best = <String, KnownFace>{};
    for (final face in faces) {
      if (face.person case final id?) {
        (photos[id] ??= {}).add(face.photo);
        if (best[id] == null || face.show > best[id]!.show) {
          best[id] = face;
        }
      }
    }
    final mine = photos[person] ?? const {};
    final looks = PeopleSorter.looksOf([
      for (final face in faces)
        if (face.person == person && face.vector != null) face,
    ]);
    final matches = <PersonMatch>[
      for (final face in faces)
        if (face.person == null &&
            face.vector != null &&
            !mine.contains(face.photo) &&
            !face.notPeople.contains(person))
          if (PeopleSorter.likeness([
                FaceGroup([0], face.vector!, {face.photo}),
              ], looks)
              case final score when score >= _suggest)
            (face: face.id, person: null, photos: 1, score: score),
    ];
    for (final (person: id, :score) in alike(person, faces)) {
      final other = known[id];
      final theirs = photos[id];
      if (score < _suggest || other == null || theirs == null) {
        continue;
      }
      final isNobodyElse = other.name.isEmpty || me.name.isEmpty || other.name == me.name;
      // side by side in photos: two people (once may be a mirror or a collage)
      final both = theirs.intersection(mine).length;
      if (!other.isHidden &&
          !me.notPeople.contains(id) &&
          !other.notPeople.contains(person) &&
          isNobodyElse &&
          (both == 0 || theirs.length > 4 && both * 10 <= theirs.length)) {
        matches.add((face: best[id]!.id, person: id, photos: theirs.length, score: score));
      }
    }
    return (matches..sort((a, b) => a.score != b.score ? b.score.compareTo(a.score) : a.face.compareTo(b.face)))
        .take(_enough)
        .toList();
  }

  static String key(Iterable<String> people) => (people.toList()..sort()).join('+');

  /// Named people who are in at least ten photos with nobody else named, the most frequent first
  static List<List<String>> together(List<KnownFace> faces, List<KnownPerson> people) {
    final named = {
      for (final person in people)
        if (person.name.isNotEmpty && !person.isHidden) person.id,
    };
    final on = <int, Set<String>>{};
    for (final face in faces) {
      if (named.contains(face.person)) {
        (on[face.photo] ??= {}).add(face.person!);
      }
    }
    final counts = <String, int>{};
    for (final people in on.values) {
      if (people.length >= 2 && people.length <= 5) {
        counts.update(key(people), (count) => count + 1, ifAbsent: () => 1);
      }
    }
    final often = [
      for (final group in counts.entries)
        if (group.value >= 10) group,
    ]..sort((a, b) => a.value != b.value ? b.value.compareTo(a.value) : a.key.compareTo(b.key));
    return [for (final group in often.take(8)) group.key.split('+')];
  }
}
