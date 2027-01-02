/// The kinds of photos of the lists "Media Types" and "Utilities", in Apple's order as on the iPhone (`Categories.swift`,
/// `CategoryRules`). Those that have a page of their own (favourites, duplicates, trash, locked folder, map) are not here.
enum PhotoKind {
  videos,
  selfies,
  livePhotos,
  portrait,
  spatial,
  longExposure,
  panoramas,
  timeLapse,
  sloMo,
  cinematic,
  bursts,
  screenshots,
  screenRecordings,
  animated,
  raw,
  proRes,
  capturedByMe(isUtility: true),
  identityDocuments(isUtility: true),
  receipts(isUtility: true),
  handwriting(isUtility: true),
  illustrations(isUtility: true),
  qrCodes(isUtility: true),
  pets(isUtility: true),
  recentlySaved(isUtility: true),
  recentlyViewed(isUtility: true),
  recentlyEdited(isUtility: true),
  recentlyShared(isUtility: true),
  documents(isUtility: true),
  imports(isUtility: true);

  final bool isUtility;

  /// A list that this phone keeps of what somebody did, the latest first
  bool get isHistory => this == recentlyViewed || this == recentlyShared;

  const PhotoKind({this.isUtility = false});
}

/// What is known about a photo or video without looking at the picture
typedef PhotoFacts = ({
  String name,
  String? folder,
  bool isVideo,
  bool isLive,
  int? width,
  int? height,
  String? make,
  String? model,
  String? lens,
  String? codec,
  bool isSpatial,

  /// Whether the file itself was looked into. What was not is no import yet.
  bool isRead,
});

/// Android says of no file what Apple's Photos says of its own. It is told by the names cameras give, by what the file
/// itself says about the camera, and by the text on the picture.
abstract final class CategoryRules {
  static const _raw = {
    'dng',
    'cr2',
    'cr3',
    'crw',
    'nef',
    'nrw',
    'arw',
    'srf',
    'sr2',
    'raf',
    'orf',
    'rw2',
    'pef',
    'srw',
    'x3f',
    '3fr',
    'erf',
    'iiq', //
  };

  /// Words in the name of a file. "slow_motion", "Slow-Motion" and "slow motion" are the same.
  static Set<PhotoKind> ofFile(PhotoFacts photo) {
    final name = ' ${photo.name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')} ';
    final folder = ' ${(photo.folder ?? '').split('/').last.toLowerCase().replaceAll(RegExp('[_-]+'), ' ')} ';
    final dot = photo.name.lastIndexOf('.');
    final extension = dot < 0 ? '' : photo.name.substring(dot + 1).toLowerCase();
    final make = (photo.make ?? '').trim();
    final isOwn = _isOwnCamera(make, photo.model ?? '', folder);
    bool says(List<String> words) => words.any(name.contains);

    if (photo.isVideo) {
      final isScreen =
          says(const [' screen record', ' screenrecord', ' rpreplay', ' record screen', ' bildschirmaufnahme']) ||
          const [' screen recordings ', ' screenrecorder ', ' screenrecordings ', ' screen recorder '].contains(folder);
      return {
        .videos,
        if (isScreen) .screenRecordings,
        if (says(const [' timelapse', ' time lapse', ' hyperlapse'])) .timeLapse,
        if (says(const [' slowmo', ' slow mo', ' slomo', ' slo mo'])) .sloMo,
        if (says(const [' cinematic '])) .cinematic,
        if (photo.isSpatial) .spatial,
        if (_proRes.contains(photo.codec)) .proRes,
        if (!isScreen && isOwn) .capturedByMe,
        if (!isScreen && !isOwn && photo.isRead) .imports,
      };
    }
    final isScreen =
        says(const [' screenshot', ' screen shot ', ' bildschirmfoto', ' screencap']) ||
        folder.trim() == 'screenshots' ||
        // the iPhone counts its screenshots like photos, but only they are PNG
        extension == 'png' && name.startsWith(' img ') && make.isEmpty;
    final (width, height) = (photo.width ?? 0, photo.height ?? 0);
    final isWide = width > 0 && height > 0 && (width >= 2.5 * height || height >= 2.5 * width);
    return {
      if ((photo.lens ?? '').toLowerCase().contains('front')) .selfies,
      if (photo.isLive) .livePhotos,
      // (the word alone may stand in any name)
      if (says(const [' portrait ']) && (make.isNotEmpty || name.startsWith(' pxl '))) .portrait,
      if (photo.isSpatial) .spatial,
      if (says(const [' long exposure'])) .longExposure,
      if (says(const [' pano ', ' panorama']) || isWide && !isScreen && make.isNotEmpty) .panoramas,
      if (name.contains(RegExp(r' burst\d* '))) .bursts,
      if (isScreen) .screenshots,
      if (extension == 'gif') .animated,
      if (_raw.contains(extension)) .raw,
      if (!isScreen && isOwn) .capturedByMe,
      if (!isScreen && !isOwn && photo.isRead) .imports,
    };
  }

  /// Apple's codes: 422 HQ, 422, LT, Proxy, 4444, 4444 XQ, RAW, RAW HQ
  static const _proRes = {'apch', 'apcn', 'apcs', 'apco', 'ap4h', 'ap4x', 'aprn', 'aprh'};

  /// Those who make cameras and no phones. Sony makes both.
  static final _cameraMaker = RegExp(
    r'^(canon|nikon|fujifilm|olympus|om digital|panasonic|leica|pentax|ricoh|hasselblad|sigma|kodak|casio|gopro|dji|insta360|'
    r'arashi|phase one|blackmagic)',
  );
  static final _sonyCamera = RegExp(r'^(ilc|dsc|slt|nex|zv|dslr|hdr|fdr|ilme)');

  /// Taken with a phone. Messengers and web pages take the camera's name out of a picture. Most videos never had one: there
  /// the folder tells. Pictures of other cameras are imports, as on the iPhone (`FileMarkRules.isImport`).
  static bool _isOwnCamera(String make, String model, String folder) {
    final maker = make.toLowerCase();
    if (_cameraMaker.hasMatch(maker) || maker.startsWith('sony') && _sonyCamera.hasMatch(model.trim().toLowerCase())) {
      return false;
    }
    return maker.isNotEmpty || folder.trim() == 'camera';
  }

  static final _money = RegExp(r'(?:[$€£₹¥]|rs\.?|inr)\s?\d|\d[.,]\d{2}\b');
  static final _receipt = RegExp(
    r'\b(sub ?total|grand total|total|amount|tax|gst|cgst|sgst|vat|invoice|receipt|bill|cash|change|qty|summe|mwst|betrag|'
    r'rechnung|quittung|beleg|paid|payment|card|upi|inr)\b',
  );

  /// `text`: small letters without accents, a line for each on the picture (`SmartStore.texts`)
  static Set<PhotoKind> ofText(String text) {
    final isReceipt =
        text.split('\n').where((line) => line.contains(_money)).length >= 3 &&
        {for (final match in _receipt.allMatches(text)) match[1]}.length >= 2;
    return {
      if (isReceipt) .receipts,
      if (!isReceipt && _words(text) >= 40) .documents,
      if (isIdentityDocument(text)) .identityDocuments,
    };
  }

  static int _words(String text) => text.split(RegExp(r'\s+')).where((word) => word.isNotEmpty).length;

  static final _machineLine = RegExp(r'^[a-z0-9<]{28,}$');

  /// The lines for machines on a passport or card, or the name of such a document together with at least two of the things
  /// that stand on one. A page that only talks about passports has far more words.
  static bool isIdentityDocument(String text) {
    if (text.length < 20) {
      return false;
    }
    for (final line in text.split('\n')) {
      final signs = line.replaceAll(' ', '');
      if (_machineLine.hasMatch(signs) && signs.contains('<<') && '<'.allMatches(signs).length >= 4) {
        return true;
      }
    }
    if (_words(text) > 150) {
      return false;
    }
    final said = ' ${text.replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim()} ';
    bool has(String words) => said.contains(' $words ');
    return _names.any(has) && _facts.where((words) => words.any(has)).length >= 2;
  }

  static const _names = [
    'passport',
    'identity card',
    'identification card',
    'national id',
    'driving licence',
    'driving license',
    'driver license', //
    'driver s license', 'driver licence', 'driver s licence', 'residence permit', 'aadhaar', 'permanent account number',
    'election commission of india',
    'unique identification authority of india',
    'personalausweis',
    'reisepass',
    'fuhrerschein',
    'aufenthaltstitel',
    'carte nationale d identite',
    'passeport',
    'permis de conduire',
    'documento nacional de identidad',
    'pasaporte',
  ];
  static const _facts = [
    [
      'date of birth',
      'dob',
      'birth date',
      'year of birth',
      'geburtsdatum',
      'geburtstag',
      'date de naissance',
      'fecha de nacimiento',
    ],
    ['nationality', 'citizenship', 'staatsangehorigkeit', 'nationalite', 'nacionalidad'],
    ['sex', 'gender', 'male', 'female', 'geschlecht', 'sexe', 'sexo'],
    ['date of issue', 'issue date', 'issued', 'doi', 'ausstellungsdatum', 'date de delivrance'],
    [
      'date of expiry',
      'expiry date',
      'expiration date',
      'exp',
      'valid till',
      'valid until',
      'validity',
      'gultig bis',
      'date d expiration',
    ],
    ['father s name', 'place of birth', 'geburtsort', 'lieu de naissance', 'surname', 'given names', 'given name'],
    ['signature', 'holder s signature', 'unterschrift'],
  ];

  /// What the picture has to look like. One of `others` that fits better says it is something else.
  static const looks = {
    PhotoKind.receipts: 'a photo of a receipt',
    PhotoKind.handwriting: 'a photo of handwriting on paper',
    PhotoKind.illustrations: 'an illustration',
    PhotoKind.qrCodes: 'a photo of a QR code',
    PhotoKind.documents: 'a photo of a printed document',
    PhotoKind.pets: 'a photo of a dog or a cat',
  };
  static const others = ['a photo of a person', 'a photo of a place', 'a photo of a thing', 'a screenshot of a phone'];

  /// A little more than a search asks for: here nobody said that there is such a picture.
  static const least = 0.23;

  /// The one kind each picture looks most like, from how well it fits each sentence
  static Map<int, PhotoKind> byLook(Map<PhotoKind, Map<int, double>> kinds, Iterable<Map<int, double>> others) {
    final best = <int, (PhotoKind, double)>{};
    kinds.forEach((kind, scores) {
      scores.forEach((photo, score) {
        if (score >= least && score > (best[photo]?.$2 ?? 0)) {
          best[photo] = (kind, score);
        }
      });
    });
    return {
      for (final MapEntry(key: photo, value: (kind, score)) in best.entries)
        if (others.every((other) => (other[photo] ?? 0) < score)) photo: kind,
    };
  }
}
