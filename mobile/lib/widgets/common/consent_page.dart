import 'package:flutter/material.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/presentation/widgets/setup/setup_page.widget.dart';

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
      child: SetupPage(
        picture: SetupSymbol(icon),
        title: title,
        answers: [
          SetupAnswer(label: yes, onPressed: onAnswer == null ? null : () => onAnswer(true)),
          if (no case final no?)
            SetupAnswer(label: no, isMain: false, onPressed: onAnswer == null ? null : () => onAnswer(false)),
        ],
        children: [
          SetupCard(
            children: [
              for (final (icon, text) in points)
                ListTile(
                  leading: Icon(icon, color: context.primaryColor),
                  title: Text(text),
                ),
            ],
          ),
          ...extra,
        ],
      ),
    );
  }
}
