import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/widgets.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/privacy_shield.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/privacy_shield.provider.dart';
import 'package:immich_mobile/routing/router.dart';

/// A page that opens only with the phone's lock ([LockedGuard]), as it can show hidden photos: the locked folder and the
/// trash. It locks again as soon as it is left, and the list of recent apps never shows what is on it.
class LockedView extends ConsumerStatefulWidget {
  final Widget child;

  const LockedView({super.key, required this.child});

  @override
  ConsumerState<LockedView> createState() => _LockedViewState();
}

class _LockedViewState extends ConsumerState<LockedView> with WidgetsBindingObserver {
  late final PrivacyShield _shield = ref.read(privacyShieldProvider);
  bool _isShielded = false;
  bool _showOverlay = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_shield.raise().whenComplete(() => mounted ? setState(() => _isShielded = true) : null));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _shield.lower();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) {
      return;
    }
    if (state == AppLifecycleState.paused) {
      unawaited(ref.read(authProvider.notifier).lockPinCode());
      unawaited(context.navigateTo(const TabShellRoute()));
      return;
    }
    setState(() {
      _showOverlay = state != AppLifecycleState.resumed;
    });
  }

  /// The page stays under the cover: a question of Android or the notification shade is no leaving, and an action that asked
  /// the question goes on afterwards, at the same place in the page.
  @override
  Widget build(BuildContext context) => !_isShielded
      ? const SizedBox()
      : PopScope(
          onPopInvokedWithResult: (didPop, _) => didPop ? ref.read(authProvider.notifier).lockPinCode() : null,
          child: Offstage(offstage: _showOverlay, child: widget.child),
        );
}
