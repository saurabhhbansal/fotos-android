import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/shared_library.dart';

void main() {
  const me = 'this device';

  Map<String, dynamic>? copy(List<Object?> clouds, {Object? version = 1}) =>
      SharedLibrary.read(utf8.encode(jsonEncode({'version': version, 'clouds': clouds})));

  Map<String, Object?> cloud(String kind, {String id = 'c', String? device, num? changed, num? removed}) => {
    'cloudId': id,
    'kind': kind,
    'device': ?device,
    'changedAt': ?changed,
    'removedAt': ?removed,
  };

  bool holds(List<Map<String, dynamic>?> copies) => SharedLibrary.holdsOriginals(copies, device: me);

  test('without another cloud originals may leave', () {
    expect(holds([]), isFalse);
    expect(holds([copy([])]), isFalse);
    expect(
      holds([
        copy([cloud('drime')]),
      ]),
      isFalse,
    );
  });

  test('another cloud holds them, unless it was removed or is the drive of another device', () {
    expect(
      holds([
        copy([cloud('pcloud')]),
      ]),
      isTrue,
    );
    expect(
      holds([
        copy([cloud('pcloud', removed: 5)]),
      ]),
      isFalse,
    );
    expect(
      holds([
        copy([cloud('usb', device: 'another')]),
      ]),
      isFalse,
    );
    expect(
      holds([
        copy([cloud('usb', device: me)]),
      ]),
      isTrue,
    );
  });

  test('of two entries of a cloud the later counts', () {
    final added = copy([cloud('koofr', changed: 1)]);
    final removed = copy([cloud('koofr', changed: 2, removed: 2)]);

    expect(holds([added, removed]), isFalse);
    expect(holds([removed, added]), isFalse);
    expect(
      holds([
        removed,
        copy([cloud('koofr', changed: 3)]),
      ]),
      isTrue,
    );
  });

  test('what can not be understood holds them', () {
    expect(holds([null]), isTrue);
    expect(holds([copy([], version: 2)]), isTrue);
    expect(
      holds([
        copy([
          {'kind': 'drime'},
        ]),
      ]),
      isTrue,
    );
    expect(
      holds([
        copy(['pcloud']),
      ]),
      isTrue,
    );
    expect(SharedLibrary.read(utf8.encode('[]')), isNull);
    expect(SharedLibrary.read(utf8.encode('{"version": 1}')), isNull);
    expect(SharedLibrary.read([0xff, 0xfe]), isNull);
    expect(SharedLibrary.read(List.filled(1 << 20, 32)), isNull);
  });

  test('also a copy that Drime renamed is read', () {
    expect(SharedLibrary.isFile('fotos-library.json'), isTrue);
    expect(SharedLibrary.isFile('Fotos-Library (2).json'), isTrue);
    expect(SharedLibrary.isFile('fotos-android.json'), isFalse);
  });
}
