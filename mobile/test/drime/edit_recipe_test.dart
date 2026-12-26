import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';

void main() {
  List<double> after(List<double> matrix, List<double> pixel) => [
    for (var row = 0; row < 3; row++)
      [for (var i = 0; i < 3; i++) matrix[5 * row + i] * pixel[i]].reduce((a, b) => a + b) + matrix[5 * row + 4],
  ];

  test('comes back as it was kept', () {
    const recipe = EditRecipe(
      left: 0.1,
      bottom: 0.9,
      isMirrored: true,
      rotation: 270,
      look: EditLook.sepia,
      tones: EditTones(brightness: 0.2, warmth: -0.4),
    );
    final again = EditRecipe.of(jsonDecode(jsonEncode(recipe.toJson())))!;
    expect(again.toJson(), recipe.toJson());
    expect(again.key, recipe.key);
  });

  test('nothing done, and nonsense, is no edit', () {
    expect(EditRecipe.of(const EditRecipe().toJson()), isNull);
    expect(EditRecipe.of(null), isNull);
    expect(EditRecipe.of({'left': 0.8, 'right': 0.2}), isNull);
    expect(EditRecipe.of({'look': 'one of a later version'}), isNull);
  });

  test('the size follows the crop and the turn', () {
    const recipe = EditRecipe(left: 0.25, right: 0.75, rotation: 90);
    expect(recipe.size(4000, 3000), (width: 3000, height: 2000));
  });

  test('colours', () {
    expect(EditRecipe.colors(EditLook.none, const EditTones()), isNull);
    final mono = after(EditRecipe.colors(EditLook.mono, const EditTones())!, [200, 100, 50]);
    expect(mono[0], closeTo(mono[1], 0.01));
    expect(mono[1], closeTo(mono[2], 0.01));
    expect(mono[0], closeTo(0.2126 * 200 + 0.7152 * 100 + 0.0722 * 50, 0.01));
    final contrast = EditRecipe.colors(EditLook.none, const EditTones(contrast: 1))!;
    expect(after(contrast, [127.5, 127.5, 127.5]), everyElement(closeTo(127.5, 0.01)));
    expect(after(contrast, [200, 200, 200]).first, closeTo(272.5, 0.01));
    final warm = after(EditRecipe.colors(EditLook.none, const EditTones(warmth: 1))!, [100, 100, 100]);
    expect(warm[0], greaterThan(warm[2]));
    // tones come on top of the look
    final both = after(EditRecipe.colors(EditLook.mono, const EditTones(brightness: 0.5))!, [200, 100, 50]);
    expect(both[0], closeTo(mono[0] * 1.3, 0.01));
  });

  test('every edit has its own mark, long enough to be read as a picture', () {
    const one = EditRecipe(rotation: 90);
    const other = EditRecipe(rotation: 180);
    expect(one.thumbHash, isNot(other.thumbHash));
    expect(base64Decode(one.thumbHash), hasLength(29));
  });
}
