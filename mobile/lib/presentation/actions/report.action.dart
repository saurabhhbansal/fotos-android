import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/widgets/sharing/shared_report.dart';

/// Reports a photo somebody else put into a shared album
class ReportAction extends ActionBuilder {
  final String album;
  final String asset;

  const ReportAction({required this.album, required this.asset});

  @override
  ActionItem create(BuildContext context, WidgetRef ref) => .new(
    icon: Icons.report_outlined,
    label: context.t.shared_report_ask,
    onAction: () async {
      final router = context.router;
      if (await SharedReportPage.ofPhoto(context, album, asset)) {
        // it is not there any more
        await router.maybePop();
      }
    },
  );
}
