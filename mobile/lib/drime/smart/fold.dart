/// Letters with something on them that count as the plain one. `ł`, `ø` or `ı` are letters of their own, but nobody types
/// them who has no such key.
const _letters = {
  'a': 'àáâãäåāăąǎǟǡǻȁȃȧḁạảấầẩẫậắằẳẵặ',
  'b': 'ƀḃḅḇ',
  'c': 'çćĉċčḉ',
  'd': 'ðďđḋḍḏḑḓ',
  'e': 'èéêëēĕėęěȅȇȩḕḗḙḛḝẹẻẽếềểễệ',
  'f': 'ḟ',
  'g': 'ĝğġģǧǵḡ',
  'h': 'ĥħȟḣḥḧḩḫẖ',
  'i': 'ìíîïĩīĭįıǐȉȋɨḭḯỉị',
  'ij': 'ĳ',
  'j': 'ĵǰȷ',
  'k': 'ķĸǩḱḳḵ',
  'l': 'ĺļľŀłḷḹḻḽ',
  'm': 'ḿṁṃ',
  'n': 'ñńņňŉŋǹṅṇṉṋ',
  'o': 'òóôõöøōŏőơǒǫǭȍȏȫȭȯȱṍṏṑṓọỏốồổỗộớờởỡợ',
  'p': 'ṕṗ',
  'r': 'ŕŗřȑȓṙṛṝṟ',
  's': 'śŝşšſșṡṣṥṧṩ',
  'ss': 'ß',
  't': 'ţťŧțṫṭṯṱẗ',
  'u': 'ùúûüũūŭůűųưǔǖǘǚǜȕȗṳṵṷṹṻụủứừửữự',
  'v': 'ṽṿ',
  'w': 'ŵẁẃẅẇẉẘ',
  'x': 'ẋẍ',
  'y': 'ýÿŷȳẏẙỳỵỷỹ',
  'z': 'źżžƶẑẓẕ',
  '¨': '΅῁῭΅',
  '´': '´',
  '·': '·',
  'æ': 'ǣǽ',
  'ø': 'ǿ',
  'ſ': 'ẛ',
  'ʒ': 'ǯ',
  'ʹ': 'ʹ',
  'α': 'άἀἁἂἃἄἅἆἇὰάᾀᾁᾂᾃᾄᾅᾆᾇᾰᾱᾲᾳᾴᾶᾷ',
  'ε': 'έἐἑἒἓἔἕὲέ',
  'η': 'ήἠἡἢἣἤἥἦἧὴήᾐᾑᾒᾓᾔᾕᾖᾗῂῃῄῆῇ',
  'ι': 'ΐίϊἰἱἲἳἴἵἶἷὶίιῐῑῒΐῖῗ',
  'ο': 'όὀὁὂὃὄὅὸό',
  'ρ': 'ῤῥ',
  'υ': 'ΰϋύὐὑὒὓὔὕὖὗὺύῠῡῢΰῦῧ',
  'ω': 'ώὠὡὢὣὤὥὦὧὼώᾠᾡᾢᾣᾤᾥᾦᾧῲῳῴῶῷ',
  'ϒ': 'ϓϔ',
  'а': 'ӑӓ',
  'г': 'ѓ',
  'е': 'ѐёӗ',
  'ж': 'ӂӝ',
  'з': 'ӟ',
  'и': 'йѝӣӥ',
  'к': 'ќ',
  'о': 'ӧ',
  'у': 'ўӯӱӳ',
  'ч': 'ӵ',
  'ы': 'ӹ',
  'э': 'ӭ',
  'і': 'ї',
  'ѵ': 'ѷ',
  'ә': 'ӛ',
  'ө': 'ӫ',
  '᾿': '῍῎῏',
  '῾': '῝῞῟',
};

final _plain = {
  for (final MapEntry(key: plain, value: letters) in _letters.entries)
    for (final letter in letters.runes) letter: plain,
};

/// Text as it is compared: small letters without accents, also where the accent is a sign of its own (some file systems
/// store names like that), and full-width letters like normal ones (`SearchText.fold` of the iPhone app)
String foldText(String text) {
  final out = StringBuffer();
  var isSame = true;
  final small = text.toLowerCase();
  for (final rune in small.runes) {
    if (rune < 0xC0) {
      out.writeCharCode(rune);
    } else if (rune >= 0x300 && rune <= 0x36F) {
      isSame = false;
    } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
      isSame = false;
      out.write(String.fromCharCode(rune - 0xFEE0).toLowerCase());
    } else if (rune == 0x3000) {
      isSame = false;
      out.write(' ');
    } else if (_plain[rune] case final plain?) {
      isSame = false;
      out.write(plain);
    } else {
      out.writeCharCode(rune);
    }
  }
  return isSame ? small : out.toString();
}
