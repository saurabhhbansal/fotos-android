import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/drime/category_rules.dart';
import 'package:immich_mobile/providers/infrastructure/categories.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:logging/logging.dart';
import 'package:stream_transform/stream_transform.dart';

/// (while a backup runs the library changes all the time)
const _pause = Duration(seconds: 30);

final timelineFilterProvider = Provider.autoDispose<({TimelineFilter filter, bool showScreenshots})>(
  (ref) => ref.watch(
    appConfigProvider.select(
      (config) => (filter: config.timeline.filter, showScreenshots: config.timeline.showScreenshots),
    ),
  ),
);

/// Which photos are screenshots, portraits and so on, as far as All Photos goes by it now. It stays up to date while
/// All Photos is there; the list of last time counts until then.
final timelineKindsProvider = Provider.autoDispose<void>((ref) {
  final (:filter, :showScreenshots) = ref.watch(timelineFilterProvider);
  final wanted = {if (filter.isKind) filter, if (!showScreenshots) TimelineFilter.screenshots};
  final user = ref.watch(currentUserProvider.select((user) => user?.id));
  if (wanted.isEmpty || user == null) {
    return;
  }
  final db = ref.watch(driftProvider);
  var isOver = false;

  Future<void> look() async {
    try {
      for (final kind in wanted) {
        final photos = await findPhotosOfKind(db, user, PhotoKind.values.byName(kind.name));
        if (isOver) {
          return;
        }
        await db.timelineRepository.setKind(kind, photos);
      }
    } catch (error, stack) {
      // with the next change
      Logger('TimelineKinds').warning('The kinds of photos could not be worked out', error, stack);
    }
  }

  unawaited(look());
  final changes = db.remoteAssetRepository.watchLibrary().audit(_pause).listen((_) => unawaited(look()));
  ref.onDispose(() {
    isOver = true;
    unawaited(changes.cancel());
  });
});
