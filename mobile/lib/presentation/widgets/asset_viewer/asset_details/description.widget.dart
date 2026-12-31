import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:logging/logging.dart';

class SheetAssetDescription extends ConsumerStatefulWidget {
  final BaseAsset asset;
  final ExifInfo? exifInfo;

  const SheetAssetDescription({super.key, required this.asset, this.exifInfo});

  @override
  ConsumerState<SheetAssetDescription> createState() => _SheetAssetDescriptionState();
}

class _SheetAssetDescriptionState extends ConsumerState<SheetAssetDescription> {
  late final TextEditingController _controller;
  late final AssetService _assets;
  late final AppLifecycleListener _lifecycle;
  final _descriptionFocus = FocusNode();

  /// What is saved for the photo, as far as is known here
  late String _saved;

  @override
  void initState() {
    super.initState();
    _assets = ref.read(assetServiceProvider);
    _saved = widget.exifInfo?.description ?? '';
    _controller = TextEditingController(text: _saved);
    _descriptionFocus.addListener(() {
      if (!_descriptionFocus.hasFocus) {
        _save(widget.asset);
      }
    });
    _lifecycle = AppLifecycleListener(onInactive: () => _save(widget.asset), onHide: () => _save(widget.asset));
  }

  @override
  void didUpdateWidget(SheetAssetDescription oldWidget) {
    super.didUpdateWidget(oldWidget);
    final (old, now) = (oldWidget.asset, widget.asset);
    final isSame =
        old.remoteId != null && old.remoteId == now.remoteId || old.localId != null && old.localId == now.localId;
    if (!isSame) {
      // The text belongs to the photo it was written for.
      _save(old);
      _saved = widget.exifInfo?.description ?? '';
      _controller.text = _saved;
      return;
    }
    if (widget.exifInfo != oldWidget.exifInfo) {
      final isTyping = _controller.text.trim() != _saved;
      _saved = widget.exifInfo?.description ?? '';
      if (!isTyping && _controller.text.trim() != _saved) {
        _controller.text = _saved;
      }
    }
  }

  @override
  void dispose() {
    // The details were closed, or the next photo came, while the keyboard was still up.
    _save(widget.asset);
    _lifecycle.dispose();
    _descriptionFocus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _save(BaseAsset asset) {
    final text = _controller.text.trim();
    if (text == _saved) {
      return;
    }
    _saved = text;
    unawaited(
      _assets.saveCaption(asset, text).catchError((Object error, StackTrace stack) {
        _log.severe('A caption could not be kept', error, stack);
        if (mounted) {
          // (the text stays, and leaving the field tries again)
          _saved = '';
          ImmichToast.show(
            context: context,
            msg: context.t.exif_bottom_sheet_description_error,
            toastType: ToastType.error,
          );
        }
      }),
    );
  }

  static final _log = Logger('SheetAssetDescription');

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final isOwner =
        user != null &&
        switch (widget.asset) {
          RemoteAsset(:final ownerId) => ownerId == user.id,
          _ => true,
        };
    final hintText = isOwner ? context.t.exif_bottom_sheet_description : context.t.exif_bottom_sheet_no_description;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8),
      child: IgnorePointer(
        ignoring: !isOwner,
        child: TextField(
          controller: _controller,
          keyboardType: TextInputType.multiline,
          maxLines: null,
          focusNode: _descriptionFocus,
          decoration: InputDecoration(
            hintText: hintText,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            disabledBorder: InputBorder.none,
            errorBorder: InputBorder.none,
            focusedErrorBorder: InputBorder.none,
          ),
          onTapOutside: (_) => _descriptionFocus.unfocus(),
        ),
      ),
    );
  }
}
