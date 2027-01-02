import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/whats_new.model.dart';
import 'package:immich_mobile/presentation/widgets/onboarding/clouds_step.widget.dart';
import 'package:immich_mobile/presentation/widgets/onboarding/welcome_step.widget.dart';
import 'package:immich_mobile/providers/whats_new.provider.dart';
import 'package:logging/logging.dart';

/// Where the app starts while nobody is signed in: for somebody new what it does first, then the clouds to connect
/// (`Onboarding` of the iPhone app). The question about the backup follows in the library.
@RoutePage()
class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key});

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  late final Future<WhatsNew?> _welcome = _takeWelcome();
  bool _isWelcomed = false;

  Future<WhatsNew?> _takeWelcome() async {
    try {
      return await ref.read(whatsNewServiceProvider).takeWelcome();
    } catch (error, stack) {
      Logger('LoginPage').warning('Could not read what to welcome with', error, stack);
      return null;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _welcome,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Scaffold();
      }
      final news = snapshot.data;
      return news == null || _isWelcomed
          ? const CloudsStep()
          : WelcomeStep(news: news, onContinue: () => setState(() => _isWelcomed = true));
    },
  );
}
