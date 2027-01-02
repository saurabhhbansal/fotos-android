import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/drime/device_list.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';

/// Another device that uses the same library
typedef OtherDevice = ({String id, String name, bool hasFolder});

/// A device, or a folder of one that nobody has claimed, whose photos can be shown by themselves
typedef DeviceOfPhotos = ({String id, String name, bool isMine});

/// This phone among the devices of the library
class ThisDevice {
  final String name;

  /// Where in Drime its photos go
  final String path;

  /// How new files are sorted into that folder
  final BackupFolders sort;

  /// The workspace the library is in, null for the personal one
  final String? library;

  /// Whether other devices, or folders of some, are in the library and this phone has no folder in it yet
  final bool isFurther;

  /// The backup folder the person chose is no longer in Drime
  final bool isMissing;
  final List<OtherDevice> others;

  /// Folders in "Camera uploads" that no device has claimed
  final List<String> loose;
  final List<DeviceOfPhotos> choices;

  const ThisDevice({
    required this.name,
    required this.path,
    this.sort = BackupFolders.album,
    this.library,
    this.isFurther = false,
    this.isMissing = false,
    this.others = const [],
    this.loose = const [],
    this.choices = const [],
  });

  factory ThisDevice.of(Map<String, dynamic> json) => ThisDevice(
    name: json['name'] as String,
    path: json['path'] as String,
    sort: BackupFolders.of(json['sort']) ?? BackupFolders.album,
    library: json['library'] as String?,
    isFurther: json['isFurther'] as bool,
    isMissing: json['isMissing'] as bool,
    others: [
      for (final other in json['others'] as List)
        (id: other['id'] as String, name: other['name'] as String, hasFolder: other['hasFolder'] as bool),
    ],
    loose: (json['loose'] as List).cast(),
    choices: [
      for (final choice in json['choices'] as List)
        (id: choice['id'] as String, name: choice['name'] as String, isMine: choice['isMine'] as bool),
    ],
  );
}

final thisDeviceProvider = FutureProvider.autoDispose<ThisDevice>(
  (ref) async => ThisDevice.of(await DrimeService.instance.device()),
);

/// The photos a device has backed up, and for this phone also those that are not in Drime yet
final photosOfDeviceProvider = FutureProvider.autoDispose.family<List<BaseAsset>, String>((ref, id) async {
  // read before anything is awaited: afterwards the page may be gone
  final database = ref.watch(driftProvider);
  final user = ref.watch(currentUserProvider.select((user) => user?.id));
  final reply = await DrimeService.instance.device('photos', {'id': id});
  final ids = (reply['ids'] as List).cast<String>();
  return [
    // SQLite takes no more than 32,766 of them at once
    for (var from = 0; from < ids.length; from += 10000)
      ...await database.remoteAssetRepository.getVisible(ids.skip(from).take(10000).toList()),
    if (reply['isMine'] == true && user != null)
      for (final here in await database.timelineRepository.getOnlyOnPhone(user)) here.asset,
  ];
});
