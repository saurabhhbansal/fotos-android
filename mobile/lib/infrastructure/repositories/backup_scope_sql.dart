import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/backup_scope.dart';

/// `BackupScope` in the database: which photos of this phone belong to the backup. The folders say it themselves
/// (`backup_selection`), the kinds are read from the setting, so that every question follows a new choice at once.
abstract final class BackupScopeSql {
  /// The name as words, as `CategoryRules` sees it
  static String _name(String asset) =>
      ['_', '-', '.', '('].fold('LOWER($asset.name)', (name, sign) => "REPLACE($name, '$sign', ' ')");

  static String _says(String asset, List<String> words) =>
      "(${words.map((word) => "' ' || ${_name(asset)} || ' ' LIKE '% $word%'").join(' OR ')})";

  static String _ends(String asset, List<String> endings) =>
      '(${endings.map((ending) => "$asset.name LIKE '%.$ending'").join(' OR ')})';

  static String _in(String asset, List<String> folders) =>
      'EXISTS (SELECT 1 FROM local_album_asset_entity kind_in INNER JOIN local_album_entity kind_folder '
      'ON kind_folder.id = kind_in.album_id WHERE kind_in.asset_id = $asset.id '
      "AND REPLACE(REPLACE(LOWER(kind_folder.name), '_', ' '), '-', ' ') IN (${folders.map((name) => "'$name'").join(', ')}))";

  static String _isScreenshot(String asset) =>
      '($asset.type = ${AssetType.image.index} AND (${_says(asset, const ['screenshot', 'screen shot ', 'bildschirmfoto', 'screencap'])} '
      'OR ${_in(asset, const ['screenshots'])}))';

  static const _raw = [
    'dng', 'cr2', 'cr3', 'crw', 'nef', 'nrw', 'arw', 'srf', 'sr2', 'raf', 'orf', 'rw2', 'pef', 'srw', 'x3f', '3fr', //
    'erf', 'iiq',
  ];

  /// Whether the photo [asset] (a name of `local_asset_entity` in the question) is of this kind
  static String isOf(BackupKind kind, String asset) => switch (kind) {
    .favorites => '$asset.is_favorite = 1',
    .videos => '$asset.type = ${AssetType.video.index}',
    .screenshots => _isScreenshot(asset),
    .screenRecordings =>
      '($asset.type = ${AssetType.video.index} AND (${_says(asset, const ['screen record', 'screenrecord', 'rpreplay', 'record screen', 'bildschirmaufnahme'])} '
          'OR ${_in(asset, const ['screen recordings', 'screenrecorder', 'screenrecordings', 'screen recorder'])}))',
    .livePhotos => '$asset.playback_style = ${AssetPlaybackStyle.livePhoto.index}',
    // a camera writes no wide pictures otherwise
    .panoramas =>
      '($asset.type = ${AssetType.image.index} AND (${_says(asset, const ['pano ', 'panorama'])} '
          'OR ($asset.width >= 2.5 * $asset.height OR $asset.height >= 2.5 * $asset.width) AND $asset.height > 0 AND $asset.width > 0 '
          'AND ${_in(asset, const ['camera'])} AND NOT ${_isScreenshot(asset)}))',
    .raw => _ends(asset, _raw),
    .animated =>
      "($asset.playback_style = ${AssetPlaybackStyle.imageAnimated.index} OR ${_ends(asset, const ['gif'])})",
  };

  /// (what can't be read is no kind: `BackupScope.read` has the folders say "nothing" then)
  static const _scope =
      "(SELECT CASE WHEN json_valid(value) THEN value END FROM settings WHERE \"key\" = 'backupScope')";

  static String _isOfPicked(String list, String asset) =>
      'EXISTS (SELECT 1 FROM json_each($_scope, \'\$.$list\') pick WHERE CASE json_extract(pick.value, \'\$.id\') '
      '${[for (final kind in BackupKind.values) "WHEN '${kind.id}' THEN ${isOf(kind, asset)}"].join(' ')} ELSE 0 END)';

  static String _isInFolder(BackupSelection selection, String asset) =>
      'EXISTS (SELECT 1 FROM local_album_asset_entity scope_in INNER JOIN local_album_entity scope_folder '
      'ON scope_folder.id = scope_in.album_id WHERE scope_in.asset_id = $asset.id '
      'AND scope_folder.backup_selection = ${selection.index})';

  /// Whether [asset] is backed up: with "only", what is in a chosen folder or of a chosen kind, else everything that is
  /// in no folder and of no kind to leave out.
  static String holds(String asset) =>
      "(CASE WHEN json_extract($_scope, '\$.only') = 1 "
      "THEN ${_isInFolder(.selected, asset)} OR ${_isOfPicked('chosen', asset)} "
      "ELSE ${_isInFolder(.selected, asset)} AND NOT ${_isInFolder(.excluded, asset)} AND NOT ${_isOfPicked('leftOut', asset)} END)";
}
