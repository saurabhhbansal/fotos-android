import 'dart:async';

import 'package:flutter/painting.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/domain/utils/background_sync.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/auth.repository.dart';
import 'package:immich_mobile/repositories/auth_api.repository.dart';
import 'package:immich_mobile/services/backup_notices.dart';
import 'package:immich_mobile/services/view_intent.service.dart';
import 'package:logging/logging.dart';

final authServiceProvider = Provider(
  (ref) => AuthService(
    ref.watch(authApiRepositoryProvider),
    ref.watch(authRepositoryProvider),
    ref.watch(backgroundSyncProvider),
    ref.watch(viewIntentServiceProvider),
    ref.watch(backgroundWorkerFgServiceProvider),
  ),
);

class AuthService {
  final AuthApiRepository _authApiRepository;
  final AuthRepository _authRepository;
  final BackgroundSyncManager _backgroundSyncManager;
  final ViewIntentService _shortcuts;
  final BackgroundWorkerFgService _worker;
  final _log = Logger("AuthService");

  AuthService(
    this._authApiRepository,
    this._authRepository,
    this._backgroundSyncManager,
    this._shortcuts,
    this._worker,
  );

  /// Performs user logout operation by making a server request and clearing local data.
  ///
  /// This method attempts to log out the user through the authentication API repository.
  /// If the server request fails, the error is logged but local data is still cleared.
  /// The local data cleanup is guaranteed to execute regardless of the server request outcome.
  ///
  /// Throws any unhandled exceptions from the API request or local data clearing operations.
  Future<void> logout() async {
    try {
      await _authApiRepository.logout();
    } catch (error, stackTrace) {
      _log.severe("Error logging out", error, stackTrace);
    } finally {
      await clearLocalData().catchError((error, stackTrace) {
        _log.severe("Error clearing local data", error, stackTrace);
      });

      await SettingsRepository.instance.write(SettingsKey.backupEnabled, false);
      // whoever signs in next is asked anew
      await SettingsRepository.instance.write(SettingsKey.backupDecided, false);
    }
  }

  /// Clears all local authentication-related data.
  ///
  /// This method performs a concurrent deletion of:
  /// - Authentication repository data
  /// - Current user information
  /// - Access token
  ///
  /// All deletions are executed in parallel using [Future.wait].
  Future<void> clearLocalData() async {
    // Cancel any ongoing background sync operations before clearing data
    await _backgroundSyncManager.cancel();
    await Future.wait([
      _authRepository.clearLocalData(),
      Store.delete(StoreKey.currentUser),
      Store.delete(StoreKey.accessToken),
      Store.delete(StoreKey.recentSearches),
      Store.delete(StoreKey.backupNotices),
      // there is nothing to wake the app for any more
      _worker.disable().catchError((Object error) => _log.warning('The work in the background goes on', error)),
      BackupNotices.clear(),
      networkApi.clearCookies(),
      _clearPictures(),
      // (names of albums)
      _shortcuts.setShortcuts(const []),
      SettingsRepository.instance.clear(const [.backupPausedUntil]),
    ]);
  }

  /// The pictures of the last person, in memory and on the phone's storage
  Future<void> _clearPictures() async {
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    try {
      // it waits for what is still loading
      await remoteImageApi.clearCache().timeout(const Duration(seconds: 5));
    } catch (error, stack) {
      _log.warning('Could not clear the pictures', error, stack);
    }
  }

  Future<bool> unlockPinCode(String pinCode) {
    return _authApiRepository.unlockPinCode(pinCode);
  }

  Future<void> lockPinCode() {
    return _authApiRepository.lockPinCode();
  }
}
