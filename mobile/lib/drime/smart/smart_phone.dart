import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/drime/drime_server.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';
import 'package:immich_mobile/drime/smart/onnx.dart';
import 'package:immich_mobile/drime/smart/pixels.dart';
import 'package:immich_mobile/drime/smart/smart_brain.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/drime/smart/smart_models.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:sqlite3/sqlite3.dart';

/// The real phone behind a [SmartIndex]
class AndroidSmartPhone implements SmartPhone {
  final SmartApi _api;

  /// The database of the app, which knows the photos of the phone and the hashes of their content
  final String database;

  /// What the server of the originals wants to see
  final Map<String, String> headers;

  AndroidSmartPhone({required this.database, required this.headers, SmartApi? api}) : _api = api ?? SmartApi();

  /// This phone, also after the app was installed again (`docs/devices-format.md` of the iPhone app): a UUID made from the
  /// ID that Android gives this app here. Another phone and another app have another one.
  Future<String?> deviceId() async => switch (await _api.androidId()) {
    final id? when id.isNotEmpty => deviceIdOf(id),
    _ => null,
  };

  static String deviceIdOf(String androidId) {
    final hex = sha256.convert(utf8.encode('fotos-device:$androidId')).toString();
    // (the digits that say it is one made from something else)
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-8${hex.substring(13, 16)}-a${hex.substring(17, 20)}-'
        '${hex.substring(20, 32)}';
  }

  /// The models that are in the app, or null if one is missing
  Future<Map<String, OnnxFile>?> models() async {
    final files = <String, OnnxFile>{};
    for (final name in [...smartModels.keys, 'clip.merges']) {
      final file = await _api.model(name.contains('.') ? name : '$name.onnx');
      if (file == null) {
        return null;
      }
      files[name] = (path: file.path, offset: file.offset, length: file.length);
    }
    return SmartBrain.isWhole(files) ? files : null;
  }

  PictureSource _source(SmartSource source) => PictureSource(
    localId: source.localId,
    isVideo: source.isVideo,
    path: source.path,
    bytes: source.bytes,
    url: source.video?.toString(),
    headers: source.video == null ? null : headers,
  );

  @override
  Future<Pixels?> pixels(SmartSource source, int edge) async {
    final data = await _api.pixels(_source(source), edge).timeout(const Duration(minutes: 1), onTimeout: () => null);
    return data == null ? null : Pixels(data.width, data.height, data.bytes, hasCode: data.hasCode);
  }

  @override
  Future<Uint8List?> jpeg(SmartSource source, int size, {List<double>? part}) =>
      _api.jpeg(_source(source), size, part).timeout(const Duration(minutes: 1), onTimeout: () => null);

  /// See [DrimeServer.edit].
  Future<bool> edit(({String? localId, String? path}) original, EditRecipe recipe, String path) => _api
      .edit(
        PictureSource(localId: original.localId, isVideo: false, path: original.path),
        PictureEdit(
          crop: [recipe.left, recipe.top, recipe.right, recipe.bottom],
          colors: EditRecipe.colors(recipe.look, recipe.tones, filterAmount: recipe.filterAmount) ?? const [],
          mirrored: recipe.isMirrored,
          rotation: recipe.rotation,
        ),
        path,
        null,
      )
      .timeout(const Duration(minutes: 1), onTimeout: () => false);

  /// See [DrimeServer.shrink].
  Future<bool> shrink(String original, String path, int edge) => _api
      .edit(
        PictureSource(path: original),
        PictureEdit(crop: const [0, 0, 1, 1], colors: const [], mirrored: false, rotation: 0),
        path,
        edge,
      )
      .timeout(const Duration(minutes: 1), onTimeout: () => false);

  Future<Uint8List?> videoPicture(Uri video) =>
      jpeg((localId: null, isVideo: true, path: null, bytes: null, video: video), 512);

  @override
  Future<PhoneMoment> state() async {
    final state = await _api.phoneState();
    return (isCharging: state.isCharging, isSaving: state.isSaving, isHot: state.isHot, isOpen: state.isOpen);
  }

  /// Whether photos are sent by themselves
  bool isBackupOn() =>
      _read((db) => db.select("SELECT 1 FROM settings WHERE key = 'backupEnabled' AND value = 'true'").isNotEmpty) ??
      false;

  @override
  Map<String, String> localIds() =>
      _read(
        (db) => {
          for (final row in db.select('SELECT id, checksum FROM local_asset_entity WHERE checksum IS NOT NULL'))
            row['checksum'] as String: row['id'] as String,
        },
      ) ??
      const {};

  /// When the photos were taken as the gallery says, or said before they were freed, by the hash of their content
  Map<String, DateTime> dates() =>
      _read((db) {
        final dates = <String, DateTime>{};
        for (final query in const [
          'SELECT checksum, taken_at AS taken FROM freed_asset_entity',
          'SELECT checksum, MIN(created_at) AS taken FROM local_asset_entity WHERE checksum IS NOT NULL GROUP BY checksum',
        ]) {
          for (final row in db.select(query)) {
            if (DateTime.tryParse('${row['taken']}') case final taken?) {
              dates[row['checksum'] as String] = taken.toUtc();
            }
          }
        }
        return dates;
      }) ??
      const {};

  @override
  List<String> leftOut() =>
      _read(
        (db) => [for (final row in db.select('SELECT asset_id FROM excluded_remote_asset')) row['asset_id'] as String],
      ) ??
      const [];

  @override
  List<PhonePhoto>? onlyHere() => _read(
    (db) => [
      for (final row in db.select(
        'SELECT id, local.checksum, name, type, size, created_at, width, height, duration_ms, '
        'COALESCE(detail.latitude, local.latitude) AS latitude, COALESCE(detail.longitude, local.longitude) AS longitude, '
        'detail.make, detail.model, detail.lens, detail.codec, detail.is_spatial, detail.is_read, '
        'is_favorite, playback_style, '
        '(SELECT MIN(album.name) FROM local_album_asset_entity inside INNER JOIN local_album_entity album '
        'ON album.id = inside.album_id WHERE inside.asset_id = local.id) AS folder, '
        'EXISTS (SELECT 1 FROM excluded_local_asset out WHERE out.asset_id = local.id) AS is_excluded '
        'FROM phone_only_asset only INNER JOIN local_asset_entity local ON id = only.asset_id '
        'LEFT JOIN phone_detail_entity detail ON detail.checksum = local.checksum WHERE type IN (1, 2)',
      ))
        (
          id: row['id'] as String,
          checksum: row['checksum'] as String,
          name: row['name'] as String,
          size: row['size'] as int? ?? 0,
          isVideo: row['type'] == 2,
          taken: DateTime.parse(row['created_at'] as String).toUtc(),
          latitude: (row['latitude'] as num?)?.toDouble(),
          longitude: (row['longitude'] as num?)?.toDouble(),
          folder: row['folder'] as String?,
          width: row['width'] as int?,
          height: row['height'] as int?,
          length: switch (row['duration_ms']) {
            final int milliseconds => Duration(milliseconds: milliseconds),
            _ => null,
          },
          isFavorite: row['is_favorite'] == 1,
          isLive: row['playback_style'] == 4, // AssetPlaybackStyle.livePhoto
          isExcluded: row['is_excluded'] == 1,
          camera: row['is_read'] != 1
              ? null
              : (
                  make: row['make'] as String?,
                  model: row['model'] as String?,
                  lens: row['lens'] as String?,
                  codec: row['codec'] as String?,
                  isSpatial: row['is_spatial'] == 1,
                ),
        ),
    ],
  );

  T? _read<T>(T Function(Database db) read) {
    if (!File(database).existsSync()) {
      return null;
    }
    try {
      final db = sqlite3.open(database, mode: OpenMode.readOnly);
      try {
        db.execute('PRAGMA busy_timeout = 5000');
        return read(db);
      } finally {
        db.close();
      }
    } on SqliteException {
      // not made yet, or busy: the pictures of Drime do as well
      return null;
    }
  }
}
