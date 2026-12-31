enum TextLinkKind { web, mail, phone, message, place, text }

/// Something in a text that can be used: [address] is what opens, null for plain text, which can only be copied.
class TextLink {
  final TextLinkKind kind;
  final Uri? address;

  /// As a person reads it: the whole of it, so that nobody is sent somewhere else than they think
  final String shown;

  /// Where it stands in the text
  final int start;
  final int end;

  const TextLink(this.kind, this.address, this.shown, {this.start = 0, this.end = 0});
}

final _mail = RegExp(r"[A-Za-z0-9._%+'-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}");

// Without "http" or "www" only with an ending that is hardly ever the end of a file name or of a sentence
final _web = RegExp(
  r'(?:https?://|www\.)[^\s<>"]+'
  r'|(?<![\w@.-])(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+'
  r'(?:com|org|net|edu|gov|info|biz|shop|store|online|app|dev|io|ai|eu|uk|de|at|ch|fr|it|es|nl|be|dk|se|no|pl|cz|ie|in|ca|au|nz|us|jp|br|mx)'
  r'(?![\w-])(?::\d+)?(?:/[^\s<>"]*)?',
  caseSensitive: false,
);
final _phone = RegExp(r'(?<![\w.,/-])(?:\+|\(\+?)?\d[\d ()/.\u2013-]{5,}\d(?![\w])');
final _date = RegExp(r'^\d{1,4}\s?[./-]\s?\d{1,2}\s?[./-]\s?\d{1,4}|\d{1,2}[.:]\d{2}\s*-\s*\d{1,2}[.:]\d{2}');

/// Web and mail addresses and phone numbers in a line of text, in the order in which they stand there
List<TextLink> findLinks(String text) {
  final found = <TextLink>[];
  bool isFree(int start, int end) => found.every((other) => end <= other.start || start >= other.end);

  for (final match in _mail.allMatches(text)) {
    final address = match[0]!;
    found.add(
      TextLink(
        .mail,
        Uri(scheme: 'mailto', path: address),
        address,
        start: match.start,
        end: match.end,
      ),
    );
  }
  for (final match in _web.allMatches(text)) {
    final written = _withoutEnd(match[0]!);
    final end = match.start + written.length;
    final address = webAddress(written);
    if (address != null && isFree(match.start, end)) {
      found.add(TextLink(.web, address, '$address', start: match.start, end: end));
    }
  }
  for (final match in _phone.allMatches(text)) {
    final written = match[0]!;
    final number = written.replaceAll(RegExp(r'[^\d+]'), '');
    final digits = number.replaceAll('+', '').length;
    // Numbers of bills, cards and prices look alike, so it takes something a phone number has.
    final isLikely = written.startsWith('+') || written.startsWith('(') || written.startsWith('0') || digits == 10;
    if (digits >= 7 && digits <= 15 && isLikely && !_date.hasMatch(written) && isFree(match.start, match.end)) {
      found.add(
        TextLink(
          .phone,
          Uri(scheme: 'tel', path: number),
          written,
          start: match.start,
          end: match.end,
        ),
      );
    }
  }
  return found..sort((a, b) => a.start.compareTo(b.start));
}

/// The full stop and the bracket after an address belong to the sentence around it.
String _withoutEnd(String address) {
  var end = address.length;
  while (end > 0) {
    final last = address[end - 1];
    final isOpen =
        last == ')' && address.substring(0, end).split('(').length > address.substring(0, end).split(')').length - 1;
    if (isOpen || !'.,;:!?\'")]}'.contains(last)) {
      break;
    }
    end--;
  }
  return address.substring(0, end);
}

/// null: nothing a browser opens
Uri? webAddress(String written) {
  final address = Uri.tryParse(
    RegExp('^https?://', caseSensitive: false).hasMatch(written) ? written : 'https://$written',
  );
  return address != null && (address.isScheme('http') || address.isScheme('https')) && address.host.isNotEmpty
      ? address
      : null;
}

/// What a QR code says. Only addresses of known kinds can be opened: any other one could make an app do something.
TextLink readCode(String code) {
  final text = code.trim();
  final lower = text.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://') || lower.startsWith('www.')) {
    final address = webAddress(text);
    return address == null ? TextLink(.text, null, text) : TextLink(.web, address, '$address');
  }
  final address = Uri.tryParse(text);
  if (address != null && address.path.isNotEmpty) {
    switch (address.scheme) {
      case 'mailto':
        return TextLink(.mail, address, _readable(text));
      case 'tel':
        // without what a phone would take for a command (*#06#)
        final number = Uri.decodeComponent(address.path).replaceAll(RegExp(r'[^\d+]'), '');
        final isPlain = !RegExp('[*#]').hasMatch(Uri.decodeComponent(text));
        return isPlain && number.isNotEmpty
            ? TextLink(.phone, Uri(scheme: 'tel', path: number), number)
            : TextLink(.text, null, text);
      case 'sms' || 'smsto':
        final [number, ...rest] = address.path.split(':');
        final body = address.queryParameters['body'] ?? rest.join(':');
        return TextLink(
          .message,
          Uri.parse('sms:$number${body.isEmpty ? '' : '?body=${Uri.encodeComponent(Uri.decodeFull(body))}'}'),
          _readable(text),
        );
      case 'geo':
        return TextLink(.place, address, _readable(text));
    }
  }
  final single = findLinks(text);
  if (single.length == 1 && single.single.start == 0 && single.single.end == text.length) {
    return single.single;
  }
  return TextLink(.text, null, text);
}

String _readable(String text) {
  try {
    return Uri.decodeFull(text);
  } on ArgumentError {
    return text;
  }
}
