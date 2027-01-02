import 'dart:async';
import 'dart:math';

import 'package:auto_route/auto_route.dart';
import 'package:crop_image/crop_image.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/aspect_ratios.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/pages/edit/editor.provider.dart';
import 'package:immich_mobile/providers/theme.provider.dart';
import 'package:immich_mobile/theme/theme_data.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:immich_ui/immich_ui.dart';

@RoutePage()
class EditImagePage extends ConsumerStatefulWidget {
  final Image image;
  final Future<void> Function(EditRecipe recipe) applyEdits;

  const EditImagePage({super.key, required this.image, required this.applyEdits});

  @override
  ConsumerState<EditImagePage> createState() => _EditImagePageState();
}

class _EditImagePageState extends ConsumerState<EditImagePage> with TickerProviderStateMixin {
  /// In a window lower than this, as in landscape or a split screen, the tools would leave no room for the photo
  static const _lowHeight = 480.0;

  _Tool _tool = _Tool.crop;

  /// A fixed format can't be worked out before the size of the picture is known
  bool _isPictureReady = false;

  Future<void> _saveEditedImage() async {
    final (route, navigator) = (ModalRoute.of(context), Navigator.of(context));
    ref.read(editorStateProvider.notifier).setIsEditing(true);

    try {
      await widget.applyEdits(ref.read(editorStateProvider).recipe);
      if (!mounted) {
        return;
      }

      ImmichToast.show(context: context, msg: context.t.success, toastType: ToastType.success);
      // (the editor itself, whatever came to lie on top of it in the meantime)
      if (route != null && !route.isCurrent) {
        navigator.removeRoute(route);
      } else {
        navigator.pop();
      }
    } catch (e) {
      if (!mounted) {
        return;
      }

      ImmichToast.show(context: context, msg: context.t.error_title, toastType: ToastType.error);
    } finally {
      if (mounted) {
        ref.read(editorStateProvider.notifier).setIsEditing(false);
      }
    }
  }

  Future<bool?> _showDiscardChangesDialog() {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t.editor_discard_edits_title),
        content: Text(context.t.editor_discard_edits_prompt),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            style: ButtonStyle(
              foregroundColor: WidgetStateProperty.all(context.themeData.colorScheme.onSurfaceVariant),
            ),
            child: Text(context.t.cancel),
          ),
          TextButton(onPressed: () => Navigator.of(context).pop(true), child: Text(context.t.confirm)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final (hasUnsavedEdits, isApplyingEdits) = ref.watch(
      editorStateProvider.select((state) => (state.hasUnsavedEdits, state.isApplyingEdits)),
    );

    return PopScope(
      canPop: !hasUnsavedEdits && !isApplyingEdits,
      onPopInvokedWithResult: (didPop, result) async {
        // (what is being saved can't be discarded any more, and the editor closes by itself)
        if (didPop || isApplyingEdits) {
          return;
        }
        final shouldDiscard = await _showDiscardChangesDialog() ?? false;
        if (shouldDiscard && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Theme(
        data: getThemeData(colorScheme: ref.watch(immichThemeProvider).dark, locale: context.locale),
        child: Scaffold(
          appBar: AppBar(
            backgroundColor: Colors.black,
            title: Text(context.t.edit),
            leading: ImmichCloseButton(onPressed: () => Navigator.of(context).maybePop()),
            actions: [
              const _HistoryButtons(),
              const _ResetEditsButton(),
              _SaveEditsButton(onSave: _saveEditedImage),
            ],
          ),
          backgroundColor: Colors.black,
          body: SafeArea(
            bottom: false,
            // what somebody changes now would not be in the photo that is being saved
            child: AbsorbPointer(
              absorbing: isApplyingEdits,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isLow = constraints.maxHeight < _lowHeight;
                  final isBeside = isLow && constraints.maxWidth >= 560;
                  return Flex(
                    direction: isBeside ? Axis.horizontal : Axis.vertical,
                    children: [
                      Expanded(
                        child: _EditorPreview(
                          image: widget.image,
                          onReady: () => mounted ? setState(() => _isPictureReady = true) : null,
                        ),
                      ),
                      ConstrainedBox(
                        constraints: isBeside
                            ? BoxConstraints.tightFor(
                                width: min(360, constraints.maxWidth / 2),
                                height: constraints.maxHeight,
                              )
                            : BoxConstraints(maxHeight: constraints.maxHeight * (isLow ? 0.5 : 0.7)),
                        child: _buildTools(isBeside: isBeside, isLow: isLow),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTools({required bool isBeside, required bool isLow}) {
    final colors = ref.watch(immichThemeProvider).dark;
    const corner = Radius.circular(20);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: isBeside
            ? const BorderRadius.only(topLeft: corner, bottomLeft: corner)
            : const BorderRadius.only(topLeft: corner, topRight: corner),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: SingleChildScrollView(
              child: AnimatedSize(
                duration: const Duration(milliseconds: 250),
                curve: Curves.easeInOut,
                alignment: Alignment.bottomCenter,
                child: switch (_tool) {
                  _Tool.crop => _TransformControls(isPictureReady: _isPictureReady),
                  _Tool.adjust => const _ToneControls(),
                  _Tool.looks => _LookControls(image: widget.image),
                },
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.only(bottom: isLow ? 4 : 36, left: 16, right: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final tool in _Tool.values)
                  TextButton(
                    onPressed: () => setState(() => _tool = tool),
                    child: Text(switch (tool) {
                      _Tool.crop => context.t.crop,
                      _Tool.adjust => context.t.editor_adjust,
                      _Tool.looks => context.t.editor_looks,
                    }, style: TextStyle(color: tool == _tool ? colors.primary : colors.onSurfaceVariant)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _Tool { crop, adjust, looks }

class _ToneControls extends ConsumerWidget {
  const _ToneControls();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tones = ref.watch(editorStateProvider.select((state) => state.tones));
    final notifier = ref.watch(editorStateProvider.notifier);
    EditTones change({double? brightness, double? contrast, double? saturation, double? warmth}) => EditTones(
      brightness: brightness ?? tones.brightness,
      contrast: contrast ?? tones.contrast,
      saturation: saturation ?? tones.saturation,
      warmth: warmth ?? tones.warmth,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 16, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (name, value, set) in [
            (context.t.editor_brightness, tones.brightness, (double to) => change(brightness: to)),
            (context.t.editor_contrast, tones.contrast, (double to) => change(contrast: to)),
            (context.t.editor_saturation, tones.saturation, (double to) => change(saturation: to)),
            (context.t.editor_warmth, tones.warmth, (double to) => change(warmth: to)),
          ])
            Row(
              children: [
                SizedBox(width: 96, child: Text(name)),
                Expanded(
                  child: Slider(
                    value: value,
                    min: -1,
                    // the middle is easy to find again
                    onChanged: (to) => notifier.setTones(set(to.abs() < 0.04 ? 0 : to)),
                    semanticFormatterCallback: (to) => '${(to * 100).round()}',
                  ),
                ),
                SizedBox(width: 36, child: Text('${(value * 100).round()}', textAlign: TextAlign.end)),
              ],
            ),
        ],
      ),
    );
  }
}

class _LookControls extends ConsumerWidget {
  final Image image;

  const _LookControls({required this.image});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (look, tones, amount) = ref.watch(
      editorStateProvider.select((state) => (state.look, state.tones, state.filterAmount)),
    );
    final primary = ref.watch(immichThemeProvider).dark.primary;

    final looks = SizedBox(
      height: 132,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        children: [
          for (final choice in EditLook.values)
            GestureDetector(
              onTap: () => ref.read(editorStateProvider.notifier).setLook(choice),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Column(
                  children: [
                    Container(
                      width: 72,
                      height: 72,
                      clipBehavior: Clip.antiAlias,
                      decoration: const BoxDecoration(borderRadius: BorderRadius.all(Radius.circular(12))),
                      foregroundDecoration: BoxDecoration(
                        borderRadius: const BorderRadius.all(Radius.circular(12)),
                        border: choice == look ? Border.all(color: primary, width: 3) : null,
                      ),
                      child: _Colored(
                        colors: EditRecipe.colors(choice, tones),
                        child: Image(image: image.image, fit: BoxFit.cover),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(switch (choice) {
                      EditLook.none => context.t.editor_look_none,
                      EditLook.vivid => context.t.editor_look_vivid,
                      EditLook.vividWarm => context.t.editor_look_vivid_warm,
                      EditLook.vividCool => context.t.editor_look_vivid_cool,
                      EditLook.dramatic => context.t.editor_look_dramatic,
                      EditLook.dramaticWarm => context.t.editor_look_dramatic_warm,
                      EditLook.dramaticCool => context.t.editor_look_dramatic_cool,
                      EditLook.noir => context.t.editor_look_noir,
                      EditLook.warm => context.t.editor_look_warm,
                      EditLook.cool => context.t.editor_look_cool,
                      EditLook.soft => context.t.editor_look_soft,
                      EditLook.mono => context.t.editor_look_mono,
                      EditLook.silver => context.t.editor_look_silver,
                      EditLook.sepia => context.t.editor_look_sepia,
                    }, style: TextStyle(color: choice == look ? primary : null)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        looks,
        if (look != EditLook.none)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Row(
              children: [
                SizedBox(width: 96, child: Text(context.t.editor_strength)),
                Expanded(
                  child: Slider(
                    value: amount,
                    onChanged: ref.read(editorStateProvider.notifier).setFilterAmount,
                    semanticFormatterCallback: (to) => '${(to * 100).round()}',
                  ),
                ),
                SizedBox(width: 36, child: Text('${(amount * 100).round()}', textAlign: TextAlign.end)),
              ],
            ),
          ),
      ],
    );
  }
}

class _Colored extends StatelessWidget {
  final List<double>? colors;
  final Widget child;

  const _Colored({required this.colors, required this.child});

  @override
  Widget build(BuildContext context) => ColorFiltered(
    // always there, so that the picture is not built anew with the first change
    colorFilter: colors == null
        ? const ColorFilter.mode(Colors.transparent, BlendMode.dst)
        : ColorFilter.matrix(colors!),
    child: child,
  );
}

class _AspectRatioButton extends StatelessWidget {
  final CropAspectRatio ratio;
  final bool isSelected;
  final VoidCallback? onPressed;

  const _AspectRatioButton({required this.ratio, required this.isSelected, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final color = isSelected ? context.primaryColor : context.themeData.iconTheme.color;

    return Column(
      mainAxisSize: MainAxisSize.max,
      children: [
        IconButton(
          iconSize: 36,
          tooltip: context.t.aspect_ratio,
          icon: ratio.ratio != null
              ? _AspectRatioRect(ratio: ratio.ratio!, color: color)
              : Icon(ratio.icon, color: color),
          onPressed: onPressed,
        ),
        Text(switch (ratio) {
          CropAspectRatio.free => context.t.crop_aspect_ratio_free,
          CropAspectRatio.original => context.t.crop_aspect_ratio_original,
          _ => '${ratio.numerator}:${ratio.denominator}',
        }, style: context.textTheme.displayMedium),
      ],
    );
  }
}

class _AspectRatioRect extends StatelessWidget {
  final double ratio;
  final Color? color;

  const _AspectRatioRect({required this.ratio, required this.color});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 28,
      height: 28,
      child: Center(
        child: AspectRatio(
          aspectRatio: ratio,
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: color ?? Colors.transparent, width: 3),
              borderRadius: const BorderRadius.all(Radius.circular(4)),
            ),
          ),
        ),
      ),
    );
  }
}

class _AspectRatioSelector extends ConsumerWidget {
  final bool isEnabled;

  const _AspectRatioSelector({required this.isEnabled});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final editorState = ref.watch(editorStateProvider);
    final editorNotifier = ref.watch(editorStateProvider.notifier);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: CropAspectRatio.values.map((entry) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8.0),
            child: _AspectRatioButton(
              ratio: entry,
              isSelected: editorState.aspectRatio == entry,
              onPressed: isEnabled ? () => editorNotifier.setAspectRatio(entry) : null,
            ),
          );
        }).toList(),
      ),
    );
  }
}

class _TransformControls extends ConsumerWidget {
  final bool isPictureReady;

  const _TransformControls({required this.isPictureReady});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final editorNotifier = ref.watch(editorStateProvider.notifier);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 20, right: 20, top: 20, bottom: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  ImmichIconButton(
                    icon: Icons.rotate_left,
                    semanticLabel: context.t.rotate_left,
                    variant: ImmichVariant.ghost,
                    color: ImmichColor.secondary,
                    onPressed: editorNotifier.rotateCCW,
                  ),
                  const SizedBox(width: 8),
                  ImmichIconButton(
                    icon: Icons.rotate_right,
                    semanticLabel: context.t.rotate_right,
                    variant: ImmichVariant.ghost,
                    color: ImmichColor.secondary,
                    onPressed: editorNotifier.rotateCW,
                  ),
                ],
              ),
              Row(
                children: [
                  ImmichIconButton(
                    icon: Icons.flip,
                    variant: ImmichVariant.ghost,
                    color: ImmichColor.secondary,
                    semanticLabel: context.t.flip_horizontally,
                    onPressed: editorNotifier.flipHorizontally,
                  ),
                  const SizedBox(width: 8),
                  Transform.rotate(
                    angle: pi / 2,
                    child: ImmichIconButton(
                      icon: Icons.flip,
                      variant: ImmichVariant.ghost,
                      color: ImmichColor.secondary,
                      semanticLabel: context.t.flip_vertically,
                      onPressed: editorNotifier.flipVertically,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        _AspectRatioSelector(isEnabled: isPictureReady),
        const SizedBox(height: 32),
      ],
    );
  }
}

class _SaveEditsButton extends ConsumerWidget {
  final VoidCallback onSave;

  const _SaveEditsButton({required this.onSave});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isApplyingEdits = ref.watch(editorStateProvider.select((state) => state.isApplyingEdits));
    final hasUnsavedEdits = ref.watch(editorStateProvider.select((state) => state.hasUnsavedEdits));

    return isApplyingEdits
        ? const Padding(
            padding: EdgeInsets.all(8.0),
            child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.5)),
          )
        : ImmichIconButton(
            icon: Icons.done_rounded,
            semanticLabel: context.t.save,
            color: ImmichColor.primary,
            variant: ImmichVariant.ghost,
            disabled: !hasUnsavedEdits,
            onPressed: onSave,
          );
  }
}

class _HistoryButtons extends ConsumerWidget {
  const _HistoryButtons();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (canUndo, canRedo, isApplying) = ref.watch(
      editorStateProvider.select((state) => (state.canUndo, state.canRedo, state.isApplyingEdits)),
    );
    final notifier = ref.read(editorStateProvider.notifier);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          icon: const Icon(Icons.undo_rounded),
          tooltip: context.t.undo,
          onPressed: canUndo && !isApplying ? notifier.undo : null,
        ),
        IconButton(
          icon: const Icon(Icons.redo_rounded),
          tooltip: context.t.redo,
          onPressed: canRedo && !isApplying ? notifier.redo : null,
        ),
      ],
    );
  }
}

class _ResetEditsButton extends ConsumerWidget {
  const _ResetEditsButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final editorState = ref.watch(editorStateProvider);
    final editorNotifier = ref.watch(editorStateProvider.notifier);

    return ImmichTextButton(
      labelText: context.t.reset,
      onPressed: editorNotifier.resetEdits,
      variant: ImmichVariant.ghost,
      expanded: false,
      disabled: !editorState.hasEdits || editorState.isApplyingEdits,
    );
  }
}

class _EditorPreview extends ConsumerStatefulWidget {
  final Image image;

  /// Called once, when the picture has loaded
  final VoidCallback onReady;

  const _EditorPreview({required this.image, required this.onReady});

  @override
  ConsumerState<_EditorPreview> createState() => _EditorPreviewState();
}

class _EditorPreviewState extends ConsumerState<_EditorPreview> with TickerProviderStateMixin {
  late final CropController cropController;

  /// While an earlier step is put back, what the frame reports is not a change somebody made
  bool _isRestoring = false;

  /// The finger rests on the photo: it is shown as it was taken
  bool _showsOriginal = false;

  @override
  void initState() {
    super.initState();

    cropController = CropController();
    cropController.crop = ref.read(editorStateProvider.select((state) => state.crop));
    cropController.addListener(onCrop);
    cropController.addListener(_onPicture);
  }

  void _onPicture() {
    if (cropController.getImage() != null) {
      cropController.removeListener(_onPicture);
      // (a picture that is at hand comes in the middle of building the page)
      WidgetsBinding.instance.addPostFrameCallback((_) => widget.onReady());
    }
  }

  void onCrop() {
    if (!mounted || _isRestoring || cropController.crop == ref.read(editorStateProvider).crop) {
      return;
    }

    ref.read(editorStateProvider.notifier).setCrop(cropController.crop);
  }

  @override
  void dispose() {
    cropController.removeListener(onCrop);
    cropController.removeListener(_onPicture);
    cropController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final editorState = ref.watch(editorStateProvider);
    final editorNotifier = ref.watch(editorStateProvider.notifier);

    ref.listen(editorStateProvider, (previous, current) {
      _isRestoring = previous?.restores != current.restores;

      // Only re-apply the aspect ratio when it changes, otherwise the crop rect will shrink on every rotation
      if (previous?.aspectRatio != current.aspectRatio) {
        double? ratio;

        ratio = switch (current.aspectRatio) {
          CropAspectRatio.original => current.originalRatio,
          _ => current.aspectRatio.ratio,
        };

        if (current.rotationAngle % 180 != 0) {
          ratio = ratio != null ? 1 / ratio : null;
        }

        cropController.aspectRatio = ratio;
      }

      if (cropController.crop != current.crop) {
        cropController.crop = current.crop;
      }
      _isRestoring = false;
    });

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // Calculate the bounding box size needed for the rotated container
        final baseWidth = constraints.maxWidth * 0.9;
        final baseHeight = constraints.maxHeight * 0.95;

        final edited = Center(
          child: AnimatedRotation(
            turns: editorState.rotationAngle / 360,
            duration: editorState.animationDuration,
            curve: Curves.easeInOut,
            onEnd: editorNotifier.normalizeRotation,
            child: Transform(
              alignment: Alignment.center,
              transform: Matrix4.identity()
                ..scaleByDouble(
                  editorState.flipHorizontal ? -1.0 : 1.0,
                  editorState.flipVertical ? -1.0 : 1.0,
                  1.0,
                  1.0,
                ),
              child: AnimatedContainer(
                duration: editorState.animationDuration,
                curve: Curves.easeInOut,
                padding: const EdgeInsets.all(10),
                width: (editorState.rotationAngle % 180 == 0) ? baseWidth : baseHeight,
                height: (editorState.rotationAngle % 180 == 0) ? baseHeight : baseWidth,
                child: _Colored(
                  colors: EditRecipe.colors(
                    editorState.look,
                    editorState.tones,
                    filterAmount: editorState.filterAmount,
                  ),
                  child: CropImage(controller: cropController, image: widget.image, gridColor: Colors.white),
                ),
              ),
            ),
          ),
        );

        return Semantics(
          onLongPressHint: context.t.editor_show_original,
          child: GestureDetector(
            onLongPressStart: (_) => setState(() => _showsOriginal = true),
            onLongPressEnd: (_) => setState(() => _showsOriginal = false),
            onLongPressCancel: () => setState(() => _showsOriginal = false),
            child: Stack(
              fit: StackFit.expand,
              children: [
                edited,
                if (_showsOriginal)
                  ColoredBox(
                    color: Colors.black,
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Image(image: widget.image.image, fit: BoxFit.contain),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
