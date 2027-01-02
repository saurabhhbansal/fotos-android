import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/account.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/widgets/common/app_bar_dialog/account_avatar.dart';

class AppBarProfileInfoBox extends HookConsumerWidget {
  const AppBarProfileInfoBox({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authProvider);
    final user = ref.watch(currentUserProvider);

    Widget buildUserProfileImage() {
      if (user == null) {
        return const CircleAvatar(
          radius: 20,
          backgroundImage: AssetImage('assets/fotos-logo.png'),
          backgroundColor: Colors.transparent,
        );
      }

      return AccountAvatar(size: 44, user: user);
    }

    final counts = ref.watch(accountCountsProvider).valueOrNull;
    final hasPicture = ref.watch(accountPictureProvider).valueOrNull != null;

    Future<void> changePicture() async {
      final picture = ref.read(accountPictureProvider.notifier);
      var isChoosing = !hasPicture;
      if (hasPicture) {
        final choice = await showModalBottomSheet<bool>(
          context: context,
          builder: (context) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.photo_outlined),
                  title: Text(context.t.account_picture_choose),
                  onTap: () => Navigator.of(context).pop(true),
                ),
                ListTile(
                  leading: const Icon(Icons.delete_outline_rounded),
                  title: Text(context.t.account_picture_remove),
                  onTap: () => Navigator.of(context).pop(false),
                ),
              ],
            ),
          ),
        );
        if (choice == null) {
          return;
        }
        isChoosing = choice;
      }
      await (isChoosing ? picture.choose() : picture.remove());
    }

    return ListTile(
      minLeadingWidth: 50,
      leading: Semantics(
        button: true,
        label: context.t.account_picture_choose,
        child: GestureDetector(
          onTap: user == null ? null : () => unawaited(changePicture()),
          child: AbsorbPointer(child: buildUserProfileImage()),
        ),
      ),
      title: Text(
        authState.name,
        style: context.textTheme.titleMedium?.copyWith(color: context.primaryColor, fontWeight: FontWeight.w500),
      ),
      trailing: const _RefreshButton(),
      subtitle: Text(
        [
          authState.userEmail,
          if (counts != null)
            '${context.t.account_photos(count: counts.photos)}, ${context.t.account_videos(count: counts.videos)}',
        ].join('\n'),
        style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceSecondary),
      ),
    );
  }
}

/// Looks in Drime for what is new there
class _RefreshButton extends HookConsumerWidget {
  const _RefreshButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isBusy = useState(false);

    Future<void> refresh() async {
      isBusy.value = true;
      await ref.read(backgroundSyncProvider).syncRemote();
      if (context.mounted) {
        isBusy.value = false;
      }
    }

    return isBusy.value
        ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
        : IconButton(
            tooltip: context.t.refresh,
            onPressed: () => unawaited(refresh()),
            icon: const Icon(Icons.refresh, size: 20),
          );
  }
}
