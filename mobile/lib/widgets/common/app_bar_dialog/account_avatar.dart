import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/user.model.dart';
import 'package:immich_mobile/providers/infrastructure/account.provider.dart';
import 'package:immich_mobile/widgets/common/user_circle_avatar.dart';

/// The signed-in person's picture: the one chosen on this phone, or else the initial.
class AccountAvatar extends ConsumerWidget {
  final UserDto user;
  final double size;
  final double opacity;

  const AccountAvatar({super.key, required this.user, this.size = 44, this.opacity = 1});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final picture = ref.watch(accountPictureProvider).valueOrNull;
    if (picture == null) {
      return UserCircleAvatar(user: user, size: size, opacity: opacity, hasBorder: true);
    }
    return ClipOval(
      child: Image.file(
        picture,
        width: size,
        height: size,
        fit: BoxFit.cover,
        opacity: AlwaysStoppedAnimation(opacity),
        errorBuilder: (_, _, _) => UserCircleAvatar(user: user, size: size, opacity: opacity, hasBorder: true),
      ),
    );
  }
}
