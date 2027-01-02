import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/backup_rules.dart';
import 'package:immich_mobile/domain/models/events.model.dart';
import 'package:immich_mobile/domain/utils/event_stream.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/datetime_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail.widget.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:intl/intl.dart';

/// What is not in Drime yet: first what failed, with the reason, then what only waits for its turn
@RoutePage()
class BackupAssetDetailPage extends ConsumerStatefulWidget {
  const BackupAssetDetailPage({super.key});

  @override
  ConsumerState<BackupAssetDetailPage> createState() => _BackupAssetDetailPageState();
}

class _BackupAssetDetailPageState extends ConsumerState<BackupAssetDetailPage> {
  static const _shown = 200;

  final _trying = <String>{};

  Future<void> _retry(List<LocalAsset> assets) async {
    final left = [
      for (final asset in assets)
        if (_trying.add(asset.id)) asset,
    ];
    if (left.isEmpty) {
      return;
    }
    setState(() {});
    final backup = ref.read(backupProvider.notifier);
    final user = ref.read(currentUserProvider);
    final toasts = ref.read(toastServiceProvider);
    final t = context.t;
    var waiting = 0;
    void done(String id) {
      _trying.remove(id);
      if (mounted) {
        setState(() {});
      }
    }

    try {
      await ref
          .read(foregroundUploadServiceProvider)
          .uploadManual(
            left,
            callbacks: UploadCallbacks(
              onSuccess: (id, _) => done(id),
              onError: (id, _) => done(id),
              onWait: (_) => waiting++,
            ),
          );
      if (waiting > 0) {
        toasts.error(t.upload_waits_wifi(count: waiting));
      }
    } finally {
      for (final asset in left) {
        done(asset.id);
      }
      if (user != null) {
        await backup.getBackupStatus(user.id);
      }
      if (mounted) {
        ref.invalidate(backupCandidateProvider);
      }
    }
  }

  Future<void> _show(LocalAsset asset) async {
    await context.maybePop();
    if (mounted) {
      await context.navigateTo(const TabShellRoute(children: [MainTimelineRoute()]));
      EventStream.shared.emit(ScrollToDateEvent(asset.createdAt));
    }
  }

  Widget _picture(LocalAsset asset) => ClipRRect(
    borderRadius: const BorderRadius.all(Radius.circular(8)),
    child: SizedBox.square(
      dimension: 56,
      child: Thumbnail.fromAsset(asset: asset, size: const Size(56, 56), fit: BoxFit.cover),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final issues = ref.watch(backupIssuesProvider).valueOrNull ?? const [];
    final failed = {for (final (:asset, issue: _) in issues) asset.id};
    final candidates = ref.watch(backupCandidateProvider);
    final waiting = [
      for (final asset in candidates.valueOrNull ?? const <LocalAsset>[])
        if (!failed.contains(asset.id)) asset,
    ];
    final shown = waiting.take(_shown).toList();
    final date = DateFormat.yMMMd(resolvedDateTimeLocale()).add_jm();
    final header = context.textTheme.titleSmall?.copyWith(color: context.primaryColor);

    Widget issueTile(LocalAsset asset, BackupIssue issue) => ListTile(
      leading: _picture(asset),
      title: Text(asset.name, overflow: .ellipsis),
      subtitle: Text(
        '${issue.reason}\n${t.backup_issue_tried(count: issue.attempts, date: date.format(issue.last.toLocal()))}',
      ),
      isThreeLine: true,
      trailing: _trying.contains(asset.id)
          ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2))
          : IconButton(
              tooltip: t.retry,
              onPressed: () => unawaited(_retry([asset])),
              icon: const Icon(Icons.refresh_rounded),
            ),
      onTap: () => unawaited(_show(asset)),
    );

    return Scaffold(
      appBar: AppBar(title: Text(t.backup_not_backed_up)),
      body: candidates.isLoading && !candidates.hasValue
          ? const Center(child: CircularProgressIndicator())
          : CustomScrollView(
              slivers: [
                if (issues.isNotEmpty) ...[
                  SliverToBoxAdapter(
                    child: ListTile(
                      title: Text(t.backup_issues, style: header),
                      trailing: TextButton(
                        onPressed: () => unawaited(_retry([for (final (:asset, issue: _) in issues) asset])),
                        child: Text(t.backup_issues_retry_all),
                      ),
                    ),
                  ),
                  SliverList.builder(
                    itemCount: issues.length,
                    itemBuilder: (context, index) => issueTile(issues[index].asset, issues[index].issue),
                  ),
                ],
                SliverToBoxAdapter(
                  child: ListTile(
                    title: Text(t.backup_waiting(count: waiting.length), style: header),
                  ),
                ),
                SliverList.builder(
                  itemCount: shown.length,
                  itemBuilder: (context, index) => ListTile(
                    leading: _picture(shown[index]),
                    title: Text(shown[index].name, overflow: .ellipsis),
                    subtitle: Text(date.format(shown[index].createdAt.toLocal())),
                    onTap: () => unawaited(_show(shown[index])),
                  ),
                ),
                if (waiting.length > shown.length)
                  SliverToBoxAdapter(
                    child: ListTile(title: Text(t.backup_waiting_more(count: waiting.length - shown.length))),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 32)),
              ],
            ),
    );
  }
}
