import 'package:immich_mobile/drime/drime_proof.dart';

/// What Optimize Storage keeps between its runs: the photos that are ready to be removed, each with what was compared,
/// and what it said about them.
class OptimizeState {
  /// By the id of the file on this phone
  final Map<String, ProvenFile> ready;

  /// Those that could not be confirmed: they are tried after all others.
  final Set<String> failed;

  final DateTime? snoozedUntil;

  /// How large the list was when a notification last told about it
  final int notifiedBytes;

  const OptimizeState({this.ready = const {}, this.failed = const {}, this.snoozedUntil, this.notifiedBytes = 0});

  int get bytes => sizeOf(ready);

  static int sizeOf(Map<String, ProvenFile> files) => files.values.fold(0, (sum, file) => sum + file.file.size);

  OptimizeState copyWith({
    Map<String, ProvenFile>? ready,
    Set<String>? failed,
    DateTime? Function()? snoozedUntil,
    int? notifiedBytes,
  }) => OptimizeState(
    ready: ready ?? this.ready,
    failed: failed ?? this.failed,
    snoozedUntil: snoozedUntil == null ? this.snoozedUntil : snoozedUntil(),
    notifiedBytes: notifiedBytes ?? this.notifiedBytes,
  );

  factory OptimizeState.fromJson(Map<String, dynamic> json) => OptimizeState(
    ready: {
      for (final MapEntry(:key, value: file as Map<String, dynamic>) in (json['ready'] as Map<String, dynamic>).entries)
        key: (
          remoteId: file['remoteId'] as String,
          sha256: file['sha256'] as String,
          file: (
            path: file['path'] as String,
            size: file['size'] as int,
            modified: DateTime.fromMicrosecondsSinceEpoch(file['modified'] as int),
            changed: DateTime.fromMicrosecondsSinceEpoch(file['changed'] as int),
          ),
        ),
    },
    failed: (json['failed'] as List).cast<String>().toSet(),
    snoozedUntil: switch (json['snoozedUntil']) {
      final int time => DateTime.fromMillisecondsSinceEpoch(time),
      _ => null,
    },
    notifiedBytes: json['notifiedBytes'] as int,
  );

  Map<String, dynamic> toJson() => {
    'ready': {
      for (final MapEntry(:key, :value) in ready.entries)
        key: {
          'remoteId': value.remoteId,
          'sha256': value.sha256,
          'path': value.file.path,
          'size': value.file.size,
          'modified': value.file.modified.microsecondsSinceEpoch,
          'changed': value.file.changed.microsecondsSinceEpoch,
        },
    },
    'failed': failed.toList(),
    'snoozedUntil': snoozedUntil?.millisecondsSinceEpoch,
    'notifiedBytes': notifiedBytes,
  };
}
