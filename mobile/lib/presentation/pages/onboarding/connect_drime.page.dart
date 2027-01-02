import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:immich_mobile/drime/drime_login.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Connects Drime, then goes back to where it came from
@RoutePage()
class ConnectDrimePage extends StatelessWidget {
  const ConnectDrimePage({super.key});

  @override
  Widget build(BuildContext context) =>
      Scaffold(appBar: AppBar(), body: const DrimeLogin(), bottomNavigationBar: const _VersionAndLogs());
}

/// What is needed when a sign-in doesn't work
class _VersionAndLogs extends HookWidget {
  const _VersionAndLogs();

  @override
  Widget build(BuildContext context) {
    final version = useFuture(useMemoized(PackageInfo.fromPlatform)).data?.version;
    const style = TextStyle(fontWeight: FontWeight.bold, fontFamily: 'GoogleSansCode');
    return SafeArea(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (version != null) Text('v$version', style: style.copyWith(color: context.colorScheme.onSurfaceSecondary)),
          TextButton(
            onPressed: () => unawaited(context.pushRoute(const AppLogRoute())),
            child: Text(context.t.profile_drawer_app_logs, style: style.copyWith(color: context.primaryColor)),
          ),
        ],
      ),
    );
  }
}
