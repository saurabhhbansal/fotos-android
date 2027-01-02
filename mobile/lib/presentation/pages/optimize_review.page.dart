import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/optimize.model.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/drime/drime_proof.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/storage/freed_dialog.widget.dart';
import 'package:immich_mobile/presentation/widgets/timeline/timeline.widget.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/restore.provider.dart';
import 'package:immich_mobile/providers/infrastructure/timeline.provider.dart';
import 'package:immich_mobile/providers/optimize_storage.provider.dart';
import 'package:immich_mobile/utils/bytes_units.dart';
import 'package:immich_mobile/utils/error_handler.dart';

/// What Optimize Storage has ready, and the button that removes exactly that from the phone.
@RoutePage()
class OptimizeReviewPage extends ConsumerStatefulWidget {
  const OptimizeReviewPage({super.key});

  @override
  ConsumerState<OptimizeReviewPage> createState() => _OptimizeReviewPageState();
}

class _OptimizeReviewPageState extends ConsumerState<OptimizeReviewPage> {
  /// Taken once when the page opens: the background work goes on changing the list.
  late final Future<({Map<String, ProvenFile> files, List<LocalAsset> assets})> _batch = _load();
  bool _isRemoving = false;

  Future<({Map<String, ProvenFile> files, List<LocalAsset> assets})> _load() async {
    final files = await ref.read(optimizeStorageProvider).batch();
    final localAssets = ref.read(driftProvider).localAssetRepository;
    final assets = <LocalAsset>[for (final id in files.keys) ?await localAssets.getById(id)];
    return (files: files, assets: assets);
  }

  Future<void> _remove(Map<String, ProvenFile> files) async {
    setState(() => _isRemoving = true);
    try {
      final (:deleted, :kept, :bytes) = await ref.read(optimizeStorageProvider).freeUp(files);
      if (!mounted) {
        return;
      }
      if (deleted > 0) {
        await showDialog<void>(
          context: context,
          builder: (_) => FreedDialog(deletedCount: deleted, keptCount: kept, freedBytes: bytes),
        );
      }
      if (mounted) {
        unawaited(context.maybePop());
      }
    } catch (error, stack) {
      handleError(error, stack: stack, description: 'Failed to free up space');
    } finally {
      if (mounted) {
        setState(() => _isRemoving = false);
      }
    }
  }

  Future<void> _notNow() async {
    await ref.read(optimizeStorageProvider).later(const Duration(days: 1));
    if (mounted) {
      unawaited(context.maybePop());
    }
  }

  @override
  Widget build(BuildContext context) {
    // (nothing leaves the phone while originals are on their way back to it)
    final isRestoring = ref.watch(restoreProvider).valueOrNull?.state.isActive ?? false;

    return FutureBuilder(
      future: _batch,
      builder: (context, snapshot) {
        final batch = snapshot.data;
        final files = batch?.files ?? const <String, ProvenFile>{};
        return Scaffold(
          appBar: AppBar(
            title: Text(
              batch == null || files.isEmpty
                  ? context.t.free_up_space
                  : context.t.optimize_card_title(space: formatBytes(OptimizeState.sizeOf(files))),
            ),
          ),
          body: switch (batch) {
            null => const Center(child: CircularProgressIndicator()),
            (assets: [], files: _) => Center(child: Text(context.t.optimize_nothing)),
            _ => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(context.t.optimize_review_about(count: files.length), textAlign: TextAlign.center),
                ),
                Expanded(child: _Grid(assets: batch.assets)),
              ],
            ),
          },
          bottomNavigationBar: SafeArea(
            minimum: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (isRestoring) Text(context.t.cleanup_restoring, textAlign: TextAlign.center),
                FilledButton(
                  onPressed: files.isEmpty || _isRemoving || isRestoring ? null : () => unawaited(_remove(files)),
                  child: Text(_isRemoving ? context.t.cleanup_deleting : context.t.optimize_remove),
                ),
                TextButton(onPressed: _isRemoving ? null : _notNow, child: Text(context.t.not_now)),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Grid extends StatelessWidget {
  const _Grid({required this.assets});

  final List<LocalAsset> assets;

  @override
  Widget build(BuildContext context) => ProviderScope(
    overrides: [
      timelineServiceProvider.overrideWith((ref) {
        final timeline = ref
            .watch(timelineFactoryProvider)
            .fromAssetsWithBuckets(assets.cast<BaseAsset>(), TimelineOrigin.search);
        ref.onDispose(timeline.dispose);
        return timeline;
      }),
    ],
    child: const Timeline(appBar: null, bottomSheet: null, groupBy: GroupAssetsBy.day, readOnly: true),
  );
}
