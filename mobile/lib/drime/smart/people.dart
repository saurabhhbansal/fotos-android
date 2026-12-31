import 'dart:math';
import 'dart:typed_data';

import 'package:immich_mobile/drime/smart/face_groups.dart';
import 'package:immich_mobile/drime/smart/smart_reader.dart';

/// A face as it is kept
class KnownFace {
  final int id;

  /// The photo it is in
  final int photo;
  final double x;
  final double y;
  final double width;
  final double height;
  final double quality;
  final Float32List? vector;
  final String? person;

  /// Somebody said so, not this app
  final bool isManual;

  /// People it is not, as somebody said
  final Set<String> notPeople;

  const KnownFace({
    required this.id,
    required this.photo,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.quality,
    this.vector,
    this.person,
    this.isManual = false,
    this.notPeople = const {},
  });

  /// Belongs to somebody, or somebody said something about it
  bool get isPlaced => person != null || isManual || notPeople.isNotEmpty;

  SeenFace get seen => SeenFace(x: x, y: y, width: width, height: height, quality: quality, vector: vector);

  /// How well it stands for somebody on a small picture
  double get show => quality * min(1, width / 0.12);
}

class KnownPerson {
  final String id;
  final String name;
  final DateTime? birthDate;
  final bool isHidden;
  final bool isFavorite;

  /// The photo somebody chose as their picture
  final int? cover;

  /// Others who are not this person, as somebody said
  final Set<String> notPeople;
  final DateTime created;
  final DateTime changed;

  const KnownPerson({
    required this.id,
    required this.created,
    required this.changed,
    this.name = '',
    this.birthDate,
    this.isHidden = false,
    this.isFavorite = false,
    this.cover,
    this.notPeople = const {},
  });

  /// Somebody shaped it: never taken apart, never taken in by another one
  bool get isShaped => name.isNotEmpty || birthDate != null || isHidden || isFavorite || cover != null;
}

/// face → person, people that are new, people that became part of another one (from → into), and faces that are taken out
/// of a person first (face → that person)
typedef PeopleChanges = ({
  Map<int, String> given,
  List<String> made,
  Map<String, String> joined,
  Map<int, String> released,
});

/// Decides whose the new faces are, like `PeopleClusterer.swift` of the iPhone app:
/// 1. each person is described by several looks, not by one average,
/// 2. new faces are grouped among themselves first, then each group joins the person it clearly belongs to,
/// 3. groups that fit nobody and are in enough photos become new people without a name,
/// 4. people without a name who turn out to be somebody known join them.
/// What somebody did by hand is never undone.
class PeopleSorter {
  /// Raised with a new face model: then the groups are formed again once.
  static const model = 1;

  /// Photos needed for a new person
  static const minPhotos = 3;

  // likeness, measured for this model on the iPhone (docs/people-quality.md there)
  static const _link = 0.34;
  static const _join = 0.34;
  static const _lead = 0.05;
  static const _merge = 0.37;

  /// Below this a face does not resemble a person at all
  static const _different = 0.1;
  static const _pairExtra = 0.04;

  /// More faces of one person add nothing but time.
  static const _enough = 400;

  final String Function() newId;

  const PeopleSorter({required this.newId});

  /// [closed]: photos that are hidden or in the trash. They start nobody and add to nobody, but what somebody said on them
  /// counts, and two people who are on one of them are two.
  ///
  /// [isAnew]: groups nobody shaped are formed again, and faces that were put to a shaped person by the app and don't
  /// resemble them at all are let go.
  PeopleChanges sort(
    List<KnownFace> faces,
    List<KnownPerson> people, {
    Set<int> closed = const {},
    bool isAnew = false,
  }) {
    final hidden = {
      for (final person in people)
        if (person.isHidden) person.id,
    };
    final byPerson = <String, List<KnownFace>>{};
    final photosOf = <String, Set<int>>{};
    final pool = <KnownFace>[];
    final released = <int, String>{};
    final shaped = _shaped(faces, people);
    for (final face in faces) {
      final isOpen = !closed.contains(face.photo);
      if (face.person case final person?) {
        if (isAnew && isOpen && !face.isManual && face.vector != null && !shaped.contains(person)) {
          released[face.id] = person;
          pool.add(face);
          continue;
        }
        photosOf.putIfAbsent(person, () => {}).add(face.photo);
        if (isOpen && face.vector != null) {
          byPerson.putIfAbsent(person, () => []).add(face);
        }
      } else if (isOpen && !face.isManual && face.vector != null) {
        pool.add(face);
      }
    }
    if (isAnew) {
      for (final MapEntry(key: person, value: own) in byPerson.entries) {
        if (!shaped.contains(person) || hidden.contains(person)) {
          continue;
        }
        final out = _strangers(own);
        for (final face in out) {
          released[face.id] = person;
          pool.add(face);
          photosOf[person]!.remove(face.photo);
        }
        own.removeWhere((face) => released.containsKey(face.id));
      }
      pool.sort((a, b) => a.id.compareTo(b.id));
    }
    final looks = {
      for (final MapEntry(key: id, value: own) in byPerson.entries)
        if (own.isNotEmpty) id: looksOf(own),
    };
    final given = <int, String>{};
    final made = <String>[];

    final groups = FaceGrouping.groups(
      [for (final face in pool) face.vector!],
      [for (final face in pool) face.photo],
      threshold: _link,
      pairExtra: _pairExtra,
    );
    final fits = <({int group, String person, double score})>[];
    for (final (index, group) in groups.indexed) {
      final not = {for (final member in group.members) ...pool[member].notPeople, ...hidden};
      final scores = [
        for (final MapEntry(key: id, value: own) in looks.entries)
          if (!not.contains(id)) (person: id, score: own.map(group.likeness).reduce(max)),
      ]..sort((a, b) => a.score != b.score ? b.score.compareTo(a.score) : a.person.compareTo(b.person));
      if (scores.isNotEmpty &&
          scores.first.score >= _join &&
          (scores.length == 1 || scores.first.score - scores[1].score >= _lead)) {
        fits.add((group: index, person: scores.first.person, score: scores.first.score));
      }
    }
    fits.sort((a, b) => a.score != b.score ? b.score.compareTo(a.score) : a.group.compareTo(b.group));
    final taken = <int>{};
    for (final fit in fits) {
      final members = groups[fit.group].members;
      final photos = photosOf[fit.person]!;
      final free = members.where((member) => !photos.contains(pool[member].photo)).toList();
      // mostly in photos this person is already in: somebody else who looks alike
      if (free.length * 2 <= members.length) {
        continue;
      }
      taken.add(fit.group);
      for (final member in free) {
        given[pool[member].id] = fit.person;
        photos.add(pool[member].photo);
      }
    }
    final rest = [
      for (final (index, group) in groups.indexed)
        if (!taken.contains(index) && group.photos.length >= minPhotos) group,
    ]..sort((a, b) => a.count != b.count ? b.count.compareTo(a.count) : a.members.first.compareTo(b.members.first));
    final kept = <String>{};
    for (final group in rest) {
      // formed anew, a group stays the person most of it was before
      final not = {for (final member in group.members) ...pool[member].notPeople};
      final votes = <String, int>{};
      for (final member in group.members) {
        if (released[pool[member].id] case final before? when !shaped.contains(before)) {
          votes.update(before, (count) => count + 1, ifAbsent: () => 1);
        }
      }
      // people in the background of an event are nobody's album
      if (votes.isNotEmpty || group.members.any((member) => pool[member].width >= 0.04)) {
        final old =
            (votes.entries.where((vote) => !kept.contains(vote.key) && !not.contains(vote.key)).toList()
                  ..sort((a, b) => a.value != b.value ? b.value.compareTo(a.value) : a.key.compareTo(b.key)))
                .firstOrNull
                ?.key;
        final id = old ?? newId();
        if (old == null) {
          made.add(id);
        }
        kept.add(id);
        photosOf.putIfAbsent(id, () => {}).addAll(group.photos);
        looks[id] = [group];
        for (final member in group.members) {
          given[pool[member].id] = id;
        }
      }
    }
    return (
      given: given,
      made: made,
      joined: _joined(faces, people, shaped, {...made, ...kept}, looks, photosOf, closed),
      released: released,
    );
  }

  /// Those somebody shaped by hand: never taken apart, never taken in by another one
  static Set<String> _shaped(List<KnownFace> faces, List<KnownPerson> people) => {
    for (final person in people)
      if (person.isShaped) person.id,
    for (final face in faces)
      if (face.isManual) ?face.person,
  };

  /// Faces the app put to somebody they don't resemble at all. The person is the biggest look and whatever somebody
  /// confirmed.
  static List<KnownFace> _strangers(List<KnownFace> faces) {
    if (faces.length < 4 || faces.length > 6000) {
      return const [];
    }
    final groups = FaceGrouping.groups(
      [for (final face in faces) face.vector!],
      List.generate(faces.length, (i) => i),
      threshold: _link,
    );
    final biggest = groups.reduce((a, b) => b.count > a.count ? b : a);
    if (groups.length < 2 || biggest.count < 3) {
      return const [];
    }
    final core = [
      for (final group in groups)
        if (identical(group, biggest) || group.members.any((member) => faces[member].isManual)) group,
    ];
    return [
      for (final group in groups)
        if (!core.any((own) => own.likeness(group) >= _different))
          for (final member in group.members)
            if (!faces[member].isManual) faces[member],
    ];
  }

  /// A look needs a few faces: a single wrong face must not bring in its friends.
  static List<FaceGroup> looksOf(List<KnownFace> faces) {
    final some = faces.length <= _enough
        ? faces
        : (faces.toList()..sort((a, b) => a.isManual != b.isManual ? (a.isManual ? -1 : 1) : b.show.compareTo(a.show)))
              .take(_enough)
              .toList();
    final groups = FaceGrouping.groups(
      [for (final face in some) face.vector!],
      // each its own photo: they are known to be one person
      List.generate(some.length, (i) => i),
      threshold: _link,
    );
    final needed = some.length < minPhotos ? 1 : max(2, some.length ~/ 25);
    final good = groups.where((g) => g.count >= needed || g.members.any((member) => some[member].isManual)).toList();
    return good.isEmpty ? groups : good;
  }

  static Map<String, String> _joined(
    List<KnownFace> faces,
    List<KnownPerson> people,
    Set<String> shaped,
    Set<String> made,
    Map<String, List<FaceGroup>> looks,
    Map<String, Set<int>> photosOf,
    Set<int> closed,
  ) {
    final named = {
      for (final person in people)
        if (person.name.isNotEmpty) person.id,
    };
    final hidden = {
      for (final person in people)
        if (person.isHidden) person.id,
    };
    final refused = <String, Set<String>>{};
    for (final person in people) {
      for (final other in person.notPeople) {
        refused.putIfAbsent(person.id, () => {}).add(other);
        refused.putIfAbsent(other, () => {}).add(person.id);
      }
    }
    for (final face in faces) {
      if (face.person case final person? when face.notPeople.isNotEmpty) {
        refused.putIfAbsent(person, () => {}).addAll(face.notPeople);
        for (final other in face.notPeople) {
          refused.putIfAbsent(other, () => {}).add(person);
        }
      }
    }
    final loose = {
      for (final person in people)
        if (!shaped.contains(person.id) && looks.containsKey(person.id)) person.id,
      ...made,
    };
    final pairs = <({String into, String from, double score})>[];
    for (final from in loose) {
      final fits = [
        for (final MapEntry(key: into, value: own) in looks.entries)
          if (into != from && !hidden.contains(into) && !(refused[from]?.contains(into) ?? false))
            if (likeness(looks[from]!, own) case final score when score >= _merge)
              (into: into, from: from, score: score),
      ]..sort((a, b) => b.score.compareTo(a.score));
      final known = fits.where((fit) => named.contains(fit.into)).toList();
      // two with names look like it (brothers, say): not for the app to decide
      if (known.length > 1 && known[0].score - known[1].score < _lead) {
        continue;
      }
      int size(String person) => photosOf[person]?.where((photo) => !closed.contains(photo)).length ?? 0;
      pairs.addAll(
        fits.where(
          (fit) =>
              named.contains(fit.into) ||
              size(fit.into) > size(from) ||
              (size(fit.into) == size(from) && fit.into.compareTo(from) < 0),
        ),
      );
    }
    pairs.sort((a, b) => a.score != b.score ? b.score.compareTo(a.score) : a.from.compareTo(b.from));
    final joined = <String, String>{};
    final touched = <String>{};
    for (final (:into, :from, score: _) in pairs) {
      // one that changed is looked at again the next time
      if (touched.contains(into) || touched.contains(from) || photosOf[into]!.any(photosOf[from]!.contains)) {
        continue;
      }
      touched.addAll([into, from]);
      joined[from] = into;
    }
    return joined;
  }

  /// How alike the most alike looks of two people are
  static double likeness(List<FaceGroup> a, List<FaceGroup> b) => [
    for (final one in a)
      for (final other in b) one.likeness(other),
  ].fold(-1, max);
}
