import 'package:flutter/material.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';

/// A page that is seen once or rarely (the first start, a question before data is used for something new): a picture, a
/// title and a sentence on top, rows in the cards of the settings below, and the answers pinned at the bottom, where they
/// stay while the rows scroll (`SetupPage` of the iPhone app).
class SetupPage extends StatelessWidget {
  final Widget picture;
  final String title;
  final String? message;
  final List<Widget> children;
  final List<Widget> answers;
  final PreferredSizeWidget? appBar;

  const SetupPage({
    super.key,
    required this.picture,
    required this.title,
    this.message,
    this.children = const [],
    this.answers = const [],
    this.appBar,
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: appBar,
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(24, appBar == null ? 40 : 8, 24, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SetupHeader(picture: picture, title: title, message: message),
                      const SizedBox(height: 24),
                      ...children,
                    ],
                  ),
                ),
              ),
              if (answers.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: answers),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The picture, the title and a sentence about it
class SetupHeader extends StatelessWidget {
  final Widget picture;
  final String title;
  final String? message;

  const SetupHeader({super.key, required this.picture, required this.title, this.message});

  @override
  Widget build(BuildContext context) => Column(
    spacing: 14,
    children: [
      ExcludeSemantics(child: picture),
      Semantics(
        header: true,
        child: Text(
          title,
          textAlign: TextAlign.center,
          style: context.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
        ),
      ),
      if (message case final message?)
        Text(
          message,
          textAlign: TextAlign.center,
          style: context.textTheme.bodyLarge?.copyWith(color: context.colorScheme.onSurfaceVariant),
        ),
    ],
  );
}

/// The picture of a page that has a symbol rather than a logo
class SetupSymbol extends StatelessWidget {
  final IconData icon;

  const SetupSymbol(this.icon, {super.key});

  @override
  Widget build(BuildContext context) => Icon(icon, size: 56, color: context.primaryColor);
}

/// Rows in one card, like those of the settings
class SetupCard extends StatelessWidget {
  final List<Widget> children;

  const SetupCard({super.key, required this.children});

  @override
  Widget build(BuildContext context) => Card(
    elevation: 0,
    clipBehavior: Clip.antiAlias,
    margin: const EdgeInsets.symmetric(vertical: 4),
    color: context.colorScheme.surfaceContainer,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(16))),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
  );
}

/// One of the answers at the bottom of a [SetupPage]: the main one filled, the others tonal, all equally big
class SetupAnswer extends StatelessWidget {
  final String label;

  /// null while it can't be chosen
  final VoidCallback? onPressed;
  final bool isMain;

  const SetupAnswer({super.key, required this.label, required this.onPressed, this.isMain = true});

  @override
  Widget build(BuildContext context) {
    final style = FilledButton.styleFrom(minimumSize: const Size.fromHeight(52));
    return isMain
        ? FilledButton(style: style, onPressed: onPressed, child: Text(label))
        : FilledButton.tonal(style: style, onPressed: onPressed, child: Text(label));
  }
}
