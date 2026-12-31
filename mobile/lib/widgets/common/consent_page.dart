import 'package:flutter/material.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';

typedef ConsentPoint = (IconData icon, String text);

/// A question before the app uses data for something new: what is used for what, where it goes, and the answers
/// (`ConsentPage` of the iPhone app). Without an answer nothing happens, and going back is none.
class ConsentPage extends StatelessWidget {
  final IconData icon;
  final String title;
  final List<ConsentPoint> points;
  final String yes;
  final String? no;

  /// null while nothing can be answered
  final void Function(bool isYes)? onAnswer;
  final List<Widget> extra;

  const ConsentPage({
    super.key,
    required this.icon,
    required this.title,
    required this.points,
    required this.yes,
    this.no,
    required this.onAnswer,
    this.extra = const [],
  });

  @override
  Widget build(BuildContext context) {
    final onAnswer = this.onAnswer;
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(28, 40, 28, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Icon(icon, size: 48, color: context.primaryColor),
                          ),
                          const SizedBox(height: 16),
                          Semantics(
                            header: true,
                            child: Text(
                              title,
                              style: context.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
                            ),
                          ),
                          const SizedBox(height: 20),
                          for (final (icon, text) in points)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 18),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                spacing: 16,
                                children: [
                                  Icon(icon, color: context.primaryColor),
                                  Expanded(child: Text(text, style: context.textTheme.bodyLarge)),
                                ],
                              ),
                            ),
                          ...extra,
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 8, 28, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 8,
                      children: [
                        FilledButton(
                          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                          onPressed: onAnswer == null ? null : () => onAnswer(true),
                          child: Text(yes),
                        ),
                        if (no case final no?)
                          FilledButton.tonal(
                            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                            onPressed: onAnswer == null ? null : () => onAnswer(false),
                            child: Text(no),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
