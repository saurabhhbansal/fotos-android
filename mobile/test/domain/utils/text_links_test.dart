import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/utils/text_links.dart';

void main() {
  List<(TextLinkKind, String)> found(String text) => [
    for (final link in findLinks(text)) (link.kind, '${link.address}'),
  ];

  test('addresses and numbers in a line are found', () {
    expect(found('Write to jo.doe@example.org or see www.example.com/menu.'), [
      (TextLinkKind.mail, 'mailto:jo.doe@example.org'),
      (TextLinkKind.web, 'https://www.example.com/menu'),
    ]);
    expect(found('https://example.com/a_(b)?x=1, now'), [(TextLinkKind.web, 'https://example.com/a_(b)?x=1')]);
    expect(found('(see example.shop)'), [(TextLinkKind.web, 'https://example.shop')]);
    expect(found('Tel. +49 (0)30 1234567'), [(TextLinkKind.phone, 'tel:+490301234567')]);
    expect(found('Call 030/123 45 67 today'), [(TextLinkKind.phone, 'tel:0301234567')]);
    expect(found('(555) 010-1234'), [(TextLinkKind.phone, 'tel:5550101234')]);
  });

  test('what only looks like one is left alone', () {
    for (final text in [
      '12.05.2026 14:30',
      '01.02.2026',
      '10:00 - 18:00',
      '1234 5678 9012 3456',
      'Total 1.299,00',
      'IMG_20260101_120000.jpg',
      'report.pdf',
      'end.Next sentence',
      '08.30-12.00',
    ]) {
      expect(found(text), isEmpty, reason: text);
    }
  });

  test('a code opens only addresses of known kinds', () {
    TextLink read(String code) => readCode(code);
    expect(
      (read('https://example.com/x').kind, read('https://example.com/x').shown),
      (TextLinkKind.web, 'https://example.com/x'),
    );
    expect(read('HTTP://EXAMPLE.COM').address!.host, 'example.com');
    expect(read('mailto:a@example.com?subject=Hi%20you').shown, 'mailto:a@example.com?subject=Hi you');
    expect('${read('tel:+49 30 12').address}', 'tel:+493012');
    expect('${read('SMSTO:+4930:Hello you').address}', 'sms:+4930?body=Hello%20you');
    expect(read('geo:52.5,13.4').kind, TextLinkKind.place);
    for (final code in [
      'intent://scan/#Intent;scheme=x;end',
      'market://details?id=x',
      'javascript:alert(1)',
      'file:///sdcard/x',
      'WIFI:T:WPA;S:Home;P:secret;;',
      'tel:*%2306%23',
      'just text',
      'https://',
    ]) {
      expect((read(code).kind, read(code).address), (TextLinkKind.text, null), reason: code);
      expect(read(code).shown, code);
    }
  });

  test('the whole address is shown, also one that pretends to be another', () {
    final link = readCode('https://bank.example@evil.example/login');
    expect(link.address!.host, 'evil.example');
    expect(link.shown, contains('evil.example/login'));
  });
}
