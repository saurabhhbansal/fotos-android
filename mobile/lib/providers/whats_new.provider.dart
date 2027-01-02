import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/whats_new.model.dart';
import 'package:immich_mobile/domain/services/whats_new.service.dart';

final whatsNewServiceProvider = Provider((ref) => const WhatsNewService());

final whatsNewVersionsProvider = FutureProvider<List<WhatsNew>>((ref) => ref.watch(whatsNewServiceProvider).versions());
