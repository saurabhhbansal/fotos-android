import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/stored_sum.dart';

void main() {
  final data = Uint8List.fromList([for (var i = 0; i < 1000; i++) i % 251]);

  String sum(int part, {int chunk = 17}) {
    final sum = StoredSum(part);
    for (var at = 0; at < data.length; at += chunk) {
      sum.add(Uint8List.sublistView(data, at, at + chunk > data.length ? data.length : at + chunk));
    }
    return sum.tag();
  }

  test('a file in one piece has its MD5 as checksum', () {
    expect(sum(0), '${md5.convert(data)}');
  });

  test('one in parts has the MD5 of the parts\' MD5s and their number, however it is read', () {
    final parts = [
      for (var at = 0; at < data.length; at += 300) ...md5.convert(data.skip(at).take(300).toList()).bytes,
    ];
    final expected = '${md5.convert(parts)}-4';

    expect(sum(300), expected);
    expect(sum(300, chunk: 300), expected);
    expect(sum(300, chunk: 1000), expected);
  });

  test('the size of the parts is guessed from their number', () {
    const mebi = 1 << 20;
    const size = 100 * mebi;
    final tag = '${'a' * 32}-13';

    expect(StoredSum.parts(tag, size).first, StoredSum.ownPart(size));
    expect(StoredSum.parts('${'a' * 32}-20', size), contains(5 * mebi));
    expect(StoredSum.parts('a' * 32, size), [0]);
    expect(StoredSum.parts('not a checksum', size), isEmpty);
    expect(StoredSum.parts('${'a' * 32}-0', size), isEmpty);
  });
}
