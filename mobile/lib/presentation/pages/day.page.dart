import 'package:auto_route/auto_route.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/datetime_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/widgets/common/mesmerizing_sliver_app_bar.dart';

/// "Today", "Yesterday" or the date
String dayName(BuildContext context, DateTime day) {
  final now = DateTime.now();
  return switch (DateTime.utc(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime.utc(day.year, day.month, day.day)).inDays) {
    0 => context.t.today,
    1 => context.t.yesterday,
    _ => (day.year == now.year ? DateFormat.MMMd : DateFormat.yMMMd)(resolvedDateTimeLocale()).format(day),
  };
}

/// What All Photos shows of one day
@RoutePage()
class DayPage extends StatelessWidget {
  final DateTime day;

  const DayPage({super.key, required this.day});

  @override
  Widget build(BuildContext context) => ProviderScope(
    overrides: [
      timelineServiceProvider.overrideWith((ref) {
        final users = ref.watch(timelineUsersProvider).valueOrNull ?? const [];
        final service = ref.watch(timelineFactoryProvider).day(users, day);
        ref.onDispose(service.dispose);
        return service;
      }),
    ],
    child: Timeline(appBar: MesmerizingSliverAppBar(title: dayName(context, day))),
  );
}
