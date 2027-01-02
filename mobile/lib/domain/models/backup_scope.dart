import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/drime/small_copies.dart';

typedef BackupFolder = ({String id, String name});

/// The kinds of the iPhone app (`BackupScope.Kind`) that can be told on Android. Their names are stored and never change.
enum BackupKind {
  favorites(isAlways: true),
  videos(isAlways: true),
  screenshots(isAlways: true),
  screenRecordings(isAlways: true),
  livePhotos,
  panoramas,
  raw,
  animated;

  /// Offered also while there is nothing of it on the phone
  final bool isAlways;

  const BackupKind({this.isAlways = false});

  String get id => 'kind:$name';

  /// Stands in the same lists as the folders
  BackupFolder get pick => (id: id, name: '');

  static BackupKind? of(BackupFolder pick) => values.where((kind) => kind.id == pick.id).firstOrNull;
}

/// What the person wants backed up, as in the iPhone app: everything but some folders, or only some folders. Kept as JSON
/// in the settings; the folders say which of them that means now ([selections]).
@immutable
class BackupScope {
  /// DCIM/Fotos, where photos saved from shared albums go. What was only brought back from Drime is there already.
  static const savedFolder = 'Fotos';

  /// true: only [chosen]; else everything but [leftOut]. Both lists are kept when the person changes between the two.
  final bool only;
  final List<BackupFolder> chosen;
  final List<BackupFolder> leftOut;

  const BackupScope({this.only = false, this.chosen = const [], this.leftOut = const []});

  /// Not simply everything
  bool get limits => only || leftOut.isNotEmpty;

  /// Only what is chosen, and nothing is
  bool get isEmpty => only && chosen.isEmpty;

  /// The list that counts now
  List<BackupFolder> get picks => only ? chosen : leftOut;

  Set<BackupKind> get kinds => {for (final pick in picks) ?BackupKind.of(pick)};

  /// Whether a photo in a folder with this [selection] and of these kinds is backed up (`BackupScopeSql` in the database)
  bool holds(BackupSelection? selection, Set<BackupKind> ofKinds) {
    final isPicked = kinds.any(ofKinds.contains);
    return only ? selection == .selected || isPicked : selection == .selected && !isPicked;
  }

  BackupScope copyWith({bool? only, List<BackupFolder>? chosen, List<BackupFolder>? leftOut}) =>
      BackupScope(only: only ?? this.only, chosen: chosen ?? this.chosen, leftOut: leftOut ?? this.leftOut);

  /// Whether [folder] is meant by [list]: by its id, or, if no folder has that id any more, by its name.
  static bool _has(List<BackupFolder> list, BackupFolder folder, Set<String> ids) => list.any(
    (pick) => pick.id == folder.id || !ids.contains(pick.id) && pick.name.isNotEmpty && pick.name == folder.name,
  );

  /// Ticked in the list that counts now
  bool isPicked(BackupFolder folder, Iterable<BackupFolder> all) => _has(picks, folder, {for (final f in all) f.id});

  /// Folders of the list that counts now which are not among [all], the ones on the phone
  List<BackupFolder> missing(Iterable<BackupFolder> all) => [
    for (final pick in picks)
      if (!_isKind(pick) && !all.any((folder) => _has([pick], folder, {for (final f in all) f.id}))) pick,
  ];

  /// The folder with the id [old] is called [now], in both lists
  BackupScope renamed(String old, BackupFolder now) {
    List<BackupFolder> list(List<BackupFolder> folders) => [
      for (final folder in folders) folder.id == old ? now : folder,
    ];
    return copyWith(chosen: list(chosen), leftOut: list(leftOut));
  }

  /// Whether one of the folders to leave out is not among the [visible] ones
  bool misses(Iterable<BackupFolder> visible) => leftOut.any(
    (pick) => !_isKind(pick) && !visible.any((folder) => folder.id == pick.id || folder.name == pick.name),
  );

  /// The folders as they count now, by id. New ones are backed up unless only some are. [empty]: folders the phone may no
  /// longer have. Another one with the name of such a folder takes its place.
  Map<String, BackupSelection> selections(Iterable<BackupFolder> all, {Set<String> empty = const {}}) {
    final ids = {for (final folder in all) folder.id}..removeAll(empty);
    return {
      for (final folder in all)
        folder.id: only
            ? _has(chosen, folder, ids) || _isOwn(folder, ids)
                  ? BackupSelection.selected
                  : BackupSelection.none
            : _has(leftOut, folder, ids)
            ? BackupSelection.excluded
            : BackupSelection.selected,
    };
  }

  static bool _isKind(BackupFolder pick) => pick.id.startsWith('kind:');

  /// Folders of the app count without being chosen. That of the small copies is only listed once it holds one that was
  /// edited, and that is a photo like any other.
  static bool _isOfApp(BackupFolder folder) => folder.name == SmallCopies.folder || folder.name == savedFolder;

  bool _isOwn(BackupFolder folder, Set<String> ids) =>
      _isOfApp(folder) && chosen.any((pick) => !_isKind(pick)) && !_has(leftOut, folder, ids);

  /// With [folder] ticked or not in the list that counts now
  BackupScope pick(BackupFolder folder, bool isPicked, Iterable<BackupFolder> all) {
    final ids = {for (final f in all) f.id};
    List<BackupFolder> without(List<BackupFolder> list) =>
        list.where((pick) => !_has([pick], folder, ids)).toList(growable: false);
    final list = [...without(picks), if (isPicked) folder];
    if (!only) {
      return copyWith(leftOut: list);
    }
    // taken off by hand, so it does not come back by itself
    return copyWith(chosen: list, leftOut: _isOfApp(folder) ? [...without(leftOut), if (!isPicked) folder] : null);
  }

  static List<BackupFolder> _folders(Object? json) => [
    for (final folder in json as List? ?? const [])
      (id: (folder as Map)['id'] as String, name: folder['name'] as String? ?? ''),
  ];

  /// What can't be read must not turn into "everything": nothing is backed up then until the person has chosen again.
  static BackupScope? read(String? text) {
    if (text == null) {
      return null;
    }
    try {
      final json = jsonDecode(text) as Map<String, dynamic>;
      return BackupScope(
        only: json['only'] as bool? ?? false,
        chosen: _folders(json['chosen']),
        leftOut: _folders(json['leftOut']),
      );
    } catch (_) {
      return const BackupScope(only: true);
    }
  }

  /// The choice made before there was a scope. null: none was made.
  static BackupScope? ofFolders(Iterable<LocalAlbum> folders, {required bool isEnabled}) {
    List<BackupFolder> those(BackupSelection selection) => [
      for (final folder in folders)
        if (folder.backupSelection == selection) (id: folder.id, name: folder.name),
    ];
    final chosen = those(BackupSelection.selected);
    final leftOut = those(BackupSelection.excluded);
    return isEnabled || chosen.isNotEmpty ? BackupScope(only: true, chosen: chosen, leftOut: leftOut) : null;
  }

  String write() {
    List<Map<String, String>> list(List<BackupFolder> folders) => [
      for (final folder in folders) {'id': folder.id, 'name': folder.name},
    ];
    return jsonEncode({'only': only, 'chosen': list(chosen), 'leftOut': list(leftOut)});
  }

  @override
  bool operator ==(Object other) =>
      other is BackupScope &&
      other.only == only &&
      listEquals(other.chosen, chosen) &&
      listEquals(other.leftOut, leftOut);

  @override
  int get hashCode => Object.hash(only, Object.hashAll(chosen), Object.hashAll(leftOut));
}
