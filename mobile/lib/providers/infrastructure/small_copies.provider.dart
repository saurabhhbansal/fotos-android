import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/small_copies.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';

final smallCopiesProvider = Provider((ref) => SmallCopies(ref.watch(driftProvider).freedAssetRepository));
