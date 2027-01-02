import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/background_visit.dart';
import 'package:immich_mobile/infrastructure/repositories/background_history.repository.dart';
import 'package:path_provider/path_provider.dart';

final backgroundHistoryRepositoryProvider = Provider(
  (_) => const BackgroundHistoryRepository(getApplicationSupportDirectory),
);

/// Read anew each time the page is opened
final backgroundHistoryProvider = FutureProvider.autoDispose<List<BackgroundVisit>>(
  (ref) => ref.watch(backgroundHistoryRepositoryProvider).read(),
);
