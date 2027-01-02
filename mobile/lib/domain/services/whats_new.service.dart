import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/whats_new.model.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Which news to show, and when. The same rules as on the iPhone.
class WhatsNewService {
  /// This app's version
  final Future<String> Function() version;

  /// The list as it lies in the app
  final Future<String> Function() list;

  /// The version the news were last shown in
  final String? Function() read;
  final Future<void> Function(String) write;

  const WhatsNewService({
    this.version = _ownVersion,
    this.list = _bundled,
    this.read = _readSeen,
    this.write = _writeSeen,
  });

  /// The versions this app tells about, newest first
  Future<List<WhatsNew>> versions() async {
    final all = [
      for (final entry in jsonDecode(await list()) as List) WhatsNew.fromJson(entry as Map<String, dynamic>),
    ];
    final current = WhatsNew(version: await version(), name: '', items: const []);
    return current.isBeta ? all : all.where((entry) => !entry.isBeta).toList();
  }

  /// For somebody new, before they sign in: what the app can do, once. Null for everybody who has seen news here.
  Future<WhatsNew?> takeWelcome() async {
    if (read() != null) {
      return null;
    }
    final all = await versions();
    await write(await version());
    // the oldest entry tells what the app can do
    return all.lastOrNull;
  }

  /// What is new to show now, once for each version, or null
  Future<WhatsNew?> takeDue() async {
    final all = await versions();
    final seen = read();
    if (all.isEmpty) {
      return null;
    }
    final current = await version();
    final news = all.first;
    if (isNewer(news.version, current) || (seen != null && !isNewer(news.version, seen))) {
      return null;
    }
    await write(current);
    return news;
  }
}

Future<String> _ownVersion() async => (await PackageInfo.fromPlatform()).version;

Future<String> _bundled() => rootBundle.loadString('assets/whats-new.json');

String? _readSeen() => Store.tryGet(StoreKey.seenNews);

Future<void> _writeSeen(String version) => Store.put(StoreKey.seenNews, version);
