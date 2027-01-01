import 'dart:convert';
import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// The build for Google Play (`scripts/play-build.sh`): the store updates it, and its links lead only to plain pages, where
/// nothing is offered or paid for. It is a constant, so that the other build's addresses are not even in the file.
const isFromPlay = String.fromEnvironment('FOTOS_STORE') == 'play';

const fotosSource = 'https://github.com/saurabhhbansal/fotos-android';
const fotosWebsite = 'https://fotos.saurabhbansal.dev/';
const fotosPrivacy = '${fotosWebsite}android/privacy/';
const fotosTerms = '${fotosWebsite}android/terms/';
const fotosSupport = '${fotosWebsite}android/support/';

const fotosSourcePage = isFromPlay ? '$fotosSource/tree/main/mobile' : fotosSource;
const fotosReportPage = isFromPlay ? fotosSupport : '$fotosSource/issues';

typedef AppUpdate = ({String version, Uri page});

/// Is [version] newer than [current]? A beta comes before the release it leads to.
bool isNewer(String version, String current) {
  final (a, b) = (_parts(version), _parts(current));
  if (a == null || b == null) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return a[i] > b[i];
    }
  }
  return false;
}

/// Of "v1.3", "1.3.0" or "v1.3.1-beta.2+7": the three numbers, then the beta's; a release counts as after all its betas
List<int>? _parts(String version) {
  final match = RegExp(r'^v?(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:-beta\.(\d+))?(?:\+.*)?$').firstMatch(version.trim());
  if (match == null) {
    return null;
  }
  const release = 1 << 30;
  return [for (var i = 1; i <= 3; i++) int.parse(match.group(i) ?? '0'), int.tryParse(match.group(4) ?? '') ?? release];
}

bool _isBeta(String version) => version.contains('-beta.');

/// The newest published version, if it is newer than this one and has an app to install. A finished version hears of
/// finished versions only, a beta of both.
AppUpdate? newest(List<Object?> releases, String current) {
  AppUpdate? best;
  for (final release in releases) {
    if (release case {
      'tag_name': final String tag,
      'html_url': final String page,
      'assets': final List assets,
    } when release['draft'] != true && assets.any((asset) => '${(asset as Map)['name']}'.endsWith('.apk'))) {
      final isForBetas = release['prerelease'] == true || _isBeta(tag);
      if ((_isBeta(current) || !isForBetas) && isNewer(tag, best?.version ?? current)) {
        best = (version: tag.replaceFirst('v', ''), page: Uri.parse(page));
      }
    }
  }
  return best;
}

/// Asks for a newer version, and remembers what it found
class UpdateCheck {
  static const _every = Duration(hours: 6);

  /// This app's version
  final Future<String> Function() current;
  final Future<List<Object?>> Function() releases;

  /// What was found last, kept between starts
  final String? Function() read;
  final Future<void> Function(String?) write;
  final DateTime Function() now;
  DateTime? _asked;

  UpdateCheck({
    this.current = _ownVersion,
    this.releases = _askGitHub,
    this.read = _readFound,
    this.write = _writeFound,
    this.now = DateTime.now,
  });

  /// Whether to ask again when the app comes back
  bool get isDue => _asked == null || now().difference(_asked!) >= _every;

  /// The newer version there is. Without a connection the one seen last, until it is installed.
  Future<AppUpdate?> find() async {
    final version = await current();
    try {
      final found = newest(await releases(), version);
      _asked = now();
      await write(found == null ? null : jsonEncode({'version': found.version, 'page': '${found.page}'}));
      return found;
    } on Exception {
      if (_seen() case final seen? when isNewer(seen.version, version)) {
        return seen;
      }
      rethrow;
    }
  }

  AppUpdate? _seen() {
    final text = read();
    if (text == null) {
      return null;
    }
    final json = jsonDecode(text) as Map<String, dynamic>;
    return (version: json['version'] as String, page: Uri.parse(json['page'] as String));
  }
}

Future<String> _ownVersion() async => (await PackageInfo.fromPlatform()).version;

String? _readFound() => Store.tryGet(StoreKey.newerApp);

Future<void> _writeFound(String? found) =>
    found == null ? Store.delete(StoreKey.newerApp) : Store.put(StoreKey.newerApp, found);

final updateCheckProvider = Provider((ref) => UpdateCheck());

final appUpdateProvider = FutureProvider<AppUpdate?>(
  (ref) async => isFromPlay ? null : await ref.watch(updateCheckProvider).find(),
);

/// Asks GitHub, where Fotos is published. Nothing about the person or the phone goes along.
Future<List<Object?>> _askGitHub() async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = 'Fotos';
  try {
    final uri = Uri.parse('https://api.github.com/repos/saurabhhbansal/fotos-android/releases?per_page=20');
    final response = await (await client.getUrl(uri)).close().timeout(const Duration(seconds: 20));
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw HttpException('${response.statusCode}');
    }
    return jsonDecode(await utf8.decodeStream(response)) as List<Object?>;
  } finally {
    client.close(force: true);
  }
}
