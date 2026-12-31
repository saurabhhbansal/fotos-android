import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail.widget.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/duplicates.provider.dart';
import 'package:immich_mobile/utils/error_handler.dart';
import 'package:immich_ui/immich_ui.dart';

/// Exact copies on this phone and in Drime. One of each stays, the others go to the trash there.
@RoutePage()
class DuplicatesPage extends StatelessWidget {
  const DuplicatesPage({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(context.t.duplicates),
          bottom: TabBar(
            tabs: [
              Tab(text: context.t.on_this_device),
              const Tab(text: 'Drime'),
            ],
          ),
        ),
        body: const TabBarView(children: [_Copies(isInDrime: false), _Copies(isInDrime: true)]),
      ),
    );
  }
}

class _Copies extends ConsumerStatefulWidget {
  final bool isInDrime;

  const _Copies({required this.isInDrime});

  @override
  ConsumerState<_Copies> createState() => _CopiesState();
}

class _CopiesState extends ConsumerState<_Copies> with AutomaticKeepAliveClientMixin {
  /// The group (by the copy the app would keep) → the copy the person wants to keep
  final Map<String, String> _chosen = {};
  bool _isBusy = false;

  @override
  bool get wantKeepAlive => true;

  AutoDisposeFutureProvider<List<List<DuplicateCopy>>> get _provider =>
      widget.isInDrime ? drimeDuplicatesProvider : phoneDuplicatesProvider;

  String _kept(List<DuplicateCopy> group) => _chosen[group.first.id] ?? group.first.id;

  Future<void> _merge(List<List<DuplicateCopy>> groups) async {
    setState(() => _isBusy = true);
    try {
      final work = [
        for (final group in groups)
          if (_kept(group) case final keep)
            (
              keep: keep,
              remove: [
                for (final copy in group)
                  if (copy.id != keep) copy.id,
              ],
            ),
      ];
      if (!widget.isInDrime) {
        final outside = await ref.read(phoneCopiesProvider).outsideBackup(work);
        if (outside.isNotEmpty && !await _maySkipBackup(outside.length)) {
          return;
        }
      }
      var gone = 0;
      var hint = '';
      if (widget.isInDrime) {
        for (final (:keep, :remove) in work) {
          await DrimeService.instance.merge(keep, remove);
          gone += remove.length;
        }
      } else {
        final (gone: count, :changed, :unread) = await ref.read(phoneCopiesProvider).merge(work);
        gone = count;
        if (mounted) {
          hint = [
            if (changed > 0) context.t.duplicates_changed(count: changed),
            if (unread > 0) context.t.duplicates_unread(count: unread),
          ].join(' ');
        }
      }
      if (mounted && hint.isNotEmpty) {
        snackbar.info([if (gone > 0) '${context.t.duplicates_merged(count: gone)}.', hint].join(' '));
      } else if (mounted && gone > 0) {
        snackbar.success(context.t.duplicates_merged(count: gone));
      }
    } catch (error, stack) {
      if (mounted) {
        handleError(error, stack: stack, description: context.t.duplicates_error);
      }
    } finally {
      if (widget.isInDrime) {
        await ref.read(backgroundSyncProvider).syncRemote();
      }
      ref.invalidate(_provider);
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  /// The copy to keep lies outside the backup, and Drime does not have the photo yet.
  Future<bool> _maySkipBackup(int count) async =>
      mounted &&
      await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(context.t.duplicates_outside_backup_title),
              content: Text(context.t.duplicates_outside_backup(count: count)),
              actions: [
                TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(context.t.cancel)),
                TextButton(onPressed: () => Navigator.of(context).pop(true), child: Text(context.t.merge)),
              ],
            ),
          ) ==
          true;

  Future<void> _mergeAll(List<List<DuplicateCopy>> groups) async {
    final count = groups.fold(0, (sum, group) => sum + group.length - 1);
    final isSure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t.duplicates_merge_all),
        content: Text(
          widget.isInDrime
              ? context.t.duplicates_confirm_drime(count: count)
              : context.t.duplicates_confirm_phone(count: count),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(context.t.cancel)),
          TextButton(onPressed: () => Navigator.of(context).pop(true), child: Text(context.t.merge)),
        ],
      ),
    );
    if (isSure == true && mounted) {
      await _merge(groups);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isOff = _isBusy;
    final groups = ref.watch(_provider);
    if (groups.isLoading && !groups.hasValue) {
      return const Center(child: CircularProgressIndicator());
    }
    final found = groups.valueOrNull;
    if (found == null || found.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            found == null ? context.t.duplicates_error : context.t.duplicates_empty,
            textAlign: TextAlign.center,
            style: context.textTheme.bodyLarge,
          ),
        ),
      );
    }

    return Column(
      children: [
        if (_isBusy) const LinearProgressIndicator(),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: found.length + 1,
            itemBuilder: (_, index) => index == 0
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      widget.isInDrime ? context.t.duplicates_hint_drime : context.t.duplicates_hint_phone,
                      style: context.textTheme.bodyMedium,
                    ),
                  )
                : _Group(
                    group: found[index - 1],
                    kept: _kept(found[index - 1]),
                    onKeep: _isBusy ? null : (id) => setState(() => _chosen[found[index - 1].first.id] = id),
                    onMerge: isOff ? null : () => _merge([found[index - 1]]),
                  ),
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: isOff ? null : () => _mergeAll(found),
                child: Text(
                  '${context.t.duplicates_merge_all} (${found.fold(0, (sum, group) => sum + group.length - 1)})',
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Group extends StatelessWidget {
  final List<DuplicateCopy> group;
  final String kept;
  final ValueChanged<String>? onKeep;
  final VoidCallback? onMerge;

  const _Group({required this.group, required this.kept, required this.onKeep, required this.onMerge});

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            SizedBox(
              height: 172,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: group.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (_, index) {
                  final copy = group[index];
                  final isKept = copy.id == kept;
                  return Semantics(
                    button: true,
                    selected: isKept,
                    child: GestureDetector(
                      onTap: onKeep == null ? null : () => onKeep!(copy.id),
                      child: SizedBox(
                        width: 124,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 124,
                              height: 124,
                              clipBehavior: Clip.antiAlias,
                              decoration: const BoxDecoration(borderRadius: BorderRadius.all(Radius.circular(12))),
                              foregroundDecoration: BoxDecoration(
                                borderRadius: const BorderRadius.all(Radius.circular(12)),
                                border: isKept ? Border.all(color: context.primaryColor, width: 3) : null,
                              ),
                              child: Thumbnail.fromAsset(asset: copy.asset),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              isKept ? context.t.duplicates_stays : context.t.duplicates_goes,
                              style: context.textTheme.labelLarge?.copyWith(
                                color: isKept ? context.primaryColor : context.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              copy.folder,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            TextButton(onPressed: onMerge, child: Text(context.t.merge)),
          ],
        ),
      ),
    );
  }
}
