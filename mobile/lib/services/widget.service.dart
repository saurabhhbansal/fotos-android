import 'dart:async';
import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/infrastructure/repositories/widget_picture.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/repositories/widget.repository.dart';
import 'package:immich_mobile/services/backup_glance.dart';
import 'package:immich_mobile/services/widget_feeder.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

final widgetServiceProvider = Provider((ref) {
  return WidgetService(
    ref.watch(widgetRepositoryProvider),
    () async => WidgetFeeder(
      directory: Directory('${(await getApplicationSupportDirectory()).path}/widget'),
      pictures: WidgetPictureRepository(ref.read(driftProvider)),
      download: (id, file) => DrimeService.instance.download(id, file, isSmall: true),
      fit: DrimeService.instance.featurable,
    ),
    ref.watch(backupGlanceProvider),
  );
});

class WidgetService {
  final WidgetRepository _repository;
  final Future<WidgetFeeder> Function() _feeder;
  final BackupGlance _glance;
  static bool _isAtWork = false;

  const WidgetService(this._repository, this._feeder, this._glance);

  /// Lays out new pictures if those there are older than [age]. What was hidden since goes at once in any case.
  Future<void> update({Duration age = const Duration(minutes: 30)}) async {
    if (_isAtWork) {
      return;
    }
    _isAtWork = true;
    try {
      await _glance.tell();
      final feeder = await _feeder();
      if (await feeder.check()) {
        await refreshWidgets();
      }
      final chosen = (await _repository.readData(kWidgetAlbums) ?? '').split(',').where((id) => id.isNotEmpty).toSet();
      if (await feeder.fill(chosen, age: age)) {
        await refreshWidgets();
      }
    } catch (error, stack) {
      Logger('WidgetService').warning('The widgets could not be updated', error, stack);
    } finally {
      _isAtWork = false;
    }
  }

  /// After signing out
  Future<void> clear() async {
    await _glance.clear();
    await (await _feeder()).clear();
    await refreshWidgets();
  }

  Future<void> refreshWidgets() async {
    for (final (iOSName, androidName) in kWidgetNames) {
      await _repository.refresh(iOSName, androidName);
    }
  }
}
