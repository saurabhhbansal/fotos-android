import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:immich_mobile/drime/drime_login.dart';
import 'package:immich_mobile/generated/translations.g.dart';

/// Signing in again after Drime ended the sign-in. Going back leaves everything as it is.
@RoutePage()
class ReconnectPage extends StatelessWidget {
  const ReconnectPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.t.reconnect_drime)),
    body: const DrimeLogin(isReconnect: true),
  );
}
