import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/providers/user.provider.dart';

/// The address Drime is signed in with, null while it isn't
final cloudAccountProvider = Provider.autoDispose<String?>((ref) {
  final user = ref.watch(currentUserProvider);
  // signing out removes the sign-in at once, the user provider keeps the last one until it is made again
  return Store.tryGet(StoreKey.accessToken) == null ? null : user?.email;
});
