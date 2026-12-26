import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart';

/// Faces that look alike. The average likeness of all pairs between two groups only needs the sum of each one's
/// vectors.
class FaceGroup {
  List<int> members;
  Float32List sum;
  Set<int> photos;

  FaceGroup(this.members, this.sum, this.photos);

  int get count => members.length;

  double likeness(FaceGroup other) => dot(sum, other.sum) / (count * other.count);
}

double dot(Float32List a, Float32List b) {
  final n = min(a.length, b.length) >> 2;
  final x = Float32x4List.sublistView(a, 0, n << 2);
  final y = Float32x4List.sublistView(b, 0, n << 2);
  var sum = Float32x4.zero();
  for (var i = 0; i < n; i++) {
    sum += x[i] * y[i];
  }
  return sum.x + sum.y + sum.z + sum.w;
}

/// Puts the two most alike groups together, again and again, as long as the average likeness of all their pairs is high
/// enough: one lookalike never chains two people together, and two faces of one photo are never the same person. The
/// iPhone app does the same (`FaceGrouping.swift`), after Apple's published design for Photos.
class FaceGrouping {
  /// Links kept for each face while the first groups form; later rounds compare whole groups, so none is missed.
  static const _links = 24;

  final double threshold;

  /// Two single faces need this much more: one pair says less than an average.
  final double pairExtra;
  final List<FaceGroup> _groups;
  final List<int> _version;
  final List<Set<int>> _near;
  late final _queue = PriorityQueue<_Link>((a, b) {
    final order = b.score.compareTo(a.score);
    return order != 0 ? order : (a.a != b.a ? a.a.compareTo(b.a) : a.b.compareTo(b.b));
  });

  FaceGrouping._(List<Float32List> vectors, List<int> photos, this.threshold, this.pairExtra)
    : _groups = [
        for (final (i, vector) in vectors.indexed) FaceGroup([i], vector, {photos[i]}),
      ],
      _version = List.filled(vectors.length, 0),
      _near = [for (final _ in vectors) {}];

  /// [photos]: the photo each face is in
  static List<FaceGroup> groups(
    List<Float32List> vectors,
    List<int> photos, {
    required double threshold,
    double pairExtra = 0,
  }) {
    final grouping = FaceGrouping._(vectors, photos, threshold, pairExtra).._run(vectors, photos);
    return [for (final i in grouping._alive()) grouping._groups[i]..members.sort()];
  }

  List<int> _alive() => [
    for (var i = 0; i < _groups.length; i++)
      if (_groups[i].members.isNotEmpty) i,
  ];

  void _run(List<Float32List> vectors, List<int> photos) {
    // the closest ones of each
    final best = [for (final _ in vectors) <(int, double)>[]];
    void note(int i, int j, double score) {
      final list = best[i];
      if (list.length == _links && score <= list.last.$2) {
        return;
      }
      var at = list.indexWhere((other) => other.$2 < score);
      if (at < 0) {
        at = list.length;
      }
      list.insert(at, (j, score));
      if (list.length > _links) {
        list.removeLast();
      }
    }

    for (var i = 0; i < vectors.length; i++) {
      for (var j = i + 1; j < vectors.length; j++) {
        final score = dot(vectors[i], vectors[j]);
        if (score >= threshold && photos[i] != photos[j]) {
          note(i, j, score);
          note(j, i, score);
        }
      }
    }
    _merge([
      for (final (i, list) in best.indexed)
        for (final (j, _) in list) (min(i, j), max(i, j)),
    ]);
    // whole groups against everything, until nothing changes
    for (var round = 0; round < 4; round++) {
      final all = _alive();
      final links = <(int, int)>[
        for (final a in all)
          if (_groups[a].count > 1)
            for (final b in all)
              if (a != b && _groups[a].likeness(_groups[b]) >= threshold) (min(a, b), max(a, b)),
      ];
      if (links.isEmpty || !_merge(links)) {
        return;
      }
    }
  }

  bool _merge(List<(int, int)> links) {
    _queue.clear();
    for (final near in _near) {
      near.clear();
    }
    for (final (a, b) in links) {
      if (_near[a].add(b)) {
        _near[b].add(a);
        _offer(a, b);
      }
    }
    var any = false;
    while (_queue.isNotEmpty) {
      final link = _queue.removeFirst();
      if (_version[link.a] != link.versionA || _version[link.b] != link.versionB) {
        continue;
      }
      any = true;
      // the bigger one takes the other in
      final (a, b) = _groups[link.a].count >= _groups[link.b].count ? (link.a, link.b) : (link.b, link.a);
      final sum = Float32List.fromList(_groups[a].sum);
      for (var i = 0; i < sum.length; i++) {
        sum[i] += _groups[b].sum[i];
      }
      _groups[a] = FaceGroup(
        [..._groups[a].members, ..._groups[b].members],
        sum,
        {..._groups[a].photos, ..._groups[b].photos},
      );
      _groups[b] = FaceGroup([], Float32List(0), {});
      _version[a]++;
      _version[b]++;
      final others = {..._near[a], ..._near[b]}..removeAll([a, b]);
      _near[a] = others;
      _near[b] = {};
      for (final other in others) {
        _near[other]
          ..remove(b)
          ..add(a);
        _offer(min(a, other), max(a, other));
      }
    }
    return any;
  }

  void _offer(int a, int b) {
    final g = _groups[a];
    final h = _groups[b];
    final score = g.likeness(h);
    final needed = threshold + (g.count == 1 && h.count == 1 ? pairExtra : 0);
    if (score >= needed && !g.photos.any(h.photos.contains)) {
      _queue.add(_Link(score, a, b, _version[a], _version[b]));
    }
  }
}

class _Link {
  final double score;
  final int a;
  final int b;
  final int versionA;
  final int versionB;

  const _Link(this.score, this.a, this.b, this.versionA, this.versionB);
}
