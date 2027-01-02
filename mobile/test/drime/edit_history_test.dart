import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';
import 'package:immich_mobile/presentation/pages/edit/editor.provider.dart';

void main() {
  late ProviderContainer container;
  late EditorProvider editor;
  var time = DateTime(2027);

  EditorState state() => container.read(editorStateProvider);

  /// Long enough that the next change is a step of its own
  void wait() => time = time.add(const Duration(seconds: 2));

  setUp(() {
    container = ProviderContainer();
    editor = container.read(editorStateProvider.notifier)..now = () => time;
    editor.init(const EditRecipe(look: EditLook.warm), const ExifInfo(width: 400, height: 300));
  });
  tearDown(() => container.dispose());

  test('a photo that was only opened has nothing to save or take back', () {
    expect((state().hasUnsavedEdits, state().canUndo, state().canRedo), (false, false, false));
  });

  test('a step is taken back and brought again', () {
    editor.setLook(EditLook.noir);
    wait();
    editor.rotateCW();

    editor.undo();
    expect((state().recipe.rotation, state().look), (0, EditLook.noir));
    editor.undo();
    expect((state().look, state().hasUnsavedEdits, state().canUndo), (EditLook.warm, false, false));
    editor.redo();
    editor.redo();
    expect((state().recipe.rotation, state().look, state().canRedo), (90, EditLook.noir, false));
  });

  test('a slider that is dragged is one step', () {
    for (final brightness in [0.1, 0.2, 0.3]) {
      editor.setTones(EditTones(brightness: brightness));
      time = time.add(const Duration(milliseconds: 100));
    }
    editor.setTones(const EditTones(brightness: 0.3, contrast: 0.5));

    editor.undo();
    expect((state().tones.brightness, state().tones.contrast), (0.3, 0));
    editor.undo();
    expect(state().tones.brightness, 0);
  });

  test('a new step drops what was taken back', () {
    editor.setCrop(const Rect.fromLTRB(0.1, 0, 1, 1));
    editor.undo();
    wait();
    editor.flipHorizontally();

    expect(state().canRedo, isFalse);
  });

  test('reset can be taken back', () {
    editor.resetEdits();
    expect((state().look, state().hasUnsavedEdits), (EditLook.none, true));

    editor.undo();
    expect((state().look, state().hasUnsavedEdits), (EditLook.warm, false));
  });

  test('a turn that is taken back goes the shorter way', () {
    editor.rotateCCW();
    editor.normalizeRotation();
    expect(state().rotationAngle, 270);

    editor.undo();

    expect(state().rotationAngle, 360);
    editor.normalizeRotation();
    expect(state().rotationAngle, 0);
  });
}
