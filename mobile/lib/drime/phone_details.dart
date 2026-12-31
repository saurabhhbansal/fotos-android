import 'dart:io';

import 'package:flutter/services.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/drime/drime_media_details.dart';
import 'package:immich_mobile/drime/drime_place_names.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';
import 'package:logging/logging.dart';

/// Camera, exposure, size and place of a photo or video of this phone, read from its file in the same way as those of the
/// files in Drime: the details are the same before and after the backup.
class PhoneDetails {
  static final _log = Logger('PhoneDetails');

  final StorageRepository _storage;

  const PhoneDetails(this._storage);

  static Future<DrimePlaceNames?>? _places;

  /// null: the file is not there, or can't be read
  Future<ExifInfo?> read(String localId) async {
    final file = await _storage.getFileForAsset(localId);
    if (file == null) {
      return null;
    }
    try {
      return await readFile(file);
    } on FileSystemException catch (error) {
      _log.warning('No details of $localId: ${error.osError}');
      return null;
    }
  }

  /// Pictures a second of a video
  static Future<double?> frameRate(File file) async {
    final open = await file.open();
    try {
      return (await _read(open)).frameRate;
    } finally {
      await open.close();
    }
  }

  static Future<DrimeDetails> _read(RandomAccessFile open) async =>
      DrimeMediaReader(await open.length(), (from, length) async {
        await open.setPosition(from);
        return open.read(length);
      }).read();

  Future<ExifInfo> readFile(File file) async {
    final open = await file.open();
    try {
      final size = await open.length();
      final read = await _read(open);
      final (latitude, longitude) = (read.latitude, read.longitude);
      final place = latitude == null || longitude == null ? null : (await placeNames())?.find(latitude, longitude);
      return ExifInfo(
        fileSize: size,
        width: read.width,
        height: read.height,
        latitude: latitude,
        longitude: longitude,
        city: place?.city,
        country: place?.country,
        make: read.make,
        model: read.model,
        lens: read.lens,
        f: read.aperture,
        mm: read.focalLength,
        iso: read.iso,
        exposureSeconds: read.exposure,
      );
    } finally {
      await open.close();
    }
  }

  static Future<DrimePlaceNames?> placeNames() => _places ??= _loadPlaces();

  static Future<DrimePlaceNames?> _loadPlaces() async {
    try {
      final data = await rootBundle.load('assets/places.bin');
      return DrimePlaceNames(Uint8List.sublistView(data));
    } catch (error, stack) {
      _log.warning('The list of towns is missing', error, stack);
      return null;
    }
  }
}
