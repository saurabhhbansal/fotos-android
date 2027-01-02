import 'package:flutter/material.dart';
import 'package:immich_mobile/domain/models/whats_new.model.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/setup/setup_page.widget.dart';
import 'package:immich_mobile/presentation/widgets/whats_new/whats_new_items.widget.dart';
import 'package:immich_mobile/widgets/common/immich_logo.dart';

/// The first page of the first start: what the app does
class WelcomeStep extends StatelessWidget {
  final WhatsNew news;
  final VoidCallback onContinue;

  const WelcomeStep({super.key, required this.news, required this.onContinue});

  @override
  Widget build(BuildContext context) => SetupPage(
    picture: const ImmichLogo(size: 90),
    title: context.t.welcome_to_fotos,
    answers: [SetupAnswer(label: context.t.continue$, onPressed: onContinue)],
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: WhatsNewItems(items: news.items),
      ),
    ],
  );
}
