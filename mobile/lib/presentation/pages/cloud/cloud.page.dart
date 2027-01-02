import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_reconnect.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/cloud/cloud_list.widget.dart';
import 'package:immich_mobile/providers/infrastructure/cloud.provider.dart';
import 'package:immich_mobile/routing/router.dart';

/// Behind the profile picture: the clouds the library can be backed up to
@RoutePage()
class CloudPage extends ConsumerWidget {
  const CloudPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(cloudAccountProvider);
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: Text(context.t.cloud)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          CloudList(
            account: account,
            needsSignIn: ref.watch(reconnectProvider),
            onOpen: (_) => unawaited(context.pushRoute(const DrimeAccountRoute())),
          ),
        ],
      ),
    );
  }
}
