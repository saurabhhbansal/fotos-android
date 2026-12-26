import 'dart:math';
import 'dart:typed_data';

import 'package:immich_mobile/drime/smart/face_groups.dart';
import 'package:immich_mobile/drime/smart/people.dart';

typedef PeopleLook = ({int photos, double fit, String? near, double? nearFit, List<int> examples});

/// `look`: index in the looks of the person; null: like none of them. `fit`: likeness to the biggest look; null: nothing to
/// compare. `near`: inside the group another person it resembles, of a missing one the person it is with now.
typedef PeopleRow = ({int photo, int? look, double? fit, String? near, double? nearFit, bool isConfirmed});

class PeopleReview {
  final List<PeopleLook> looks = [];

  /// Photos of the group, worst first
  List<PeopleRow> inside = [];

  /// Photos elsewhere that may show this person, best first
  List<PeopleRow> missing = [];

  /// Who may be the same person, most alike first
  List<({String person, double fit})> alike = [];
}

/// How well the faces of each person hang together, so that an assistant can help to tidy up (`PeopleFit.swift`). Only
/// numbers come out of this, never what describes a face. It changes nothing.
abstract final class PeopleFit {
  // measured for this model on the iPhone, see [PeopleSorter]
  static const link = 0.34;
  static const lead = 0.05;

  /// Below this two faces are hardly the same person
  static const suggest = 0.22;

  /// Finer than for grouping: here two people in one group should come apart.
  static const _finer = 0.08;
  static const _maxFaces = 3000;
  static const _maxLooks = 20;
  static const _maxMissing = 300;
  static const _examples = 6;

  /// [people]: who may be seen. Faces of [hidden] ones are left out; everybody else's count as nobody's.
  static Map<String, PeopleReview> review(List<KnownFace> faces, Set<String> people, Set<String> hidden) {
    final mine = <String, List<KnownFace>>{};
    final free = <KnownFace>[];
    for (final face in faces) {
      if (people.contains(face.person)) {
        (mine[face.person!] ??= []).add(face);
      } else if (!hidden.contains(face.person) && face.vector != null) {
        free.add(face);
      }
    }
    final ids = mine.keys.toList()..sort();
    final out = {for (final id in ids) id: PeopleReview()};

    // the looks of everybody
    final centers = <({String person, int look, int count, Float32List mean})>[];
    final main = <String, ({Float32List sum, int count, Set<int> members})>{};
    final lookOf = <int, int>{};
    for (final id in ids) {
      var own = mine[id]!.where((face) => face.vector != null).toList();
      if (own.length > _maxFaces) {
        own = (own..sort((a, b) => b.show.compareTo(a.show))).sublist(0, _maxFaces);
      }
      if (own.isEmpty) {
        continue;
      }
      final groups = FaceGrouping.groups(
        [for (final face in own) face.vector!],
        [for (final (i, _) in own.indexed) i],
        threshold: link + _finer,
      )..sort((a, b) => a.count != b.count ? b.count.compareTo(a.count) : a.members.first.compareTo(b.members.first));
      final kept = [
        for (final (i, group) in groups.indexed)
          if (i == 0 || group.count >= 3) group,
      ].take(_maxLooks).toList();
      main[id] = (
        sum: kept.first.sum,
        count: kept.first.count,
        members: {for (final member in kept.first.members) own[member].id},
      );
      for (final (look, group) in kept.indexed) {
        final mean = Float32List.fromList([for (final value in group.sum) value / group.count]);
        centers.add((person: id, look: look, count: group.count, mean: mean));
        final order = [
          for (final member in group.members) (photo: own[member].photo, fit: dot(own[member].vector!, mean)),
        ]..sort((a, b) => a.fit != b.fit ? b.fit.compareTo(a.fit) : a.photo.compareTo(b.photo));
        final some = min(_examples, order.length);
        out[id]!.looks.add((
          photos: 0,
          fit: look == 0 ? 1 : group.likeness(kept.first),
          near: null,
          nearFit: null,
          // from the most typical one to the least
          examples: {
            for (var i = 0; i < some; i++) order[some == 1 ? 0 : i * (order.length - 1) ~/ (some - 1)].photo,
          }.toList(),
        ));
        for (final member in group.members) {
          lookOf[own[member].id] = look;
        }
      }
    }

    List<double> against(Float32List vector) => [for (final center in centers) dot(vector, center.mean)];
    ({String person, double fit})? nearest(List<double> row, String not) {
      ({String person, double fit})? best;
      for (final (i, center) in centers.indexed) {
        if (center.person != not && row[i] >= suggest && row[i] > (best?.fit ?? -1)) {
          best = (person: center.person, fit: row[i]);
        }
      }
      return best;
    }

    final rows = [for (final center in centers) against(center.mean)];
    for (final (i, center) in centers.indexed) {
      final near = nearest(rows[i], center.person);
      final look = out[center.person]!.looks[center.look];
      out[center.person]!.looks[center.look] = (
        photos: 0,
        fit: look.fit,
        near: near?.person,
        nearFit: near?.fit,
        examples: look.examples,
      );
    }

    // Looks that speak for the person: the biggest one, and those that resemble it more than anybody else. One of somebody
    // who is there by mistake must not call in the rest of theirs.
    final speaks = [
      for (final center in centers)
        switch (out[center.person]!.looks[center.look]) {
          final look => center.look == 0 || look.fit >= suggest && look.fit >= (look.nearFit ?? -1),
        },
    ];
    for (final id in ids) {
      final alike = <String, double>{};
      for (final (i, center) in centers.indexed) {
        for (final (j, other) in centers.indexed) {
          if (center.person == id && other.person != id && speaks[i] && speaks[j] && rows[i][j] >= suggest) {
            alike.update(other.person, (fit) => max(fit, rows[i][j]), ifAbsent: () => rows[i][j]);
          }
        }
      }
      out[id]!.alike = ([
        for (final MapEntry(:key, :value) in alike.entries) (person: key, fit: value),
      ]..sort((a, b) => a.fit != b.fit ? b.fit.compareTo(a.fit) : a.person.compareTo(b.person))).take(10).toList();
    }

    final photos = {
      for (final id in ids) id: {for (final face in mine[id]!) face.photo},
    };
    // offers a face to those it resembles about as much as anybody
    void offer(KnownFace face, List<double> row, double own, double? fit) {
      if (face.isManual) {
        return;
      }
      final best = <String, ({int look, double fit})>{};
      var top = own;
      for (final (i, center) in centers.indexed) {
        if (speaks[i] && center.person != face.person && row[i] >= suggest) {
          if (row[i] > (best[center.person]?.fit ?? -1)) {
            best[center.person] = (look: center.look, fit: row[i]);
          }
          top = max(top, row[i]);
        }
      }
      best.forEach((person, match) {
        if (match.fit >= top - lead && !face.notPeople.contains(person) && !photos[person]!.contains(face.photo)) {
          out[person]!.missing.add((
            photo: face.photo,
            look: match.look,
            fit: match.fit,
            near: people.contains(face.person) ? face.person : null,
            nearFit: fit,
            isConfirmed: false,
          ));
        }
      });
    }

    for (final id in ids) {
      final list = <PeopleRow>[];
      for (final face in mine[id]!) {
        final vector = face.vector;
        final biggest = main[id];
        if (vector == null || biggest == null) {
          list.add((photo: face.photo, look: null, fit: null, near: null, nearFit: null, isConfirmed: face.isManual));
          continue;
        }
        final row = against(vector);
        final itself = dot(vector, vector);
        ({int look, double fit})? own;
        for (final (i, center) in centers.indexed) {
          if (center.person == id) {
            // not compared with itself
            final fit = lookOf[face.id] != center.look
                ? row[i]
                : center.count == 1
                ? -1.0
                : (row[i] * center.count - itself) / (center.count - 1);
            if (fit > (own?.fit ?? -1)) {
              own = (look: center.look, fit: fit);
            }
          }
        }
        final isInMain = biggest.members.contains(face.id);
        final others = isInMain ? biggest.count - 1 : biggest.count;
        final fit = others == 0 ? null : (dot(vector, biggest.sum) - (isInMain ? itself : 0)) / others;
        final near = nearest(row, id);
        list.add((
          photo: face.photo,
          look: lookOf[face.id] ?? (own != null && own.fit >= link ? own.look : null),
          fit: fit,
          near: near?.person,
          nearFit: near?.fit,
          isConfirmed: face.isManual,
        ));
        offer(face, row, own?.fit ?? -1, fit);
      }
      out[id]!.inside = _once(
        list..sort((a, b) {
          final (x, y) = (a.fit ?? 2, b.fit ?? 2);
          return x != y ? x.compareTo(y) : a.photo.compareTo(b.photo);
        }),
      );
    }
    for (final face in free) {
      offer(face, against(face.vector!), -1, null);
    }
    for (final id in ids) {
      final review = out[id]!;
      for (final (i, look) in review.looks.indexed) {
        review.looks[i] = (
          photos: review.inside.where((row) => row.look == i).length,
          fit: look.fit,
          near: look.near,
          nearFit: look.nearFit,
          examples: look.examples,
        );
      }
      review.missing = _once(
        review.missing..sort((a, b) => a.fit != b.fit ? b.fit!.compareTo(a.fit!) : a.photo.compareTo(b.photo)),
      ).take(_maxMissing).toList();
    }
    return out;
  }

  /// Each photo once
  static List<PeopleRow> _once(List<PeopleRow> rows) {
    final seen = <int>{};
    return rows.where((row) => seen.add(row.photo)).toList();
  }
}
