import 'dart:convert';
import 'dart:io';

import 'package:hooks_riverpod/hooks_riverpod.dart';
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

List<int>? _parts(String version) {
  final match = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)(?:-beta\.(\d+))?(?:\+.*)?$').firstMatch(version.trim());
  if (match == null) {
    return null;
  }
  const release = 1 << 30;
  return [for (var i = 1; i <= 3; i++) int.parse(match.group(i)!), int.tryParse(match.group(4) ?? '') ?? release];
}

/// The newest published version, if it is newer than this one and has an app to install.
AppUpdate? newest(List<Object?> releases, String current) {
  AppUpdate? best;
  for (final release in releases) {
    if (release case {
      'tag_name': final String tag,
      'html_url': final String page,
      'assets': final List assets,
    } when release['draft'] != true && assets.any((asset) => '${(asset as Map)['name']}'.endsWith('.apk'))) {
      if (isNewer(tag, best?.version ?? current)) {
        best = (version: tag.replaceFirst('v', ''), page: Uri.parse(page));
      }
    }
  }
  return best;
}

/// Asks GitHub, where Fotos is published. Nothing about the person or the phone goes along.
final appUpdateProvider = FutureProvider<AppUpdate?>((ref) async => isFromPlay ? null : await _ask());

Future<AppUpdate?> _ask() async {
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
    final releases = jsonDecode(await utf8.decodeStream(response)) as List;
    return newest(releases, (await PackageInfo.fromPlatform()).version);
  } finally {
    client.close(force: true);
  }
}
