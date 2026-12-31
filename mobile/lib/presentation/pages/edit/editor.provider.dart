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
  @override
  EditorState build() {
    return const EditorState();
  }

  void clear() {
    state = const EditorState();
  }

  void init(EditRecipe recipe, ExifInfo exifInfo) {
    clear();
    state = state.copyWith(
      originalWidth: exifInfo.width ?? state.originalWidth,
      originalHeight: exifInfo.height ?? state.originalHeight,
      crop: Rect.fromLTRB(recipe.left, recipe.top, recipe.right, recipe.bottom),
      flipHorizontal: recipe.isMirrored,
      look: recipe.look,
      tones: recipe.tones,
      rest: recipe.rest,
    );
    _animateRotation(recipe.rotation, duration: Duration.zero);
  }

  void setLook(EditLook look) => state = state.copyWith(look: look, hasUnsavedEdits: true);

  void setTones(EditTones tones) => state = state.copyWith(tones: tones, hasUnsavedEdits: true);

  void _animateRotation(int angle, {Duration duration = const Duration(milliseconds: 300)}) {
    state = state.copyWith(rotationAngle: angle, animationDuration: duration);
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

  void setCrop(Rect crop) {
    state = state.copyWith(crop: crop, hasUnsavedEdits: true);
  }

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
    state = state.copyWith(aspectRatio: preset, hasUnsavedEdits: true, crop: startingSquare);
  }

  void resetEdits() {
    _animateRotation(0);

    state = state.copyWith(
      flipHorizontal: false,
      flipVertical: false,
      crop: const Rect.fromLTRB(0, 0, 1, 1),
      aspectRatio: CropAspectRatio.free,
      look: EditLook.none,
      tones: const EditTones(),
      rest: const {},
      hasUnsavedEdits: true,
    );
  }

  void rotateCCW() {
    _animateRotation(state.rotationAngle - 90);
    state = state.copyWith(aspectRatio: state.aspectRatio.flipped, hasUnsavedEdits: true);
  }

  void rotateCW() {
    _animateRotation(state.rotationAngle + 90);
    state = state.copyWith(aspectRatio: state.aspectRatio.flipped, hasUnsavedEdits: true);
  }

  void flipHorizontally() {
    if (state.rotationAngle % 180 != 0) {
      // When rotated 90 or 270 degrees, flipping horizontally is equivalent to flipping vertically
      state = state.copyWith(flipVertical: !state.flipVertical, hasUnsavedEdits: true);
    } else {
      state = state.copyWith(flipHorizontal: !state.flipHorizontal, hasUnsavedEdits: true);
    }
  }

  void flipVertically() {
    if (state.rotationAngle % 180 != 0) {
      // When rotated 90 or 270 degrees, flipping vertically is equivalent to flipping horizontally
      state = state.copyWith(flipHorizontal: !state.flipHorizontal, hasUnsavedEdits: true);
    } else {
      state = state.copyWith(flipVertical: !state.flipVertical, hasUnsavedEdits: true);
    }
  }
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
    @Default(EditTones()) EditTones tones,

    /// See [EditRecipe.rest].
    @Default(<String, Object?>{}) Map<String, Object?> rest,
    @Default(0) int originalWidth,
    @Default(0) int originalHeight,
    @Default(Duration.zero) Duration animationDuration,
    @Default(false) bool hasUnsavedEdits,
  }) = _EditorState;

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
    tones: tones,
  );
}
