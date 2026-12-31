import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/widgets/forms/pin_verification_form.dart';

/// The PIN that earlier versions had for the locked folder. It is asked for only on a phone without a lock of its own. The
/// page closes with true once it was right.
@RoutePage()
class PinAuthPage extends StatelessWidget {
  const PinAuthPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.t.locked_folder)),
    body: ListView(
      padding: const EdgeInsets.only(top: 36),
      children: [
        Center(
          child: PinVerificationForm(
            autoFocus: true,
            onSuccess: (_) => context.mounted ? context.maybePop(true) : null,
          ),
        ),
      ],
    ),
  );
}
