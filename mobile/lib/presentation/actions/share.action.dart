import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/utils/bytes_units.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

final _stateProvider = Provider.family.autoDispose<List<BaseAsset>?, ActionSource>((ref, source) {
  final assets = ref.watch(assetsActionProvider(source));
  final shareable = assets.toList(growable: false);
  return shareable.isEmpty ? null : shareable;
}, dependencies: [assetsActionProvider]);

class ShareAction extends AssetActionBuilder {
  const ShareAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final assets = ref.watch(_stateProvider(source));
    if (assets == null) {
      return null;
    }

    return .new(
      icon: CurrentPlatform.isAndroid ? Icons.share_rounded : Icons.ios_share_rounded,
      label: context.t.share,
      onAction: () => shareAssets(context, ref, assets),
    );
  }
}

/// Chooses first what goes along, and shares right after. The choice stays for the next time.
class ShareOptionsAction extends AssetActionBuilder {
  const ShareOptionsAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final assets = ref.watch(_stateProvider(source));
    if (assets == null) {
      return null;
    }

    return .new(
      icon: Icons.tune_rounded,
      label: context.t.share_options,
      onAction: () async {
        final isSharing = await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => const ShareOptionsSheet(),
        );
        if (isSharing == true && context.mounted) {
          await shareAssets(context, ref, assets);
        }
      },
    );
  }
}

Future<void> shareAssets(BuildContext context, WidgetRef ref, List<BaseAsset> assets) async {
  final cancelCompleter = Completer<void>();
  final progress = ValueNotifier<double?>(null);
  final mediaRepository = ref.read(assetMediaRepositoryProvider);
  final toastService = ref.read(toastServiceProvider);
  final options = ref.read(appConfigProvider).share;
  final t = context.t;

  // The phone must not fall asleep over many photos.
  unawaited(WakelockPlus.enable());
  await showDialog(
    context: context,
    barrierDismissible: false,
    useRootNavigator: false,
    builder: (dialogContext) {
      void finish({required int shared, required int missing}) {
        if (cancelCompleter.isCompleted || !dialogContext.mounted) {
          return;
        }
        if (shared == 0) {
          unawaited(.value(toastService.error(t.share_failed)));
        } else if (missing > 0) {
          unawaited(.value(toastService.error(t.share_missing(count: missing))));
        }
        dialogContext.pop();
      }

      unawaited(
        mediaRepository
            .shareAssets(
              assets,
              context,
              options: options,
              cancelCompleter: cancelCompleter,
              onAssetDownloadProgress: (value) => progress.value = value,
            )
            .then<void>(
              (result) {
                if (result.shared > 0 && DrimeService.isRunning) {
                  unawaited(DrimeService.instance.noteShared(assets.map(photoName).toList()));
                }
                finish(shared: result.shared, missing: result.missing);
              },
              onError: (Object error) {
                if (error is! NotEnoughSpace) {
                  return finish(shared: 0, missing: assets.length);
                }
                if (dialogContext.mounted) {
                  unawaited(
                    .value(
                      toastService.error(
                        t.share_no_space(need: formatBytes(error.need), free: formatBytes(max(0, error.free))),
                      ),
                    ),
                  );
                  dialogContext.pop();
                }
              },
            ),
      );

      return _SharePreparingDialog(progress: progress);
    },
  ).then((_) {
    if (!cancelCompleter.isCompleted) {
      cancelCompleter.complete();
    }
    progress.dispose();
    unawaited(WakelockPlus.disable());
  });
}

class ShareOptionsSheet extends ConsumerWidget {
  const ShareOptionsSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final options = ref.watch(appConfigProvider.select((config) => config.share));
    final settings = ref.read(settingsProvider);
    Widget toggle(String title, bool value, SettingsKey<bool> key, {String? about}) => SwitchListTile(
      title: Text(title),
      subtitle: about == null ? null : Text(about),
      value: value,
      onChanged: (value) => unawaited(settings.write(key, value)),
    );

    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: .min,
          crossAxisAlignment: .stretch,
          children: [
            Padding(
              padding: const .symmetric(horizontal: 16),
              child: Text(context.t.share_options, style: context.textTheme.titleLarge),
            ),
            toggle(context.t.share_options_location, options.location, .shareLocation),
            toggle(context.t.share_options_captions, options.captions, .shareCaptions),
            toggle(
              context.t.share_options_compatible,
              options.compatible,
              .shareCompatible,
              about: context.t.share_options_compatible_about,
            ),
            toggle(
              context.t.share_options_unedited,
              options.unedited,
              .shareUnedited,
              about: context.t.share_options_unedited_about,
            ),
            Padding(
              padding: const .all(16),
              child: FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text(context.t.share)),
            ),
          ],
        ),
      ),
    );
  }
}

class _SharePreparingDialog extends StatelessWidget {
  final ValueNotifier<double?> progress;

  const _SharePreparingDialog({required this.progress});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      content: Column(
        mainAxisSize: .min,
        children: [
          Container(margin: const .only(bottom: 12), child: Text(context.t.share_dialog_preparing)),
          SizedBox(
            width: 240,
            child: ValueListenableBuilder<double?>(
              valueListenable: progress,
              builder: (context, value, _) {
                final percent = value == null ? null : (value * 100).clamp(0, 100);
                return Column(
                  mainAxisSize: .min,
                  children: [
                    LinearProgressIndicator(value: value, minHeight: 8.0),
                    if (percent != null)
                      Container(margin: const .only(top: 8), child: Text('${percent.toStringAsFixed(0)}%')),
                  ],
                );
              },
            ),
          ),
        ],
      ),
      // (closing it cancels)
      actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.t.cancel))],
    );
  }
}
