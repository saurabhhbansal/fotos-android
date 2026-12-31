import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/smart/people.dart';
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
    ), now);
    expect(sizes(), hasLength(2));
    sort();
    expect(sizes(), {anna: 8});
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
