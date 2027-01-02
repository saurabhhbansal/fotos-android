import 'dart:convert';

import 'package:crypto/crypto.dart';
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

  test('nothing done is no edit', () {
    expect(EditRecipe.of(const EditRecipe().toJson()), isNull);
    expect(EditRecipe.of(null), isNull);
    expect(SavedEdit.of(const EditRecipe().toJson()), isNull);
    expect(SavedEdit.of(null), isNull);
  });

  test('a recipe without a version is one of today', () {
    final json = const EditRecipe(rotation: 90, isMirrored: true).toJson();
    expect(json['version'], 1);
    final old = EditRecipe.of({...json}..remove('version'))!;
    expect(old.toJson(), json);
    expect(old.key, EditRecipe.of(json)!.key);
    // as versions 0.x wrote it: the pictures made from it stay good
    expect(old.key, sha256.convert(utf8.encode(jsonEncode({...json}..remove('version')))).toString().substring(0, 16));
  });

  test('what this version can’t read is an edit all the same', () {
    for (final json in [
      {'version': 3, 'rotation': 90},
      {'look': 'one of a later version'},
      {'grain': 0.4},
      {'left': 0.8, 'right': 0.2},
      {'rotation': 'a quarter'},
      'something else',
    ]) {
      final edit = SavedEdit.of(json);
      expect(edit, isNotNull, reason: '$json');
      expect(edit!.recipe, isNull, reason: '$json');
      expect(edit.thumbHash('a'), isNot(edit.thumbHash('b')));
    }
  });

  test('what it doesn’t know, but can leave, is kept', () {
    final recipe = EditRecipe.of({'version': 1, 'rotation': 90, 'madeWith': 'the iPad'})!;
    expect(recipe.toJson()['madeWith'], 'the iPad');
    expect(recipe.key, const EditRecipe(rotation: 90).key);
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

  test('a recipe asks for no newer app than it needs', () {
    expect(const EditRecipe(look: EditLook.mono).toJson()['version'], 1);
    expect(const EditRecipe(look: EditLook.noir).toJson()['version'], 2);
    final weaker = const EditRecipe(look: EditLook.mono, filterAmount: 0.4).toJson();
    expect(weaker['version'], 2);
    expect(EditRecipe.of(jsonDecode(jsonEncode(weaker)))!.filterAmount, 0.4);
    // without a look there is nothing to weaken
    final nothing = const EditRecipe(rotation: 90, filterAmount: 0.4).toJson();
    expect((nothing['version'], nothing.containsKey('filterAmount')), (1, false));
  });

  test('a look can be weaker', () {
    final full = after(EditRecipe.colors(EditLook.mono, const EditTones())!, [200, 100, 50]);
    final half = after(EditRecipe.colors(EditLook.mono, const EditTones(), filterAmount: 0.5)!, [200, 100, 50]);
    expect(half[0], closeTo((200 + full[0]) / 2, 0.01));
    expect(EditRecipe.colors(EditLook.mono, const EditTones(), filterAmount: 0), isNull);
  });

  test('every edit has its own mark, long enough to be read as a picture', () {
    final one = SavedEdit.of(const EditRecipe(rotation: 90).toJson())!;
    final other = SavedEdit.of(const EditRecipe(rotation: 180).toJson())!;
    expect(one.thumbHash(), isNot(other.thumbHash()));
    expect(base64Decode(one.thumbHash()), hasLength(29));
  });
}
