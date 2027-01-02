import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/platform/smart_api.g.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/restore.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/start_notes.service.dart';
import 'package:immich_mobile/utils/bytes_units.dart';
import 'package:permission_handler/permission_handler.dart';

/// What comes before the log in a shared report: which app on which phone, what it is allowed, and how sign-in, backup,
/// analysis and restore stand. Numbers, yes or no, and names of settings only: nothing that says whose phone it is.
abstract final class ProblemReport {
  /// [app]: the app's providers; null on the start-up error page, which has none. What can't be told is a dash.
  static Future<String> head(ProviderContainer? app) async {
    final report = _Report();
    await report.line('app', appAndPhone);
    await report.line('written', () => DateTime.now().toIso8601String());
    await report.line('free space', () async => formatBytes(await SmartApi().freeSpace()));
    if (app != null) {
      await _allowed(report, app);
      await _drime(report, app);
      await _backup(report, app);
      await _work(report, app);
    }
    return report.toString();
  }

  static Future<void> _allowed(_Report report, ProviderContainer app) async {
    report.section('Allowed');
    await report.line(
      'photos',
      () async => (await app.read(galleryPermissionNotifier.notifier).getGalleryPermissionStatus()).name,
    );
    await report.line('notifications', () async => (await Permission.notification.status).name);
    final phone = app.read(connectivityApiProvider);
    await report.line('battery saver', () async => _yes((await phone.getLimits()).isPowerSaving));
    await report.line('background restricted', () async => _yes((await phone.getLimits()).isBackgroundRestricted));
    await report.line(
      'may ignore battery saving',
      () async => (await app.read(permissionApiProvider).isIgnoringBatteryOptimizations()).name,
    );
    await report.line(
      'network',
      () async => [for (final capability in await phone.getCapabilities()) capability.name].join(', '),
    );
  }

  static Future<void> _drime(_Report report, ProviderContainer app) async {
    report.section('Drime');
    await report.line('signed in', () => _yes(Store.tryGet(StoreKey.accessToken) != null));
    await report.line('has to sign in again', () => _yes(app.read(reconnectProvider)));
  }

  static Future<void> _backup(_Report report, ProviderContainer app) async {
    report.section('Backup');
    final config = app.read(appConfigProvider).backup;
    await report.line('switched on', () => _yes(config.enabled));
    await report.line(
      'over mobile data',
      () => 'photos ${_yes(config.useCellularForPhotos)}, videos ${_yes(config.useCellularForVideos)}',
    );
    await report.line('only while charging', () => _yes(config.requireCharging));
    await report.line('paused', () => _yes(config.pausedUntil?.isAfter(DateTime.now()) ?? false));
    final user = app.read(currentUserProvider)?.id;
    if (user == null) {
      return;
    }
    final backup = app.read(driftProvider).backupRepository;
    await report.line('to upload', () async {
      final counts = await backup.getAllCounts(user);
      return '${counts.remainder} of ${counts.total}, ${counts.processing} not read yet';
    });
    await report.line('not uploaded', () async {
      final kinds = <String, int>{};
      for (final (asset: _, :issue) in await backup.watchIssues(user).first) {
        kinds.update(issue.kind.name, (count) => count + 1, ifAbsent: () => 1);
      }
      return kinds.isEmpty ? 'nothing failed' : kinds.entries.map((kind) => '${kind.key} ${kind.value}').join(', ');
    });
  }

  static Future<void> _work(_Report report, ProviderContainer app) async {
    report.section('Search, people and restore');
    await report.line('pictures looked at', () async {
      final looking = await DrimeService.instance.looking();
      return '${_yes(looking.isOn)}, ${looking.done} of ${looking.all}, ${looking.failed} failed, '
          'waits for ${looking.wait?.name ?? 'nothing'}';
    });
    await report.line('restore', () {
      // (asking for one that is not there would start it)
      final restore = app.exists(restoreProvider) ? app.read(restoreProvider).valueOrNull : null;
      if (restore == null) {
        return null;
      }
      final state = restore.state;
      final how = !state.isActive ? 'off' : (state.isPaused ? 'paused' : 'on');
      return '$how, ${state.done} back, ${state.problems.length} failed, waits for ${restore.waitsFor?.name ?? 'nothing'}';
    });
    await report.line('originals only in Drime', () => app.read(driftProvider).freedAssetRepository.countAway());
  }

  static String _yes(bool value) => value ? 'yes' : 'no';
}

class _Report {
  final _text = StringBuffer();

  void section(String name) => _text.writeln('\n== $name');

  Future<void> line(String name, FutureOr<Object?> Function() value) async {
    Object? found;
    try {
      found = await Future.sync(value).timeout(const Duration(seconds: 5));
    } catch (_) {
      // a report goes out also when part of the app does not answer
    }
    _text.writeln('$name: ${found ?? '–'}');
  }

  @override
  String toString() => _text.toString();
}
