import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:logging/logging.dart';

final uploadRepositoryProvider = Provider((ref) => UploadRepository());

class UploadRepository {
  final Logger logger = Logger('UploadRepository');
  void Function(TaskStatusUpdate)? onUploadStatus;
  void Function(TaskProgressUpdate)? onTaskProgress;

  UploadRepository() {
    FileDownloader().registerCallbacks(
      group: kBackupGroup,
      taskStatusCallback: (update) => onUploadStatus?.call(update),
      taskProgressCallback: (update) => onTaskProgress?.call(update),
    );
    FileDownloader().registerCallbacks(
      group: kBackupLivePhotoGroup,
      taskStatusCallback: (update) => onUploadStatus?.call(update),
      taskProgressCallback: (update) => onTaskProgress?.call(update),
    );
    FileDownloader().registerCallbacks(
      group: kManualUploadGroup,
      taskStatusCallback: (update) => onUploadStatus?.call(update),
      taskProgressCallback: (update) => onTaskProgress?.call(update),
    );
  }

  Future<List<bool>> enqueueBackgroundAll(List<UploadTask> tasks) {
    return FileDownloader().enqueueAll(tasks);
  }

  Future<void> deleteDatabaseRecords(String group) {
    return FileDownloader().database.deleteAllRecords(group: group);
  }

  Future<int> reset(String group) {
    return FileDownloader().reset(group: group);
  }

  /// Get a list of tasks that are ENQUEUED or RUNNING
  Future<List<Task>> getActiveTasks(String group) {
    return FileDownloader().allTasks(group: group);
  }

  static int? _millis(String? date) => date == null ? null : DateTime.parse(date).millisecondsSinceEpoch;

  Future<void> start() {
    return FileDownloader().start();
  }

  /// Hands a file of this phone to the backup in Drime (`DrimeLibrary.backUp`), which reads it itself. [fields] may also
  /// say its album, place, size and SHA-256. Without `fileCreatedAt` the day is read from the file.
  Future<UploadResult> uploadFile({
    required File file,
    required String originalFileName,
    required Map<String, String> fields,
    required Completer<void>? cancelToken,
    void Function(int bytes, int totalBytes)? onProgress,
    required String logContext,
  }) async {
    if (cancelToken?.isCompleted ?? false) {
      return UploadResult.cancelled();
    }
    try {
      final id = await DrimeService.instance.backUp(
        {
          'path': file.path,
          'name': originalFileName,
          'album': fields['album'],
          'taken': _millis(fields['fileCreatedAt']),
          if (fields['fileCreatedAt'] == null) 'modified': _millis(fields['fileModifiedAt']),
          for (final key in const ['latitude', 'longitude']) key: double.tryParse(fields[key] ?? ''),
          for (final key in const ['width', 'height']) key: int.tryParse(fields[key] ?? ''),
          'checksum': fields['checksum'],
          'localId': fields['localId'],
          'instead': ?fields['instead'],
          'editOf': ?fields['editOf'],
          if (fields['editOf'] != null) 'isPreviousUsed': fields['isPreviousUsed'] == 'true',
          'isFavorite': fields['isFavorite'] == 'true',
        },
        progress: onProgress,
        cancel: cancelToken?.future,
      );
      return UploadResult.success(remoteAssetId: id);
    } on DrimeException catch (error) {
      if (error.status == DrimeService.cancelled) {
        logger.warning("Upload $logContext was cancelled");
        return UploadResult.cancelled();
      }
      return UploadResult.error(statusCode: error.status, errorMessage: error.message);
    } catch (error, stackTrace) {
      logger.warning("Error uploading $logContext", error, stackTrace);
      return UploadResult(
        isSuccess: false,
        isCancelled: false,
        errorMessage: 'The backup was interrupted.',
        error: error,
      );
    }
  }
}

class UploadResult {
  final bool isSuccess;
  final bool isCancelled;
  final String? remoteAssetId;
  final String? errorMessage;
  final int? statusCode;
  final Object? error;

  const UploadResult({
    required this.isSuccess,
    required this.isCancelled,
    this.remoteAssetId,
    this.errorMessage,
    this.statusCode,
    this.error,
  });

  factory UploadResult.success({required String remoteAssetId}) {
    return UploadResult(isSuccess: true, isCancelled: false, remoteAssetId: remoteAssetId);
  }

  factory UploadResult.error({String? errorMessage, int? statusCode}) {
    return UploadResult(isSuccess: false, isCancelled: false, errorMessage: errorMessage, statusCode: statusCode);
  }

  factory UploadResult.cancelled() {
    return const UploadResult(isSuccess: false, isCancelled: true);
  }
}
