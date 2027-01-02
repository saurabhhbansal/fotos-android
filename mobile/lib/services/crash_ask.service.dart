import 'package:flutter/foundation.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/utils/report_rules.dart';

/// Whether to ask for a report after a crash. `noteStart` tells of one, from Android's notes on how earlier runs ended.
abstract final class CrashAsk {
  /// How the run ended that a report should be asked for; null while there is nothing to ask
  static final due = ValueNotifier<String?>(null);

  /// The setting, on until switched off
  static bool get enabled => Store.tryGet(StoreKey.reportAfterCrash) ?? true;

  static Future<void> crashed(DateTime at, String how) async {
    final last = Store.tryGet(StoreKey.reportAskedAt);
    final asked = last == null ? null : DateTime.fromMillisecondsSinceEpoch(last);
    if (enabled && ReportRules.asks(crashed: at, asked: asked, now: DateTime.now())) {
      due.value = how;
    }
  }

  /// The page is on screen
  static Future<void> asked() {
    due.value = null;
    return Store.put(StoreKey.reportAskedAt, DateTime.now().millisecondsSinceEpoch);
  }
}
