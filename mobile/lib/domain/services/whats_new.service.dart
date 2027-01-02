import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/whats_new.model.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// What to put before somebody: the news of a version, or for somebody new what the app can do
typedef DueNews = ({WhatsNew news, bool isWelcome});

/// Which news to show, and when. The same rules as on the iPhone.
class WhatsNewService {
  /// Kept in place of a version for somebody who signed in for the first time
  static const _newcomer = '';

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

  /// Somebody signs in who has never seen any news here: they get what the app can do, not a list of changes
  Future<void> welcomeNewcomer() async {
    if (read() == null) {
      await write(_newcomer);
    }
  }

  /// What to show now, once for each version, or null
  Future<DueNews?> takeDue() async {
    final all = await versions();
    final seen = read();
    if (all.isEmpty) {
      return null;
    }
    final current = await version();
    final isWelcome = seen == _newcomer;
    // the oldest entry tells what the app can do
    final news = isWelcome ? all.last : all.first;
    if (!isWelcome && (isNewer(news.version, current) || (seen != null && !isNewer(news.version, seen)))) {
      return null;
    }
    await write(current);
    return (news: news, isWelcome: isWelcome);
  }
}

Future<String> _ownVersion() async => (await PackageInfo.fromPlatform()).version;

Future<String> _bundled() => rootBundle.loadString('assets/whats-new.json');

String? _readSeen() => Store.tryGet(StoreKey.seenNews);

Future<void> _writeSeen(String version) => Store.put(StoreKey.seenNews, version);
