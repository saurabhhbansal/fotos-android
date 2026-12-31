import 'dart:io';

const String kMobileMetadataKey = "mobile-app";

// Number of log entries to retain on app start
const int kLogTruncateLimit = 2000;
// Number of log entries that triggers the trim back to kLogTruncateLimit
const int kLogTruncateThreshold = 3000;

// Sync
const int kSyncEventBatchSize = 5000;
final DateTime kLocalAlbumNeverSynced = .utc(1);

// Hash batch limits
final int kBatchHashFileLimit = Platform.isIOS ? 32 : 64;

// Secure storage keys
const String kSecuredPinCode = "secured_pin_code";

// background_downloader task groups
const String kManualUploadGroup = 'manual_upload_group';
const String kBackupGroup = 'backup_group';
const String kBackupLivePhotoGroup = 'backup_live_photo_group';
const String kDownloadGroupImage = 'group_image';
const String kDownloadGroupVideo = 'group_video';
const String kDownloadGroupLivePhoto = 'group_livephoto';
const String kShareDownloadGroup = 'group_share';

// Timeline constants
const int kTimelineAssetLoadBatchSize = 1024;
const int kTimelineAssetLoadOppositeSize = 64;

// Widget keys
/// The albums that widgets show (written by RandomConfigure.kt)
const String kWidgetAlbums = "widget_albums";

// add widget identifiers here for new widgets
// these are used to force a widget refresh
// (iOSName, androidFQDN)
const List<(String, String)> kWidgetNames = [
  ('com.immich.widget.random', 'app.alextran.immich.widget.RandomReceiver'),
  ('com.immich.widget.memory', 'app.alextran.immich.widget.MemoryReceiver'),
];

/// How the backup stands; told on its own (`BackupGlance`)
const (String, String) kBackupWidget = ('com.immich.widget.backup', 'app.alextran.immich.widget.BackupReceiver');

const int kMinMonthsToEnableScrubberSnap = 12;

const int kPhotoTabIndex = 0;
const int kSearchTabIndex = 1;
const int kAlbumTabIndex = 2;
// ignore: unused-code
const int kLibraryTabIndex = 3;

// Workaround for SQLite's variable limit (SQLITE_MAX_VARIABLE_NUMBER = 32766)
const int kDriftMaxChunk = 32000;
