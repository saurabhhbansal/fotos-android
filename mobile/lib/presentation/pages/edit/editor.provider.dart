import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/aspect_ratios.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';

part 'editor.provider.freezed.dart';

final editorStateProvider = NotifierProvider<EditorProvider, EditorState>(EditorProvider.new);

class EditorProvider extends Notifier<EditorState> {
  /// Changes of the same kind that follow each other this closely are one step, as when a slider is dragged
  static const _oneStep = Duration(milliseconds: 800);

  DateTime Function() now = DateTime.now;

  final _undo = <EditorState>[];
  final _redo = <EditorState>[];
  ({String kind, DateTime at})? _last;

  @override
  EditorState build() {
    return const EditorState();
  }

  void clear() {
    _undo.clear();
    _redo.clear();
    _last = null;
    state = const EditorState();
  }

  void init(EditRecipe recipe, ExifInfo exifInfo) {
    clear();
    final opened = state.copyWith(
      originalWidth: exifInfo.width ?? state.originalWidth,
      originalHeight: exifInfo.height ?? state.originalHeight,
      crop: Rect.fromLTRB(recipe.left, recipe.top, recipe.right, recipe.bottom),
      flipHorizontal: recipe.isMirrored,
      rotationAngle: recipe.rotation,
      look: recipe.look,
      filterAmount: recipe.filterAmount,
      tones: recipe.tones,
      rest: recipe.rest,
      animationDuration: Duration.zero,
    );
    state = opened.copyWith(savedKey: opened.recipe.key);
  }

  /// A change somebody made, which can be undone. [kind] says which changes flow into one another.
  void _change(EditorState next, {String? kind}) {
    final at = now();
    final last = _last;
    final goesOn = kind != null && last != null && last.kind == kind && at.difference(last.at) < _oneStep;
    if (!goesOn) {
      _undo.add(state);
    }
    _redo.clear();
    _last = kind == null ? null : (kind: kind, at: at);
    state = next.copyWith(canUndo: true, canRedo: false);
  }

  void undo() => _restore(from: _undo, to: _redo);

  void redo() => _restore(from: _redo, to: _undo);

  void _restore({required List<EditorState> from, required List<EditorState> to}) {
    if (from.isEmpty) {
      return;
    }
    to.add(state);
    _last = null;
    final step = from.removeLast();
    // the shorter way round
    final turn = (step.rotationAngle - state.rotationAngle + 540) % 360 - 180;
    state = step.copyWith(
      rotationAngle: state.rotationAngle + turn,
      animationDuration: const Duration(milliseconds: 300),
      restores: state.restores + 1,
      canUndo: _undo.isNotEmpty,
      canRedo: _redo.isNotEmpty,
    );
  }

  void setLook(EditLook look) {
    if (look != state.look) {
      _change(state.copyWith(look: look, filterAmount: 1));
    }
  }

  void setFilterAmount(double amount) => _change(state.copyWith(filterAmount: amount), kind: 'strength');

  void setTones(EditTones tones) {
    final changed = [
      if (tones.brightness != state.tones.brightness) 'brightness',
      if (tones.contrast != state.tones.contrast) 'contrast',
      if (tones.saturation != state.tones.saturation) 'saturation',
      if (tones.warmth != state.tones.warmth) 'warmth',
    ];
    if (changed.isNotEmpty) {
      _change(state.copyWith(tones: tones), kind: changed.join());
    }
  }

  void normalizeRotation() {
    final normalizedAngle = ((state.rotationAngle % 360) + 360) % 360;
    if (normalizedAngle != state.rotationAngle) {
      state = state.copyWith(rotationAngle: normalizedAngle, animationDuration: Duration.zero);
    }
  }

  void setIsEditing(bool isApplyingEdits) {
    state = state.copyWith(isApplyingEdits: isApplyingEdits);
  }

  void setCrop(Rect crop) => _change(state.copyWith(crop: crop), kind: 'crop');

  /// Returns the required shift that has to be done to fit a segment in a given
  /// constraint
  double _shiftIntoBounds(double start, double end, {double min = 0.0, double max = 1.0}) {
    if (start < min) {
      return min - start;
    }
    if (end > max) {
      return max - end;
    }
    return 0.0;
  }

  void setAspectRatio(CropAspectRatio preset) {
    // Expand the initial selection into a square. We have to keep the longest
    // side the same as before when the user changes the aspect ratio. Otherwise
    // the selection might shrink
    Rect startingSquare = Rect.fromCenter(
      center: state.crop.center,
      width: state.crop.longestSide,
      height: state.crop.longestSide,
    );
    // If one side of the square is outside of the image border after the
    // expansion, move it towards the center of the required amount
    final dx = _shiftIntoBounds(startingSquare.left, startingSquare.right);
    final dy = _shiftIntoBounds(startingSquare.top, startingSquare.bottom);
    startingSquare = startingSquare.shift(Offset(dx, dy));
    // one step with what the frame then does with it
    _change(
      state.copyWith(aspectRatio: preset, crop: startingSquare),
      kind: 'crop',
    );
  }

  void resetEdits() {
    _change(
      state.copyWith(
        rotationAngle: 0,
        animationDuration: const Duration(milliseconds: 300),
        flipHorizontal: false,
        flipVertical: false,
        crop: const Rect.fromLTRB(0, 0, 1, 1),
        aspectRatio: CropAspectRatio.free,
        look: EditLook.none,
        filterAmount: 1,
        tones: const EditTones(),
        rest: const {},
      ),
    );
  }

  void rotateCCW() => _turn(-90);

  void rotateCW() => _turn(90);

  void _turn(int degrees) => _change(
    state.copyWith(
      rotationAngle: state.rotationAngle + degrees,
      animationDuration: const Duration(milliseconds: 300),
      aspectRatio: state.aspectRatio.flipped,
    ),
  );

  void flipHorizontally() => _flip(isHorizontal: state.rotationAngle % 180 == 0);

  void flipVertically() => _flip(isHorizontal: state.rotationAngle % 180 != 0);

  /// [isHorizontal]: of the photo as it was taken; turned a quarter, left and right of what is seen are its top and bottom
  void _flip({required bool isHorizontal}) => _change(
    isHorizontal
        ? state.copyWith(flipHorizontal: !state.flipHorizontal)
        : state.copyWith(flipVertical: !state.flipVertical),
  );
}

@freezed
abstract class EditorState with _$EditorState {
  const EditorState._();

  const factory EditorState({
    @Default(false) bool isApplyingEdits,
    @Default(0) int rotationAngle,
    @Default(false) bool flipHorizontal,
    @Default(false) bool flipVertical,
    @Default(Rect.fromLTRB(0, 0, 1, 1)) Rect crop,
    @Default(CropAspectRatio.free) CropAspectRatio aspectRatio,
    @Default(EditLook.none) EditLook look,
    @Default(1.0) double filterAmount,
    @Default(EditTones()) EditTones tones,

    /// See [EditRecipe.rest].
    @Default(<String, Object?>{}) Map<String, Object?> rest,
    @Default(0) int originalWidth,
    @Default(0) int originalHeight,
    @Default(Duration.zero) Duration animationDuration,
    @Default(false) bool canUndo,
    @Default(false) bool canRedo,

    /// Goes up with every undo and redo, so that the frame on the photo is put back as it is said here
    @Default(0) int restores,

    /// The [EditRecipe.key] of what is saved
    String? savedKey,
  }) = _EditorState;

  bool get hasUnsavedEdits => savedKey != null && recipe.key != savedKey;

  /// null: how large the photo is is not known, so any shape goes
  double? get originalRatio => originalWidth > 0 && originalHeight > 0 ? originalWidth / originalHeight : null;

  bool get hasEdits => !recipe.isNothing;

  /// Turned upside down and mirrored is the same as mirrored top to bottom.
  EditRecipe get recipe {
    final recipe = _recipe(const {});
    return recipe.isNothing ? recipe : _recipe(rest);
  }

  EditRecipe _recipe(Map<String, Object?> rest) => EditRecipe(
    rest: rest,
    left: crop.left.clamp(0, 1),
    top: crop.top.clamp(0, 1),
    right: crop.right.clamp(0, 1),
    bottom: crop.bottom.clamp(0, 1),
    isMirrored: flipHorizontal != flipVertical,
    rotation: (rotationAngle + (flipVertical ? 180 : 0)) % 360,
    look: look,
    filterAmount: look == EditLook.none ? 1 : filterAmount,
    tones: tones,
  );
}
