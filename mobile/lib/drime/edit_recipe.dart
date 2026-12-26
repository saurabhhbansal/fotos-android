import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// A finished mix of colours to choose from
enum EditLook {
  none,
  vivid,
  warm,
  cool,
  soft,
  mono,
  silver,
  sepia;

  EditTones get tones => switch (this) {
    none || sepia => const EditTones(),
    vivid => const EditTones(contrast: 0.15, saturation: 0.35),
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
class EditRecipe {
  /// What stays: from 0 to 1, before mirroring and turning
  final double left;
  final double top;
  final double right;
  final double bottom;
  final bool isMirrored;

  /// Clockwise, after mirroring: 0, 90, 180 or 270
  final int rotation;
  final EditLook look;
  final EditTones tones;

  const EditRecipe({
    this.left = 0,
    this.top = 0,
    this.right = 1,
    this.bottom = 1,
    this.isMirrored = false,
    this.rotation = 0,
    this.look = EditLook.none,
    this.tones = const EditTones(),
  });

  /// null: nothing was done, or it can't be read
  static EditRecipe? of(Object? json) {
    if (json is! Map) {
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
      look: EditLook.values.asNameMap()[json['look']] ?? EditLook.none,
      tones: EditTones(
        brightness: number('brightness').clamp(-1, 1),
        contrast: number('contrast').clamp(-1, 1),
        saturation: number('saturation').clamp(-1, 1),
        warmth: number('warmth').clamp(-1, 1),
      ),
    );
    return recipe.isNothing || recipe.right <= recipe.left || recipe.bottom <= recipe.top ? null : recipe;
  }

  Map<String, Object?> toJson() => {
    'left': left,
    'top': top,
    'right': right,
    'bottom': bottom,
    'mirrored': isMirrored,
    'rotation': rotation,
    'look': look.name,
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

  /// First the look, then the tones. null: the colours stay.
  static List<double>? colors(EditLook look, EditTones tones) {
    if (look == EditLook.none && tones.isNothing) {
      return null;
    }
    return _after(tones.matrix, look == EditLook.sepia ? _sepia : look.tones.matrix);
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

  /// Tells one version from another
  String get key => sha256.convert(utf8.encode(jsonEncode(toJson()))).toString().substring(0, 16);

  /// Changes with every edit, so that the app loads the picture anew. Read as what it stands for, a small blurred
  /// picture, it is an even grey.
  String get thumbHash => base64Encode([
    // lightness in the middle, no colour, nothing varies
    ...[0x20, 0x08, 0x02, 0x03, 0x00],
    for (var i = 0; i < 16; i += 2) int.parse(key.substring(i, i + 2), radix: 16),
    ...List.filled(16, 0),
  ]);
}
