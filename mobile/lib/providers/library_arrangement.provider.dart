import 'dart:async';
import 'dart:convert';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/library_arrangement.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:logging/logging.dart';

/// Kept on this phone for each account, also after signing out
final libraryArrangementProvider = NotifierProvider<LibraryArranger, LibraryArrangement>(LibraryArranger.new);

class LibraryArranger extends Notifier<LibraryArrangement> {
  String? _account;

  static Map<String, dynamic> _saved() {
    try {
      return jsonDecode(Store.tryGet(StoreKey.libraryArrangement) ?? '{}') as Map<String, dynamic>;
    } on FormatException catch (error) {
      Logger('LibraryArranger').severe('The arrangement can not be read', error);
      return {};
    }
  }

  @override
  LibraryArrangement build() {
    _account = ref.watch(currentUserProvider.select((user) => user?.id));
    return switch (_saved()[_account]) {
      final Map<String, dynamic> json => LibraryArrangement.fromJson(json),
      _ => const LibraryArrangement(),
    };
  }

  void _change(LibraryArrangement next) {
    final account = _account;
    if (account == null) {
      return;
    }
    state = next;
    unawaited(Store.put(StoreKey.libraryArrangement, jsonEncode({..._saved(), account: next})));
  }

  /// [shown]: those of [known] that are there, in their new order
  void move<T extends Enum>(LibraryList list, Iterable<T> known, List<T> shown) {
    final all = LibraryArrangement.all(state.orders[list] ?? const [], [for (final value in known) value.name]);
    final order = LibraryArrangement.merge(all, [for (final value in shown) value.name]);
    _change(state.copyWith(orders: {...state.orders, list: order}));
  }

  void pin(String key) => _change(state.copyWith(pinned: {...state.pinned, key}.toList()));

  void unpin(String key) => _change(state.copyWith(pinned: [...state.pinned.where((other) => other != key)]));

  void movePinned(List<String> shown) => _change(state.copyWith(pinned: LibraryArrangement.merge(state.pinned, shown)));

  void fold(LibrarySection section, bool isFolded) => _change(
    state.copyWith(folded: isFolded ? {...state.folded, section.name} : ({...state.folded}..remove(section.name))),
  );

  /// The first order and the first pinned ones again
  void reset() => _change(LibraryArrangement(opened: state.opened));

  /// For the albums that the app's icon offers
  void noteOpened(String album) =>
      _change(state.copyWith(opened: {...state.opened, album: (state.opened[album] ?? 0) + 1}));
}

const _mostDays = 60;

/// The last days with photos. A camera whose clock is wrong doesn't put next year on top.
final recentDaysProvider = StreamProvider.autoDispose<List<TimeBucket>>((ref) {
  final users = ref.watch(timelineUsersProvider).valueOrNull ?? const [];
  if (users.isEmpty) {
    return Stream.value(const []);
  }
  final soon = DateTime.now().add(const Duration(days: 2));
  return ref
      .watch(driftProvider)
      .timelineRepository
      .main(users, .day)
      .bucketSource()
      .map((days) => days.cast<TimeBucket>().where((day) => day.date.isBefore(soon)).take(_mostDays).toList());
});

/// The latest photo of the day that is no screenshot, or else whatever there is
final dayCoverProvider = FutureProvider.autoDispose.family<BaseAsset?, TimeBucket>((ref, day) async {
  final users = ref.watch(timelineUsersProvider).valueOrNull ?? const [];
  final timelines = ref.watch(driftProvider).timelineRepository;
  final photos = await timelines.day(users, day.date, filter: .photos, showScreenshots: false).assetSource(0, 1);
  return photos.firstOrNull ?? (await timelines.day(users, day.date).assetSource(0, 1)).firstOrNull;
});
