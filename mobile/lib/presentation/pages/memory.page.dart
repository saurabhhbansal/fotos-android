import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/presentation/widgets/images/image_provider.dart';
import 'package:immich_mobile/presentation/widgets/memory/memory_bottom_info.widget.dart';
import 'package:immich_mobile/presentation/widgets/memory/memory_card.widget.dart';
import 'package:immich_mobile/presentation/widgets/memory/memory_menu.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/haptic_feedback.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/photos_by_name.dart';
import 'package:immich_mobile/utils/system_ui.utils.dart';
import 'package:immich_mobile/widgets/memories/memory_epilogue.dart';
import 'package:immich_mobile/widgets/memories/memory_progress_indicator.dart';

/// Expects the current asset to be set via [assetViewerProvider] before navigating to this page
@RoutePage()
class MemoryPage extends ConsumerStatefulWidget {
  final List<Memory> memories;
  final int memoryIndex;

  const MemoryPage({required this.memories, required this.memoryIndex, super.key});

  static void setMemory(WidgetRef ref, Memory memory) {
    if (memory.assets.isNotEmpty) {
      ref.read(assetViewerProvider.notifier).setAsset(memory.assets.first);
    }
  }

  @override
  ConsumerState<MemoryPage> createState() => _MemoryPageState();
}

/// What is hidden or deleted meanwhile leaves the memories at once.
class _MemoryPageState extends ConsumerState<MemoryPage> {
  /// With what the person changed here, and whatever is hidden meanwhile
  late List<Memory> _all = widget.memories;
  late List<Memory> _memories = _all;
  Set<String>? _shown;
  late int _memoryIndex = widget.memoryIndex;
  int _assetIndex = 0;
  int _version = 0;
  late final StreamSubscription<Set<String>> _visible;

  @override
  void initState() {
    super.initState();
    _visible = ref
        .read(driftProvider)
        .remoteAssetRepository
        .watchVisible(widget.memories.expand((memory) => memory.assets).map(photoName))
        .listen(_show);
  }

  @override
  void dispose() {
    unawaited(_visible.cancel());
    super.dispose();
  }

  void _change(Memory before, Memory? after) {
    if (mounted) {
      _all = [
        for (final memory in _all)
          if (memory.id != before.id) memory else ?after,
      ];
      _show(_shown);
    }
  }

  void _show(Set<String>? visible) {
    _shown = visible;
    final memories = [
      for (final memory in _all)
        if (memory.assets.where((asset) => visible?.contains(photoName(asset)) ?? true).toList() case final assets
            when assets.isNotEmpty)
          memory.copyWith(assets: assets),
    ];
    if (memories.isEmpty) {
      unawaited(context.maybePop());
      setState(() => _memories = const []);
      return;
    }
    final isSame = const ListEquality<String>().equals(_idsOf(memories), _idsOf(_memories));
    if (isSame) {
      setState(() => _memories = memories);
      return;
    }

    // the same photo stays in front, or else the one that took its place
    final memory = _memories.elementAtOrNull(_memoryIndex);
    final asset = memory?.assets.elementAtOrNull(_assetIndex);
    final memoryIndex = memories.indexWhere((other) => other.id == memory?.id);
    setState(() {
      if (memoryIndex < 0) {
        _memoryIndex = _memoryIndex.clamp(0, memories.length - 1);
        _assetIndex = 0;
      } else {
        final assets = memories[memoryIndex].assets;
        final assetIndex = assets.indexWhere((other) => other.id == asset?.id);
        _memoryIndex = memoryIndex;
        _assetIndex = assetIndex < 0 ? _assetIndex.clamp(0, assets.length - 1) : assetIndex;
      }
      _memories = memories;
      _version++;
    });
    ref.read(assetViewerProvider.notifier).setAsset(_memories[_memoryIndex].assets[_assetIndex]);
  }

  static List<String> _idsOf(List<Memory> memories) => [
    for (final memory in memories)
      for (final asset in memory.assets) '${memory.id}/${asset.id}',
  ];

  @override
  Widget build(BuildContext context) => _memories.isEmpty
      ? const Scaffold(backgroundColor: Colors.black)
      : _MemoryPlayer(
          key: ValueKey(_version),
          memories: _memories,
          memoryIndex: _memoryIndex,
          assetIndex: _assetIndex,
          onChanged: _change,
          onShown: (memoryIndex, assetIndex) {
            _memoryIndex = memoryIndex;
            _assetIndex = assetIndex;
          },
        );
}

class _MemoryPlayer extends HookConsumerWidget {
  final List<Memory> memories;
  final int memoryIndex;
  final int assetIndex;
  final void Function(int memoryIndex, int assetIndex) onShown;
  final void Function(Memory before, Memory? after) onChanged;

  const _MemoryPlayer({
    super.key,
    required this.memories,
    required this.memoryIndex,
    required this.assetIndex,
    required this.onShown,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentMemory = useState(memories[memoryIndex]);
    final currentAssetPage = useState(assetIndex);
    final currentMemoryIndex = useState(memoryIndex);
    final assetProgress = useState("${currentAssetPage.value + 1}|${currentMemory.value.assets.length}");
    const bgColor = Colors.black;
    final currentAsset = useState<BaseAsset?>(null);
    final isTapScrolling = useState(false);

    const nextPageDelta = 1;
    const previousPageDelta = -1;

    /// The list of all of the asset page controllers
    final memoryAssetPageControllers = List.generate(
      memories.length,
      (i) => usePageController(initialPage: i == memoryIndex ? assetIndex : 0),
    );

    /// The main vertically scrolling page controller with each list of memories
    final memoryPageController = usePageController(initialPage: memoryIndex);

    useEffect(() {
      // Memories is an immersive activity
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersive));
      return () {
        // Clean up to normal edge to edge when we are done
        unawaited(restoreEdgeToEdge());
      };
    }, const []);

    void unlockTapScrollingFlag() {
      if (context.mounted) {
        isTapScrolling.value = false;
      }
    }

    bool animateToPage(PageController controller, int pageDelta, Curve curve) {
      if (isTapScrolling.value) {
        return false;
      }
      // Lock only when clicking to trigger page flipping, gesture sliding does not lock
      isTapScrolling.value = true;
      unawaited(
        controller
            .animateToPage(
              controller.page!.round() + pageDelta,
              duration: const Duration(milliseconds: 500),
              curve: curve,
            )
            .whenComplete(unlockTapScrollingFlag),
      );
      return true;
    }

    void toNextMemory() {
      animateToPage(memoryPageController, nextPageDelta, Curves.easeIn);
    }

    void toPreviousMemory() {
      if (currentMemoryIndex.value > 0) {
        // Move to the previous memory page
        if (!animateToPage(memoryPageController, previousPageDelta, Curves.easeIn)) {
          return;
        }

        // Wait for the next frame to ensure the page is built
        SchedulerBinding.instance.addPostFrameCallback((_) {
          final previousIndex = currentMemoryIndex.value - 1;
          final previousMemoryController = memoryAssetPageControllers[previousIndex];

          // Ensure the controller is attached
          if (previousMemoryController.hasClients) {
            previousMemoryController.jumpToPage(memories[previousIndex].assets.length - 1);
          } else {
            // Wait for the next frame until it is attached
            SchedulerBinding.instance.addPostFrameCallback((_) {
              if (previousMemoryController.hasClients) {
                previousMemoryController.jumpToPage(memories[previousIndex].assets.length - 1);
              }
            });
          }
        });
      }
    }

    void toNextAsset(int currentAssetIndex) {
      if (currentAssetIndex + 1 < currentMemory.value.assets.length) {
        // Go to the next asset
        final PageController controller = memoryAssetPageControllers[currentMemoryIndex.value];

        animateToPage(controller, nextPageDelta, Curves.easeInOut);
      } else {
        // Go to the next memory since we are at the end of our assets
        toNextMemory();
      }
    }

    void toPreviousAsset(int currentAssetIndex) {
      if (currentAssetIndex > 0) {
        // Go to the previous asset
        final PageController controller = memoryAssetPageControllers[currentMemoryIndex.value];

        animateToPage(controller, previousPageDelta, Curves.easeInOut);
      } else {
        // Go to the previous memory since we are at the end of our assets
        toPreviousMemory();
      }
    }

    void updateProgressText() {
      assetProgress.value = "${currentAssetPage.value + 1}|${currentMemory.value.assets.length}";
    }

    /// Downloads and caches the image for the asset at this [currentMemory]'s index
    Future<void> precacheAsset(int index) async {
      // Guard index out of range
      if (index < 0) {
        return;
      }

      // Context might be removed due to popping out of Memory Lane during Scroll handling
      if (!context.mounted) {
        return;
      }

      late BaseAsset asset;
      if (index < currentMemory.value.assets.length) {
        // Uses the next asset in this current memory
        asset = currentMemory.value.assets[index];
      } else {
        // Precache the first asset in the next memory if available
        final currentMemoryIndex = memories.indexOf(currentMemory.value);

        // Guard no memory found
        if (currentMemoryIndex == -1) {
          return;
        }

        final nextMemoryIndex = currentMemoryIndex + 1;
        // Guard no next memory
        if (nextMemoryIndex >= memories.length) {
          return;
        }

        // Get the first asset from the next memory
        asset = memories[nextMemoryIndex].assets.first;
      }

      // Precache the asset
      final size = MediaQuery.sizeOf(context);
      await precacheImage(getFullImageProvider(asset, size: Size(size.width, size.height)), context, size: size);
    }

    // Precache the next page right away if we are on the first page
    if (currentAssetPage.value == 0) {
      unawaited(Future.delayed(const Duration(milliseconds: 200)).then((_) => precacheAsset(1)));
    }

    Future<void> onAssetChanged(int otherIndex) async {
      ref.read(hapticFeedbackProvider.notifier).selectionClick();
      currentAssetPage.value = otherIndex;
      onShown(currentMemoryIndex.value, otherIndex);
      updateProgressText();

      final activeMemory = currentMemory.value;

      // Wait for page change animation to finish
      await Future.delayed(const Duration(milliseconds: 400));

      // check if memory is still the same and if context is still mounted
      if (currentMemory.value != activeMemory || !context.mounted) {
        return;
      }

      // And then precache the next asset
      await precacheAsset(otherIndex + 1);

      // check again as precache involves async operations
      if (currentMemory.value != activeMemory || !context.mounted) {
        return;
      }

      final asset = activeMemory.assets[otherIndex];
      currentAsset.value = asset;
      ref.read(assetViewerProvider.notifier).setAsset(asset);
    }

    /* Notification listener is used instead of OnPageChanged callback since OnPageChanged is called
     * when the page in the **center** of the viewer changes. We want to reset currentAssetPage only when the final
     * page during the end of scroll is different than the current page
     */
    return NotificationListener<ScrollNotification>(
      onNotification: (ScrollNotification notification) {
        // Calculate OverScroll manually using the number of pixels away from maxScrollExtent
        // maxScrollExtend contains the sum of horizontal pixels of all assets for depth = 1
        // or sum of vertical pixels of all memories for depth = 0
        if (notification is ScrollUpdateNotification) {
          final isEpiloguePage = (memoryPageController.page?.floor() ?? 0) >= memories.length;

          final offset = notification.metrics.pixels;
          if (isEpiloguePage && (offset > notification.metrics.maxScrollExtent + 150)) {
            unawaited(context.maybePop());
            return true;
          }
        }

        return false;
      },
      child: Scaffold(
        backgroundColor: bgColor,
        body: SafeArea(
          child: AbsorbPointer(
            absorbing: isTapScrolling.value,
            child: PageView.builder(
              physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
              scrollDirection: Axis.vertical,
              controller: memoryPageController,
              onPageChanged: (pageNumber) {
                ref.read(hapticFeedbackProvider.notifier).mediumImpact();
                onShown(pageNumber, 0);
                if (pageNumber < memories.length) {
                  currentMemoryIndex.value = pageNumber;
                  currentMemory.value = memories[pageNumber];

                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    MemoryPage.setMemory(ref, memories[pageNumber]);
                  });

                  // Update currentAsset to the first asset of the new memory
                  if (memories[pageNumber].assets.isNotEmpty) {
                    currentAsset.value = memories[pageNumber].assets.first;
                  }
                }

                currentAssetPage.value = 0;

                updateProgressText();
              },
              itemCount: memories.length + 1,
              itemBuilder: (context, mIndex) {
                // Build last page
                if (mIndex == memories.length) {
                  return MemoryEpilogue(
                    onStartOver: () => memoryPageController.animateToPage(
                      0,
                      duration: const Duration(seconds: 1),
                      curve: Curves.easeInOut,
                    ),
                  );
                }

                // Build horizontal page
                final assetController = memoryAssetPageControllers[mIndex];
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 24.0, right: 24.0, top: 8.0, bottom: 2.0),
                      child: AnimatedBuilder(
                        animation: assetController,
                        builder: (context, child) {
                          double value = 0.0;
                          if (assetController.hasClients) {
                            // We can only access [page] if this has clients
                            value = assetController.page ?? 0;
                          }
                          return MemoryProgressIndicator(
                            ticks: memories[mIndex].assets.length,
                            value: (value + 1) / memories[mIndex].assets.length,
                          );
                        },
                      ),
                    ),
                    Expanded(
                      child: Stack(
                        children: [
                          PageView.builder(
                            physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                            controller: assetController,
                            onPageChanged: onAssetChanged,
                            scrollDirection: Axis.horizontal,
                            itemCount: memories[mIndex].assets.length,
                            itemBuilder: (context, index) {
                              final asset = memories[mIndex].assets[index];
                              return Stack(
                                children: [
                                  ColoredBox(
                                    color: Colors.black,
                                    child: MemoryCard(
                                      asset: asset,
                                      memory: memories[mIndex],
                                      showTitle: index == 0,
                                      isCurrent: mIndex == currentMemoryIndex.value && index == currentAssetPage.value,
                                    ),
                                  ),
                                  Positioned.fill(
                                    child: Row(
                                      children: [
                                        // Left side of the screen
                                        Expanded(
                                          child: GestureDetector(
                                            behavior: HitTestBehavior.translucent,
                                            onTap: () {
                                              toPreviousAsset(index);
                                            },
                                          ),
                                        ),

                                        // Right side of the screen
                                        Expanded(
                                          child: GestureDetector(
                                            behavior: HitTestBehavior.translucent,
                                            onTap: () {
                                              toNextAsset(index);
                                            },
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                          Positioned(
                            top: 8,
                            left: 8,
                            child: MaterialButton(
                              minWidth: 0,
                              onPressed: () {
                                // auto_route doesn't invoke pop scope, so
                                // turn off full screen mode here
                                // https://github.com/Milad-Akarie/auto_route_library/issues/1799
                                unawaited(context.maybePop());
                                unawaited(restoreEdgeToEdge());
                              },
                              shape: const CircleBorder(),
                              color: Colors.white.withValues(alpha: 0.2),
                              elevation: 0,
                              child: const Icon(Icons.close_rounded, color: Colors.white),
                            ),
                          ),
                          Positioned(
                            top: 8,
                            right: 8,
                            child: AnimatedBuilder(
                              animation: assetController,
                              builder: (context, _) {
                                final memory = memories[mIndex];
                                final page = assetController.hasClients ? (assetController.page ?? 0).round() : 0;
                                return DecoratedBox(
                                  decoration: ShapeDecoration(
                                    shape: const CircleBorder(),
                                    color: Colors.black.withValues(alpha: 0.35),
                                  ),
                                  child: MemoryMenu(
                                    memory: memory,
                                    asset: memory.assets[page.clamp(0, memory.assets.length - 1)],
                                    onChanged: (after) => onChanged(memory, after),
                                  ),
                                );
                              },
                            ),
                          ),
                          if (currentAsset.value != null && currentAsset.value!.isVideo)
                            Positioned(
                              bottom: 24,
                              right: 32,
                              child: Icon(Icons.videocam_outlined, color: Colors.grey[200]),
                            ),
                        ],
                      ),
                    ),
                    AnimatedBuilder(
                      animation: assetController,
                      builder: (context, child) {
                        int assetIndex = 0;
                        if (assetController.hasClients) {
                          assetIndex = (assetController.page ?? 0).round().clamp(0, memories[mIndex].assets.length - 1);
                        }
                        return MemoryBottomInfo(memory: memories[mIndex], asset: memories[mIndex].assets[assetIndex]);
                      },
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
