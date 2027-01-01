import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/whats_new.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/whats_new/whats_new_items.widget.dart';
import 'package:immich_mobile/providers/whats_new.provider.dart';

/// Under About: the last versions, one below the other
@RoutePage()
class WhatsNewPage extends ConsumerWidget {
  const WhatsNewPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final versions = ref.watch(whatsNewVersionsProvider).valueOrNull ?? const <WhatsNew>[];
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: Text(context.t.whats_new)),
      body: ListView.separated(
        padding: const EdgeInsets.fromLTRB(28, 20, 28, 40),
        itemCount: versions.length,
        separatorBuilder: (_, _) => const SizedBox(height: 40),
        itemBuilder: (context, index) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 20,
          children: [
            Semantics(
              header: true,
              child: Text(
                versions[index].name,
                style: context.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            WhatsNewItems(items: versions[index].items),
          ],
        ),
      ),
    );
  }
}
