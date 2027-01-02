import 'package:flutter/material.dart';
import 'package:immich_mobile/domain/models/whats_new.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/whats_new/whats_new_items.widget.dart';

/// The sheet after an update
Future<void> showWhatsNewSheet(BuildContext context, WhatsNew news) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  useSafeArea: true,
  isScrollControlled: true,
  builder: (_) => _WhatsNewSheet(news: news),
);

class _WhatsNewSheet extends StatelessWidget {
  final WhatsNew news;

  const _WhatsNewSheet({required this.news});

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(32, 40, 32, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 24,
            children: [
              Semantics(
                header: true,
                child: Text(
                  context.t.whats_new_in_fotos,
                  style: context.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              WhatsNewItems(items: news.items),
            ],
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(32, 8, 32, 16),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.t.continue$)),
        ),
      ),
    ],
  );
}
