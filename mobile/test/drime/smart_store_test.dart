import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/smart/people.dart';
import 'package:immich_mobile/drime/smart/people_more.dart';
import 'package:immich_mobile/drime/smart/smart_reader.dart';
import 'package:immich_mobile/drime/smart/smart_store.dart';

import 'fake_smart.dart';

void main() {
  late Directory directory;
  late SmartStore store;
  final now = DateTime.utc(2026, 12, 26);
  String file() => '${directory.path}/smart.sqlite';

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('smart-test');
    store = SmartStore(file());
  });

  tearDown(() async {
    store.close();
    await directory.delete(recursive: true);
  });

  void sort() => store.apply(const PeopleSorter(newId: SmartStore.newId).sort(store.faces(), store.people()), now);

  /// Photos [first] and on, each with a face of [person]
  void photos(int first, int count, int person) {
    for (var i = first; i < first + count; i++) {
      store.put(i, 10, 1920, seen(faces: [seenFace(person, seed: i)]));
    }
  }

  Map<String, int> sizes() => {
    for (final person in store.people()) person.id: store.faces(person: person.id, withVectors: false).length,
  };

  test('faces become people, from three photos on', () {
    photos(1, 5, 1);
    photos(10, 4, 2);
    photos(20, 2, 3);
    sort();
    expect(sizes().values.toList()..sort(), [4, 5]);
    // more of somebody known, and a third photo of the last one
    photos(30, 3, 1);
    photos(40, 1, 3);
    sort();
    expect(sizes().values.toList()..sort(), [3, 4, 8]);
    // nothing new: nothing changes
    final before = sizes();
    sort();
    expect(sizes(), before);
  });

  test('a photo of the phone keeps what was seen and said when it goes to Drime', () {
    final numbers = store.addPhonePhotos(['one', 'two', 'one']);
    expect(numbers.values, everyElement(isNegative));
    expect(numbers.keys, ['one', 'two']);
    photos(1, 3, 1);
    store.put(numbers['one']!, 0, 1920, seen(kind: 5, faces: [seenFace(1, seed: 9)], text: ['Hello']));
    sort();
    final person = store.people().single.id;
    store
      ..change(person, now, name: 'Anna')
      ..merge(person, const [], now)
      ..assign([store.faces(entry: numbers['one']).single.id], person, now)
      ..move({numbers['one']!: (entry: 40, size: 77)});
    expect(store.done()[40], (size: 77, edge: 1920, withFaces: true));
    expect(store.texts, {40: 'hello'});
    expect(store.vector(40), isNotNull);
    expect(store.faces(entry: 40).single.person, person);
    expect(store.faces(entry: 40).single.isManual, true);
    expect(store.phonePhotos().keys, ['two']);
    // looked at under both numbers: what somebody said wins
    store
      ..put(41, 5, 1920, seen(kind: 5, faces: [seenFace(1, seed: 9)]))
      ..move({40: (entry: 41, size: 5)});
    expect(store.faces(entry: 41).single.isManual, true);
    expect(store.done().keys, isNot(contains(40)));
    // the numbers are not used again
    expect(store.addPhonePhotos(['three'])['three'], isNot(numbers['one']));
  });

  test('two in the same photo are two people', () {
    for (var i = 1; i <= 4; i++) {
      store.put(
        i,
        10,
        1920,
        seen(
          faces: [
            seenFace(1, seed: i, x: 0.1),
            seenFace(2, seed: i, x: 0.6),
          ],
        ),
      );
    }
    sort();
    expect(sizes().values, [4, 4]);
  });

  test('names, joining and "not this person" stay, also when a picture is looked at again and after a restart', () {
    photos(1, 5, 1);
    photos(10, 4, 2);
    sort();
    final [a, b] = store.people().map((person) => person.id).toList()
      ..sort((p, q) => sizes()[q]!.compareTo(sizes()[p]!));
    store.change(a, now, name: 'Anna', birthDate: DateTime.utc(1990, 5, 6));
    store.merge(a, [b], now);
    expect(sizes(), {a: 9});
    store.remove(a, [1], now);
    sort();
    expect(sizes(), {a: 8}, reason: 'the face that is not Anna does not come back to Anna');

    store.put(2, 11, 1920, seen(faces: [seenFace(1, seed: 77, x: 0.42)]));
    store.put(1, 11, 1920, seen(faces: [seenFace(1, seed: 78, x: 0.42)]));
    store.close();
    store = SmartStore(file());
    sort();
    expect(sizes(), {a: 8});
    final anna = store.people().single;
    expect((anna.name, anna.birthDate, anna.isHidden), ('Anna', DateTime(1990, 5, 6), false));
    store.change(a, now, isHidden: true);
    expect((store.people().single.name, store.people().single.isHidden), ('Anna', true));
  });

  test('someone without a name joins the named person they turn out to be', () {
    photos(1, 4, 1);
    sort();
    final anna = store.people().single.id;
    store.change(anna, now, name: 'Anna');
    // as if the app had taken later photos for somebody else
    photos(50, 4, 1);
    final other = SmartStore.newId();
    store.apply((
      given: {for (final face in store.faces().where((face) => face.photo >= 50)) face.id: other},
      made: [other],
      joined: const {},
      released: const {},
    ), now);
    expect(sizes(), hasLength(2));
    sort();
    expect(sizes(), {anna: 8});
  });

  test('who is on a photo stays when a second look does not find them', () {
    photos(1, 4, 1);
    sort();
    final anna = store.people().single.id;
    final vector = store.faces(entry: 1).single.vector;
    store.remove(anna, [4], now);

    store.put(1, 10, 2560, seen());
    store.put(4, 10, 2560, seen());
    expect(store.faces(entry: 1).single.person, anna);
    expect(store.faces(entry: 4).single.notPeople, {anna});

    // found, but too unclear to say who it is
    final SeenFace(:x, :y, :width, :height) = seenFace(1);
    store.put(
      1,
      10,
      2560,
      seen(
        faces: [SeenFace(x: x, y: y, width: width, height: height, quality: 0.6)],
      ),
    );
    final face = store.faces(entry: 1).single;
    expect((face.person, face.quality), (anna, 0.6));
    expect(face.vector, vector);
  });

  test('two faces that are close together are not mixed up by a second look', () {
    final (left, right) = (seenFace(1, x: 0.30), seenFace(2, x: 0.40));
    store.put(1, 10, 1920, seen(faces: [left, right]));
    final [a, b] = store.faces(entry: 1);
    store
      ..assign([a.id], 'a', now, create: 'Anna')
      ..assign([b.id], 'b', now, create: 'Ben')
      ..put(1, 11, 1920, seen(faces: [seenFace(2, x: 0.39), seenFace(1, x: 0.31)]));
    expect({for (final face in store.faces(entry: 1)) (face.x * 100).round(): face.person}, {31: 'a', 39: 'b'});
  });

  group('grouped again', () {
    void again() =>
        store.apply(const PeopleSorter(newId: SmartStore.newId).sort(store.faces(), store.people(), isAnew: true), now);

    test('groups nobody touched come apart, and the larger part keeps the ID', () {
      photos(1, 5, 1);
      photos(10, 3, 2);
      final wrong = SmartStore.newId();
      store.apply((
        given: {for (final face in store.faces()) face.id: wrong},
        made: [wrong],
        joined: const {},
        released: const {},
      ), now);
      expect(sizes(), {wrong: 8});
      again();
      expect(sizes()[wrong], 5);
      expect(sizes().values.toList()..sort(), [3, 5]);
    });

    test('names, birthdays, hidden people and what was done by hand stay; only strangers are let go', () {
      photos(1, 6, 1);
      photos(10, 1, 2);
      photos(20, 1, 3);
      photos(30, 4, 4);
      final [anna, quiet] = [SmartStore.newId(), SmartStore.newId()];
      int face(int photo) => store.faces(entry: photo).single.id;
      store.apply((
        given: {
          for (var i = 1; i < 7; i++) face(i): anna,
          face(10): anna,
          for (var i = 30; i < 34; i++) face(i): quiet,
        },
        made: [anna, quiet],
        joined: const {},
        released: const {},
      ), now);
      store
        ..change(anna, now, name: 'Anna', birthDate: DateTime.utc(1990))
        ..change(quiet, now, isHidden: true)
        ..assign([face(20)], anna, now);
      again();
      expect(sizes(), {anna: 7, quiet: 4});
      expect(store.faces(entry: 10).single.person, null, reason: 'the app put it there, and it is somebody else');
      expect(store.faces(entry: 20).single.person, anna, reason: 'somebody said so');
      final known = {for (final person in store.people()) person.id: person};
      expect((known[anna]!.name, known[anna]!.birthDate, known[quiet]!.isHidden), ('Anna', DateTime(1990), true));
    });
  });

  test('what was said on photos that are hidden now keeps people apart, but makes nobody', () {
    void sorted(Set<int> closed) => store.apply(
      const PeopleSorter(newId: SmartStore.newId).sort(store.faces(), store.people(), closed: closed),
      now,
    );
    photos(1, 4, 1);
    photos(50, 4, 1);
    photos(90, 3, 2);
    final [a, b] = [SmartStore.newId(), SmartStore.newId()];
    store.apply((
      given: {for (final face in store.faces().where((face) => face.photo < 90)) face.id: face.photo < 50 ? a : b},
      made: [a, b],
      joined: const {},
      released: const {},
    ), now);
    // somebody said that this one is b
    store.assign([store.faces(entry: 50).single.id], b, now);
    store.assign([store.faces(entry: 1).single.id], a, now);
    sorted({1, 50, 90, 91, 92});
    expect(sizes(), {a: 4, b: 4});
  });

  test('favorites and those with a chosen picture stay who they are; a restart and a move to Drime change nothing', () {
    photos(1, 3, 1);
    photos(10, 3, 2);
    sort();
    final [one, two] = store.people().map((person) => person.id).toList();
    store
      ..change(one, now, isFavorite: true)
      ..change(two, now, cover: 11)
      ..move({11: (entry: 50, size: 5)})
      ..refuse(one, people: [two])
      ..close();
    store = SmartStore(file());
    final known = {for (final person in store.people()) person.id: person};
    expect((known[one]!.isFavorite, known[one]!.isShaped), (true, true));
    expect(known[one]!.notPeople, {two});
    expect((known[two]!.cover, known[two]!.isShaped), (50, true));
    store.change(one, now, isFavorite: false);
    expect(store.people().firstWhere((person) => person.id == one).isFavorite, false);
    // together one of them is still a favorite with that picture
    store
      ..change(one, now, isFavorite: true)
      ..merge(one, [two], now);
    expect((store.people().single.isFavorite, store.people().single.cover), (true, 50));
  });

  group('review', () {
    List<PersonMatch> review(String person) => PeopleMore.review(person, store.faces(), store.people());

    /// Alike, but not enough for the app to be sure
    SeenFace similar(int person, int seed) => SeenFace(
      x: 0.4,
      y: 0.2,
      width: 0.2,
      height: 0.3,
      quality: 0.9,
      vector: direction(person, noise: 1.6, seed: seed),
    );

    test('offers faces nobody has, best first, and never one that was refused', () {
      photos(1, 4, 1);
      sort();
      final anna = store.people().single.id;
      store
        ..put(20, 1, 1, seen(faces: [similar(1, 20)]))
        ..put(21, 1, 1, seen(faces: [similar(1, 21)]))
        ..put(22, 1, 1, seen(faces: [seenFace(9, seed: 1)]))
        // somebody else on a photo of Anna
        ..put(1, 11, 1920, seen(faces: [seenFace(1, seed: 1), similar(1, 23)]));
      final found = review(anna);
      expect(found, hasLength(2));
      expect(found.first.score, greaterThanOrEqualTo(found.last.score));
      store.refuse(anna, faces: [found.first.face]);
      expect(review(anna).single.face, found.last.face);
      expect(PeopleMore.alike(anna, store.faces()), isEmpty);
    });

    test('offers groups, but nobody with another name, who is hidden, refused or in photos with them', () {
      photos(1, 4, 1);
      sort();
      final anna = store.people().single.id;
      for (var i = 30; i < 36; i++) {
        store.put(i, 1, 1, seen(faces: [similar(1, i)]));
      }
      final other = SmartStore.newId();
      store.assign([for (var i = 30; i < 36; i++) store.faces(entry: i).single.id], other, now, create: '');
      expect((review(anna).single.person, review(anna).single.photos), (other, 6));
      store
        ..change(anna, now, name: 'Anna')
        ..change(other, now, name: 'Berta');
      expect(review(anna), isEmpty);
      store.change(other, now, name: '', isHidden: true);
      expect(review(anna), isEmpty);
      store.change(other, now, isHidden: false);
      expect(review(anna), hasLength(1));
      store.refuse(anna, people: [other]);
      expect(review(anna), isEmpty);
      expect(review(other), isEmpty);
    });
  });

  test('groups: named people in ten photos with nobody else named; a merge takes the group along', () {
    final people = ['a', 'b', 'c'];
    KnownFace face(int id, int photo, String person) =>
        KnownFace(id: id, photo: photo, x: 0, y: 0, width: 1, height: 1, quality: 1, person: person);
    KnownPerson person(String id, {String? name, bool isHidden = false}) =>
        KnownPerson(id: id, name: name ?? id, created: now, changed: now, isHidden: isHidden);
    final faces = [
      for (var i = 0; i < 12; i++) ...[
        face(i * 3, i, 'a'),
        face(i * 3 + 1, i, 'b'),
        // on nine of them with somebody else
        if (i >= 10) face(i * 3 + 2, i, 'c'),
      ],
    ];
    expect(PeopleMore.together(faces, [for (final id in people) person(id)]), [
      ['a', 'b'],
    ]);
    expect(PeopleMore.together(faces, [person('a'), person('b', isHidden: true), person('c')]), isEmpty);
    expect(PeopleMore.together(faces.skip(4).toList(), [for (final id in people) person(id)]), isEmpty);

    photos(1, 3, 1);
    photos(10, 3, 2);
    photos(20, 3, 3);
    sort();
    final [one, two, three] = store.people().map((person) => person.id).toList();
    store
      ..changeGroup([one, two], now)
      ..changeGroup([two, one], now, name: 'Us')
      ..changeGroup([two, three], now, isRemoved: true);
    expect(store.groups().made.single.name, 'Us');
    expect(store.groups().removed, {
      PeopleMore.key([two, three]),
    });
    store.merge(three, [two], now);
    expect(store.groups().made.single.people, unorderedEquals([one, three]));
    store.merge(one, [three], now);
    expect(store.groups().made, isEmpty);
  });

  test('letters with something on them count as the plain ones', () {
    for (final (typed, name) in [
      ('poznan lodz', 'Poznań Łódź'),
      ('ceske budejovice', 'České Budějovice'),
      ('istanbul sisli', 'İstanbul Şişli'),
      ('iasi timisoara', 'Iași Timișoara'),
      ('zoe', 'Zoe\u0308'),
      ('tromso', 'Tromsø'),
      ('strasse', 'Straße'),
      ('abc 12', 'ＡＢｃ　１２'),
      ('αθηνα', 'Αθήνα'),
    ]) {
      expect(SmartStore.fold(name), typed);
    }
  });

  test('text and what a picture shows are found again', () {
    store.put(1, 10, 1920, seen(text: ['Hôtel Sunrise', 'TOTAL 184.50']));
    store.put(2, 10, 1920, seen(kind: 2));
    expect(store.texts, {1: 'hotel sunrise\ntotal 184.50'});
    expect(store.lines()[1]!.map((line) => line.text), ['Hôtel Sunrise', 'TOTAL 184.50']);
    expect(store.lines()[1]!.last.corners.take(2), [0.1, 0.1]);
    expect(store.like(direction(2)).keys, [2]);
    expect(store.like(direction(5), minimum: 0.5), isEmpty);
    store.put(1, 10, 1920, seen(kind: 2));
    expect(store.texts, isEmpty);
    expect(store.like(direction(2)).keys, unorderedEquals([1, 2]));
    store.forget([1]);
    expect(store.done().keys, [2]);
    expect(store.like(direction(2)).keys, [2]);
  });
}
