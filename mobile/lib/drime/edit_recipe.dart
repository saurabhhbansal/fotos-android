import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// A finished mix of colours to choose from, in the order of the picker: those of the iPhone app (`PhotoFilter`), then
/// those only Android has
enum EditLook {
  none,
  vivid,
  vividWarm(since: 2),
  vividCool(since: 2),
  dramatic(since: 2),
  dramaticWarm(since: 2),
  dramaticCool(since: 2),
  mono,
  silver,
  noir(since: 2),
  warm,
  cool,
  soft,
  sepia;

  /// The [EditRecipe.version] an app has to know to make it
  final int since;

  const EditLook({this.since = 1});

  EditTones get tones => switch (this) {
    none || sepia => const EditTones(),
    vivid => const EditTones(contrast: 0.15, saturation: 0.35),
    vividWarm => const EditTones(contrast: 0.08, saturation: 0.2, warmth: 0.35),
    vividCool => const EditTones(contrast: 0.08, saturation: 0.2, warmth: -0.35),
    dramatic => const EditTones(contrast: 0.3, saturation: -0.15),
    dramaticWarm => const EditTones(contrast: 0.3, saturation: -0.1, warmth: 0.4),
    dramaticCool => const EditTones(contrast: 0.3, saturation: -0.1, warmth: -0.4),
    noir => const EditTones(brightness: -0.08, contrast: 0.55, saturation: -1),
    warm => const EditTones(contrast: 0.05, saturation: 0.1, warmth: 0.35),
    cool => const EditTones(contrast: 0.05, warmth: -0.35),
    soft => const EditTones(brightness: 0.12, contrast: -0.2, saturation: -0.15),
    mono => const EditTones(saturation: -1),
    silver => const EditTones(contrast: 0.35, saturation: -1),
  };
}

/// Each from −1 to 1; 0 leaves the photo as it is.
class EditTones {
  final double brightness;
  final double contrast;
  final double saturation;
  final double warmth;

  const EditTones({this.brightness = 0, this.contrast = 0, this.saturation = 0, this.warmth = 0});

  /// 4 rows of 5, as Flutter and Android know it
  List<double> get matrix {
    final light = 1 + brightness * 0.6;
    final steep = contrast < 0 ? 1 + contrast * 0.6 : 1 + contrast;
    final middle = 127.5 * (1 - steep);
    // the eye sees green as the brightest
    const r = 0.2126;
    const g = 0.7152;
    const b = 0.0722;
    final s = 1 + saturation;
    final gain = [1 + 0.2 * warmth, 1 + 0.02 * warmth, 1 - 0.2 * warmth];
    List<double> row(int i) {
      final k = light * steep * gain[i];
      return [
        k * ((1 - s) * r + (i == 0 ? s : 0)),
        k * ((1 - s) * g + (i == 1 ? s : 0)),
        k * ((1 - s) * b + (i == 2 ? s : 0)),
        0,
        middle,
      ];
    }

    return [...row(0), ...row(1), ...row(2), 0, 0, 0, 1, 0];
  }

  bool get isNothing => brightness == 0 && contrast == 0 && saturation == 0 && warmth == 0;
}

/// Everything the editor did to a photo. The original is never changed: this is kept next to it, in the file with the
/// albums and captions, and the edited picture is made from both.
///
/// The steps, in this order:
/// 1. crop: `left`, `top`, `right`, `bottom` from 0 to 1, measured in the original as it is seen, from its top left
/// 2. mirror: left and right change places
/// 3. turn: `rotation` in degrees, clockwise
/// 4. colours: first the look, as strong as `filterAmount` says (from 0 to 1, all of it if not said), then the tones
///
/// The iPhone app (`EditState`) crops first as well, but turns before it mirrors: there the same picture has the
/// rotation `360 - rotation` when it is mirrored. `brightness`, `contrast`, `saturation` and `warmth` have the names and the
/// range (−1 to 1) they have there; a tool that both apps get is called and measured as on the iPhone.
///
/// `version` is the one an app has to know to make the same picture. It goes up with every new tool, look or change of a
/// step, and a recipe says the lowest one that can make it, so that an app that is not up to date can still read most.
/// A recipe without one is from before there were versions, and reads as 1. What this app can't read is a [SavedEdit]
/// without a recipe, never "no edit".
class EditRecipe {
  /// The highest this app can read. 2: more looks, and `filterAmount`.
  static const version = 2;

  final double left;
  final double top;
  final double right;
  final double bottom;
  final bool isMirrored;

  /// 0, 90, 180 or 270
  final int rotation;
  final EditLook look;

  /// How much of the look is seen, from 0 to 1
  final double filterAmount;
  final EditTones tones;

  /// Notes of another version that don't change the picture. They are kept when the recipe is written again.
  final Map<String, Object?> rest;

  const EditRecipe({
    this.left = 0,
    this.top = 0,
    this.right = 1,
    this.bottom = 1,
    this.isMirrored = false,
    this.rotation = 0,
    this.look = EditLook.none,
    this.filterAmount = 1,
    this.tones = const EditTones(),
    this.rest = const {},
  });

  static const _fields = {
    ...{'version', 'left', 'top', 'right', 'bottom', 'mirrored', 'rotation', 'look', 'filterAmount'},
    ...{'brightness', 'contrast', 'saturation', 'warmth'},
  };

  /// null: nothing was done, or it can't be read ([SavedEdit] tells which)
  static EditRecipe? of(Object? json) => SavedEdit.of(json)?.recipe;

  /// null: this app can't read all of it
  static EditRecipe? _read(Map json) {
    final numbers = _fields.difference(const {'mirrored', 'look'});
    if (numbers.any((key) => json[key] is! num?) ||
        json['mirrored'] is! bool? ||
        (json['version'] as num? ?? 1) > version) {
      return null;
    }
    final look = json['look'] == null ? EditLook.none : EditLook.values.asNameMap()[json['look']];
    if (look == null) {
      return null;
    }
    double number(String key, [double other = 0]) => (json[key] as num?)?.toDouble() ?? other;
    final recipe = EditRecipe(
      left: number('left').clamp(0, 1),
      top: number('top').clamp(0, 1),
      right: number('right', 1).clamp(0, 1),
      bottom: number('bottom', 1).clamp(0, 1),
      isMirrored: json['mirrored'] == true,
      rotation: (((json['rotation'] as num?) ?? 0) ~/ 90 % 4) * 90,
      look: look,
      filterAmount: number('filterAmount', 1).clamp(0, 1),
      tones: EditTones(
        brightness: number('brightness').clamp(-1, 1),
        contrast: number('contrast').clamp(-1, 1),
        saturation: number('saturation').clamp(-1, 1),
        warmth: number('warmth').clamp(-1, 1),
      ),
      rest: {
        for (final MapEntry(:key, :value) in json.entries)
          if (!_fields.contains(key)) '$key': value,
      },
    );
    return recipe.right <= recipe.left || recipe.bottom <= recipe.top ? null : recipe;
  }

  Map<String, Object?> toJson() => {...rest, 'version': _isOfVersion1 ? 1 : version, ..._steps};

  bool get _isOfVersion1 => look.since == 1 && _amount == 1;

  /// Without a look there is nothing to weaken
  double get _amount => look == EditLook.none ? 1 : filterAmount;

  Map<String, Object?> get _steps => {
    'left': left,
    'top': top,
    'right': right,
    'bottom': bottom,
    'mirrored': isMirrored,
    'rotation': rotation,
    'look': look.name,
    // only when it says something, so that the marks of older edits stay
    if (_amount != 1) 'filterAmount': _amount,
    'brightness': tones.brightness,
    'contrast': tones.contrast,
    'saturation': tones.saturation,
    'warmth': tones.warmth,
  };

  bool get isWhole => left == 0 && top == 0 && right == 1 && bottom == 1;
  bool get isNothing => isWhole && !isMirrored && rotation == 0 && look == EditLook.none && tones.isNothing;

  static const _sepia = <double>[
    ...[0.393, 0.769, 0.189, 0, 0],
    ...[0.349, 0.686, 0.168, 0, 0],
    ...[0.272, 0.534, 0.131, 0, 0],
    ...[0, 0, 0, 1, 0],
  ];

  static const _unchanged = <double>[
    ...[1, 0, 0, 0, 0],
    ...[0, 1, 0, 0, 0],
    ...[0, 0, 1, 0, 0],
    ...[0, 0, 0, 1, 0],
  ];

  /// First the look, then the tones, as one matrix. null: the colours stay.
  static List<double>? colors(EditLook look, EditTones tones, {double filterAmount = 1}) {
    if ((look == EditLook.none || filterAmount == 0) && tones.isNothing) {
      return null;
    }
    final full = look == EditLook.sepia ? _sepia : look.tones.matrix;
    final mixed = [for (var i = 0; i < full.length; i++) _unchanged[i] + (full[i] - _unchanged[i]) * filterAmount];
    return _after(tones.matrix, mixed);
  }

  static List<double> _after(List<double> last, List<double> first) => [
    for (var row = 0; row < 4; row++)
      for (var column = 0; column < 5; column++)
        [for (var i = 0; i < 4; i++) last[5 * row + i] * first[5 * i + column]].reduce((a, b) => a + b) +
            (column == 4 ? last[5 * row + 4] : 0),
  ];

  ({int width, int height}) size(int width, int height) {
    final across = max(1, ((right - left) * width).round());
    final down = max(1, ((bottom - top) * height).round());
    return rotation % 180 == 0 ? (width: across, height: down) : (width: down, height: across);
  }

  /// Tells one picture from another
  String get key => SavedEdit._hash(_steps);
}

/// What is kept of the edit of a photo, whether this app can read it or not
class SavedEdit {
  /// null: it was made with a later version of the app. The photo is edited, but only that version can say how.
  final EditRecipe? recipe;

  /// Tells one picture from another
  final String key;

  const SavedEdit._(this.recipe, this.key);

  static String _hash(Object? json) => sha256.convert(utf8.encode(jsonEncode(json))).toString().substring(0, 16);

  /// null: nothing was done to the photo
  static SavedEdit? of(Object? json) {
    if (json == null) {
      return null;
    }
    final recipe = json is Map ? EditRecipe._read(json) : null;
    if (recipe == null || recipe.isNothing && recipe.rest.isNotEmpty) {
      return SavedEdit._(null, _hash(json));
    }
    return recipe.isNothing ? null : SavedEdit._(recipe, recipe.key);
  }

  /// Changes with every edit, so that the app loads the picture anew. [picture]: the finished one, if that is all this
  /// app can show, as it can come later than the edit. Read as what it stands for, a small blurred
  /// picture, it is an even grey.
  String thumbHash([String? picture]) {
    final key = recipe == null ? _hash([this.key, picture]) : this.key;
    return base64Encode([
      // lightness in the middle, no colour, nothing varies
      ...[0x20, 0x08, 0x02, 0x03, 0x00],
      for (var i = 0; i < 16; i += 2) int.parse(key.substring(i, i + 2), radix: 16),
      ...List.filled(16, 0),
    ]);
  }
}
