import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/utils/url_helper.dart';

void main() {
  group('punycodeDecodeUrl', () {
    test('should return null for null input', () {
      expect(punycodeDecodeUrl(null), isNull);
    });

    test('should return null for an invalid URL', () {
      // "not a url" should fail to parse.
      expect(punycodeDecodeUrl('not a url'), isNull);
    });

    test('should return null for a URL with empty host', () {
      // "https://" is a valid scheme but with no host.
      expect(punycodeDecodeUrl('https://'), isNull);
    });

    test('should return ASCII-only URL unchanged', () {
      const url = 'https://example.com';
      expect(punycodeDecodeUrl(url), equals(url));
    });

    test('should decode a single-segment Punycode domain', () {
      const input = 'https://xn--bcher-kva.de';
      const expected = 'https://bücher.de';
      expect(punycodeDecodeUrl(input), equals(expected));
    });

    test('should decode a multi-segment Punycode domain', () {
      const input = 'https://shop.xn--bcher-kva.de';
      const expected = 'https://shop.bücher.de';
      expect(punycodeDecodeUrl(input), equals(expected));
    });

    test('should decode URL with port', () {
      const input = 'https://xn--bcher-kva.de:8080';
      const expected = 'https://bücher.de:8080';
      expect(punycodeDecodeUrl(input), equals(expected));
    });

    test('should decode domains with uppercase punycode prefix correctly', () {
      const input = 'https://XN--BCHER-KVA.de';
      const expected = 'https://bücher.de';
      expect(punycodeDecodeUrl(input), equals(expected));
    });

    test('should handle mixed segments with no punycode in some parts', () {
      const input = 'https://news.xn--bcher-kva.de';
      const expected = 'https://news.bücher.de';
      expect(punycodeDecodeUrl(input), equals(expected));
    });

    test('should decode the domain of the original issue poster :)', () {
      const url = 'https://xn--n1aalg.xn--90ailhbncb6fh7b.xn--p1ai/';
      const expected = 'https://фото.большойчлен.рф/';
      expect(punycodeDecodeUrl(url), expected);
    });
  });
}
