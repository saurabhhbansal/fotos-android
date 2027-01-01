import 'dart:async';

import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/cleanup.service.dart';

part 'cleanup.provider.freezed.dart';

@freezed
abstract class CleanupState with _$CleanupState {
  const CleanupState._();

  const factory CleanupState({
    /// How old a photo has to be, in days; 0: all of them
    @Default(30) int cutoffDays,
    @Default([]) List<LocalAsset> assetsToDelete,
    @Default(0) int totalBytes,
    @Default(false) bool isScanning,
    @Default(false) bool isDeleting,

    /// How many Drime has compared so far
    @Default(0) int checked,
    @Default(AssetKeepType.none) AssetKeepType keepMediaType,
    @Default(true) bool keepFavorites,
    @Default(true) bool smallCopies,
    @Default({}) Set<String> keepAlbumIds,
  }) = _CleanupState;

  /// What is older than this may leave the phone
  DateTime get cutoffDate => DateTime.now().subtract(Duration(days: cutoffDays));
}

final cleanupProvider = StateNotifierProvider<CleanupNotifier, CleanupState>((ref) {
  return CleanupNotifier(
    ref.watch(cleanupServiceProvider),
    ref.watch(currentUserProvider)?.id,
    ref.watch(settingsProvider),
  );
});

class CleanupNotifier extends StateNotifier<CleanupState> {
  final CleanupService _cleanupService;
  final String? _userId;
  final SettingsRepository _settingsRepository;

  CleanupNotifier(this._cleanupService, this._userId, this._settingsRepository) : super(const CleanupState()) {
    _loadPersistedSettings();
  }

  void _loadPersistedSettings() {
    final cleanup = _settingsRepository.appConfig.cleanup;
    final keepFavorites = cleanup.keepFavorites;
    final keepMediaType = cleanup.keepMediaType;
    final keepAlbumIds = cleanup.keepAlbumIds.toSet();

    state = state.copyWith(
      keepFavorites: keepFavorites,
      smallCopies: cleanup.smallCopies,
      keepMediaType: keepMediaType,
      keepAlbumIds: keepAlbumIds,
      cutoffDays: cleanup.cutoffDaysAgo,
    );
  }

  void setCutoffDays(int days) {
    state = state.copyWith(cutoffDays: days, assetsToDelete: []);
    unawaited(_settingsRepository.write(.cleanupCutoffDaysAgo, days));
  }

  void setKeepMediaType(AssetKeepType keepMediaType) {
    state = state.copyWith(keepMediaType: keepMediaType, assetsToDelete: []);
    unawaited(_settingsRepository.write(.cleanupKeepMediaType, keepMediaType));
  }

  void setKeepFavorites(bool keepFavorites) {
    state = state.copyWith(keepFavorites: keepFavorites, assetsToDelete: []);
    unawaited(_settingsRepository.write(.cleanupKeepFavorites, keepFavorites));
  }

  void setSmallCopies(bool smallCopies) {
    state = state.copyWith(smallCopies: smallCopies);
    unawaited(_settingsRepository.write(.cleanupSmallCopies, smallCopies));
  }

  void toggleKeepAlbum(String albumId) {
    final newKeepAlbumIds = Set<String>.from(state.keepAlbumIds);
    if (newKeepAlbumIds.contains(albumId)) {
      newKeepAlbumIds.remove(albumId);
    } else {
      newKeepAlbumIds.add(albumId);
    }
    state = state.copyWith(keepAlbumIds: newKeepAlbumIds, assetsToDelete: []);
    _persistExcludedAlbumIds(newKeepAlbumIds);
  }

  void _persistExcludedAlbumIds(Set<String> albumIds) {
    unawaited(_settingsRepository.write(.cleanupKeepAlbumIds, albumIds.toList()));
  }

  void cleanupStaleAlbumIds(Set<String> existingAlbumIds) {
    final staleIds = state.keepAlbumIds.difference(existingAlbumIds);
    if (staleIds.isNotEmpty) {
      final cleanedIds = state.keepAlbumIds.intersection(existingAlbumIds);
      state = state.copyWith(keepAlbumIds: cleanedIds);
      _persistExcludedAlbumIds(cleanedIds);
    }
  }

  void applyDefaultAlbumSelections(List<(String id, String name)> albums) {
    final isInitialized = _settingsRepository.appConfig.cleanup.defaultsInitialized;
    if (isInitialized) {
      return;
    }

    final toKeep = _cleanupService.getDefaultKeepAlbumIds(albums);

    if (toKeep.isNotEmpty) {
      final keepAlbumIds = {...state.keepAlbumIds, ...toKeep};
      state = state.copyWith(keepAlbumIds: keepAlbumIds);
      _persistExcludedAlbumIds(keepAlbumIds);
    }

    unawaited(_settingsRepository.write(.cleanupDefaultsInitialized, true));
  }

  Future<void> scanAssets() async {
    if (_userId == null) {
      return;
    }

    state = state.copyWith(isScanning: true);
    try {
      final result = await _cleanupService.getRemovalCandidates(
        _userId,
        state.cutoffDate,
        keepMediaType: state.keepMediaType,
        keepFavorites: state.keepFavorites,
        keepAlbumIds: state.keepAlbumIds,
      );

      state = state.copyWith(assetsToDelete: result.assets, totalBytes: result.totalBytes, isScanning: false);
    } catch (e) {
      state = state.copyWith(isScanning: false);
      rethrow;
    }
  }

  /// `bytes`: the room that what left took
  Future<({int deleted, int kept, int bytes})> deleteAssets() async {
    if (state.assetsToDelete.isEmpty) {
      return (deleted: 0, kept: 0, bytes: 0);
    }

    state = state.copyWith(isDeleting: true, checked: 0);
    var bytes = 0;
    try {
      final (:deleted, :kept) = await _cleanupService.removeStoredInDrime(
        state.assetsToDelete.map((a) => a.id).toList(),
        smallCopies: state.smallCopies,
        onFreed: (size) => bytes += size,
        progress: (done, _) {
          if (mounted) {
            state = state.copyWith(checked: done);
          }
        },
      );

      state = state.copyWith(assetsToDelete: [], isDeleting: false);

      return (deleted: deleted, kept: kept, bytes: bytes);
    } catch (e) {
      state = state.copyWith(isDeleting: false);
      rethrow;
    }
  }

  void reset() {
    // Only reset transient state, keep the persisted filter settings
    state = state.copyWith(assetsToDelete: [], isScanning: false, isDeleting: false);
  }
}
