import 'package:immich_mobile/drime/category_rules.dart';

/// Where a picture was saved from, as its name says: the iPhone app's `Provenance`, with the names of Android added.
sealed class PhotoSource {
  const PhotoSource();

  static PhotoSource? of({required String name, required bool isVideo, String? make}) {
    if (name.isEmpty) {
      return null;
    }
    final lower = name.toLowerCase();
    if (_app(lower) case final app?) {
      return SavedFrom(app);
    }
    final kinds = CategoryRules.ofFile((
      name: name,
      folder: null,
      isVideo: isVideo,
      isLive: false,
      width: null,
      height: null,
      make: make,
      model: null,
      lens: null,
      codec: null,
      isSpatial: false,
      isRead: false,
    ));
    if (kinds.contains(PhotoKind.screenshots)) {
      return const Screenshot();
    }
    return kinds.contains(PhotoKind.screenRecordings) ? const ScreenRecording() : null;
  }

  static String? _app(String name) => switch (name) {
    // (WhatsApp: IMG-20260101-WA0001.jpg)
    _ when name.contains('-wa') || name.startsWith('whatsapp') => 'WhatsApp',
    _ when name.startsWith('fb_img') || name.startsWith('fb_vid') => 'Facebook',
    _ when name.startsWith('received_') => 'Messenger',
    _ when name.startsWith('snapchat-') => 'Snapchat',
    _ when name.startsWith('signal-') => 'Signal',
    _ when name.startsWith('telegram') || name.startsWith('photo_') && name.contains('_20') => 'Telegram',
    _ when name.contains('instagram') => 'Instagram',
    _ when name.contains('tiktok') || name.startsWith('snaptik') || name.startsWith('ssstik') => 'TikTok',
    _ when name.startsWith('threema') => 'Threema',
    _ => null,
  };
}

class Screenshot extends PhotoSource {
  const Screenshot();
}

class ScreenRecording extends PhotoSource {
  const ScreenRecording();
}

class SavedFrom extends PhotoSource {
  /// The app's own name, the same in every language
  final String app;

  const SavedFrom(this.app);

  @override
  bool operator ==(Object other) => other is SavedFrom && other.app == app;

  @override
  int get hashCode => app.hashCode;
}
