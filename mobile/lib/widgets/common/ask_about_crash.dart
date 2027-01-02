import 'package:flutter/material.dart';
import 'package:immich_mobile/services/crash_ask.service.dart';

/// Calls [ask] for a crash of an earlier run that is due. Like the iPhone app, only while the page around it is the one in
/// front: over a photo or a sheet the question would interrupt, so it waits until that is closed.
class AskAboutCrash extends StatefulWidget {
  const AskAboutCrash({super.key, required this.ask, required this.child});

  /// [crash]: how that run ended
  final void Function(BuildContext context, String crash) ask;

  final Widget child;

  @override
  State<AskAboutCrash> createState() => _AskAboutCrashState();
}

class _AskAboutCrashState extends State<AskAboutCrash> {
  @override
  void initState() {
    super.initState();
    CrashAsk.due.addListener(_askWhenInFront);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // also each time the page comes to the front again, as this depends on whether it is there
    if (ModalRoute.isCurrentOf(context) ?? false) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _askWhenInFront());
    }
  }

  @override
  void dispose() {
    CrashAsk.due.removeListener(_askWhenInFront);
    super.dispose();
  }

  /// The note about the earlier run may come only after the page is up
  void _askWhenInFront() {
    final crash = CrashAsk.due.value;
    if (crash != null && mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      widget.ask(context, crash);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
