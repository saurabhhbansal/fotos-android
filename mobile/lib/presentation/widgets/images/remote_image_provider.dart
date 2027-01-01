import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/loaders/image_request.dart';
import 'package:immich_mobile/presentation/widgets/images/animated_image_stream_completer.dart';
import 'package:immich_mobile/presentation/widgets/images/image_provider.dart';
import 'package:immich_mobile/presentation/widgets/images/one_frame_multi_image_stream_completer.dart';
import 'package:immich_mobile/presentation/widgets/timeline/constants.dart';
import 'package:immich_mobile/utils/image_url_builder.dart';
import 'package:openapi/api.dart';

class RemoteImageProvider extends ImageProvider<RemoteImageProvider> {
  final String url;
  final bool edited;

  /// Physical size to decode, or null for the source size.
  final Size? decodeSize;

  /// A small copy on this phone that is drawn in its place
  final ({String id, Size size})? smallCopy;

  const RemoteImageProvider({required this.url, this.edited = true, this.decodeSize, this.smallCopy});

  RemoteImageProvider.thumbnail({
    required String assetId,
    required String thumbhash,
    this.edited = true,
    this.decodeSize,
    this.smallCopy,
  }) : url = getThumbnailUrlForRemoteId(assetId, thumbhash: thumbhash, edited: edited);

  @override
  Future<RemoteImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  ImageStreamCompleter loadImage(RemoteImageProvider key, ImageDecoderCallback decode) {
    final loader = ImageLoader(key);
    return OneFramePlaceholderImageStreamCompleter(
      _codec(loader, key, decode),
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<String>('URL', key.url),
      ],
      onLastListenerRemoved: loader.cancel,
    );
  }

  Stream<ImageInfo> _codec(ImageLoader loader, RemoteImageProvider key, ImageDecoderCallback decode) async* {
    if (key.smallCopy case final copy?) {
      final request = loader.request = LocalImageRequest(localId: copy.id, size: copy.size, assetType: AssetType.image);
      // not final: a copy that is gone from the gallery is no error
      var isShown = false;
      await for (final image in loader.loadRequest(request, decode, isFinal: false)) {
        isShown = loader.isFinished = true;
        yield image;
      }
      if (isShown || loader.isCancelled) {
        return;
      }
    }
    final request = loader.request = RemoteImageRequest(uri: key.url, decodeSize: key.decodeSize);
    yield* loader.loadRequest(request, decode, isFinal: true);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is RemoteImageProvider) {
      return url == other.url &&
          edited == other.edited &&
          decodeSize == other.decodeSize &&
          smallCopy == other.smallCopy;
    }
    return false;
  }

  @override
  int get hashCode => Object.hash(url, edited, decodeSize, smallCopy);
}

class RemoteFullImageProvider extends ImageProvider<RemoteFullImageProvider> {
  final String assetId;
  final String thumbhash;
  final AssetType assetType;
  final bool isAnimated;
  final bool edited;

  /// Physical size of the thumbnail shown before the preview.
  final Size? thumbnailSize;

  /// A small copy on this phone, which is shown while the original loads, and stays when it can't
  final String? smallCopy;

  /// The original, for zooming in. It starts with the preview, so nothing jumps.
  final bool isSharp;

  /// The longer side of a small copy
  static const _copySize = Size(2048, 0);

  const RemoteFullImageProvider({
    required this.assetId,
    required this.thumbhash,
    required this.assetType,
    required this.isAnimated,
    this.edited = true,
    this.thumbnailSize,
    this.smallCopy,
    this.isSharp = false,
  });

  RemoteFullImageProvider get _ordinary => RemoteFullImageProvider(
    assetId: assetId,
    thumbhash: thumbhash,
    assetType: assetType,
    isAnimated: isAnimated,
    edited: edited,
    thumbnailSize: thumbnailSize,
    smallCopy: smallCopy,
  );

  @override
  Future<RemoteFullImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  ImageStreamCompleter loadImage(RemoteFullImageProvider key, ImageDecoderCallback decode) {
    final loader = ImageLoader(key);
    if (key.isAnimated) {
      return AnimatedImageStreamCompleter(
        stream: _animatedCodec(loader, key, decode),
        scale: 1.0,
        initialImage: loader.getInitialImage(
          RemoteImageProvider.thumbnail(assetId: key.assetId, thumbhash: key.thumbhash, decodeSize: key.thumbnailSize),
        ),
        informationCollector: () => <DiagnosticsNode>[
          DiagnosticsProperty<ImageProvider>('Image provider', this),
          DiagnosticsProperty<String>('Asset Id', key.assetId),
          DiagnosticsProperty<bool>('isAnimated', key.isAnimated),
        ],
        onLastListenerRemoved: loader.cancel,
      );
    }

    return OneFramePlaceholderImageStreamCompleter(
      key.isSharp ? _sharpCodec(loader, key, decode) : _codec(loader, key, decode),
      initialImage: loader.getInitialImage(
        key.isSharp && PaintingBinding.instance.imageCache.statusForKey(key._ordinary).keepAlive
            ? key._ordinary
            : RemoteImageProvider.thumbnail(
                assetId: key.assetId,
                thumbhash: key.thumbhash,
                edited: key.edited,
                decodeSize: key.thumbnailSize,
                smallCopy: key.smallCopy == null ? null : (id: key.smallCopy!, size: kThumbnailResolution),
              ),
      ),
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<String>('Asset Id', key.assetId),
        DiagnosticsProperty<bool>('isAnimated', key.isAnimated),
      ],
      onLastListenerRemoved: loader.cancel,
    );
  }

  Stream<ImageInfo> _codec(ImageLoader loader, RemoteFullImageProvider key, ImageDecoderCallback decode) async* {
    yield* loader.initialImageStream();

    if (loader.isCancelled) {
      return;
    }

    var isShown = false;
    if (key.smallCopy case final copy?) {
      final request = loader.request = LocalImageRequest(localId: copy, size: _copySize, assetType: key.assetType);
      await for (final image in loader.loadRequest(request, decode, isFinal: false)) {
        isShown = true;
        yield image;
      }
      if (loader.isCancelled) {
        return;
      }
    }

    // Drime has no separate medium preview: /thumbnail?size=preview already returns the original image.
    final previewRequest = loader.request = _previewRequest(key);
    // behind a small copy, failing to load is no error: the copy stays
    yield* loader.loadRequest(previewRequest, decode, isFinal: !isShown).map((image) {
      loader.isFinished = true;
      return image;
    });
  }

  /// The preview as it was on the screen, and the original over it. Without a connection the preview stays.
  Stream<ImageInfo> _sharpCodec(ImageLoader loader, RemoteFullImageProvider key, ImageDecoderCallback decode) async* {
    yield* loader.initialImageStream();

    if (loader.isCancelled) {
      return;
    }

    var isShown = false;
    final ordinary = key._ordinary;
    final previews = PaintingBinding.instance.imageCache.statusForKey(ordinary).tracked
        ? loader.loadProvider(ordinary)
        : _codec(loader, ordinary, decode);
    await for (final image in previews) {
      isShown = true;
      yield image;
    }
    if (loader.isCancelled) {
      return;
    }

    final request = loader.request = _originalRequest(key);
    yield* loader.loadRequest(request, decode, isFinal: !isShown).map((image) {
      loader.isFinished = true;
      loader.isTooLarge = image.sizeBytes > kLargeDecodedImageBytes;
      return image;
    });
  }

  Stream<Object> _animatedCodec(ImageLoader loader, RemoteFullImageProvider key, ImageDecoderCallback decode) async* {
    yield* loader.initialImageStream();

    if (loader.isCancelled) {
      return;
    }

    final previewRequest = loader.request = _previewRequest(key);
    yield* loader.loadRequest(previewRequest, decode, isFinal: false);

    if (loader.isCancelled) {
      return;
    }

    // always try original for animated, since previews don't support animation
    final originalRequest = loader.request = _originalRequest(key);
    final codec = await loader.loadCodecRequest(originalRequest, isFinal: true);
    if (codec == null) {
      if (loader.isCancelled) {
        return;
      }
      throw StateError('Failed to load animated codec for asset ${key.assetId}');
    }
    yield codec;
  }

  RemoteImageRequest _previewRequest(RemoteFullImageProvider key) => RemoteImageRequest(
    uri: getThumbnailUrlForRemoteId(
      key.assetId,
      type: AssetMediaSize.preview,
      thumbhash: key.thumbhash,
      edited: key.edited,
    ),
  );

  RemoteImageRequest _originalRequest(RemoteFullImageProvider key) => RemoteImageRequest(
    uri: getOriginalUrlForRemoteId(key.assetId, edited: key.edited, thumbhash: key.thumbhash),
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is RemoteFullImageProvider) {
      return assetId == other.assetId &&
          thumbhash == other.thumbhash &&
          isAnimated == other.isAnimated &&
          edited == other.edited &&
          smallCopy == other.smallCopy &&
          isSharp == other.isSharp;
    }

    return false;
  }

  @override
  int get hashCode => Object.hash(assetId, thumbhash, isAnimated, edited, smallCopy, isSharp);
}
