import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:immich_mobile/domain/models/cloud_provider.model.dart';
import 'package:immich_mobile/drime/app_update.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/setup/setup_page.widget.dart';

/// A provider's logo on a white tile, as app icons stand in a list. It is never faded or recolored, as the companies ask.
class CloudLogo extends StatelessWidget {
  final CloudProvider provider;
  final double size;

  const CloudLogo({super.key, required this.provider, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final logo = provider.logo;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        padding: logo == null ? null : EdgeInsets.all(size * 0.18),
        decoration: BoxDecoration(
          color: logo == null ? context.colorScheme.surfaceContainerHighest : Colors.white,
          borderRadius: BorderRadius.circular(size * 0.24),
        ),
        child: switch (logo) {
          null => Icon(
            provider == CloudProvider.usb ? Icons.usb : Icons.dns_outlined,
            size: size * 0.5,
            color: context.colorScheme.onSurfaceVariant,
          ),
          _ when logo.endsWith('.svg') => SvgPicture.asset(logo),
          _ => Image.asset(logo),
        },
      ),
    );
  }
}

/// The providers as rows of one card, each with its logo, its name and how it stands (`CloudList` of the iPhone app)
class CloudList extends StatelessWidget {
  /// The address Drime is signed in with, null while it isn't
  final String? account;

  /// Drime ended the sign-in
  final bool needsSignIn;

  /// A provider that can be connected was tapped
  final void Function(CloudProvider provider) onOpen;
  final List<CloudProvider>? providers;

  const CloudList({super.key, required this.account, required this.needsSignIn, required this.onOpen, this.providers});

  @override
  Widget build(BuildContext context) => SetupCard(
    children: [
      for (final provider in providers ?? CloudProvider.listed(isStoreBuild: isFromPlay))
        _CloudRow(
          provider: provider,
          account: provider.isAvailable ? account : null,
          needsSignIn: provider.isAvailable && needsSignIn,
          onTap: provider.isAvailable ? () => onOpen(provider) : null,
        ),
    ],
  );
}

class _CloudRow extends StatelessWidget {
  final CloudProvider provider;
  final String? account;
  final bool needsSignIn;
  final VoidCallback? onTap;

  const _CloudRow({required this.provider, required this.account, required this.needsSignIn, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final isConnected = account != null && !needsSignIn;
    final quiet = context.colorScheme.onSurfaceVariant;
    final state = switch (provider) {
      _ when !provider.isAvailable => t.cloud_not_available,
      _ when needsSignIn => t.cloud_sign_in_again,
      _ => account ?? t.cloud_tap_to_connect,
    };
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: CloudLogo(provider: provider),
      title: Text(
        provider.brand ?? (provider == CloudProvider.usb ? t.cloud_usb : t.cloud_s3),
        style: context.textTheme.bodyLarge?.copyWith(
          fontWeight: FontWeight.w500,
          color: provider.isAvailable ? null : quiet,
        ),
      ),
      subtitle: Text(
        state,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: quiet),
      ),
      trailing: isConnected
          ? Icon(Icons.check_circle, color: Colors.green, semanticLabel: t.cloud_connected)
          : (provider.isAvailable ? Icon(Icons.chevron_right, color: quiet) : null),
      onTap: onTap,
    );
  }
}
