import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/pages/backup/backup_album_selection.page.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/device.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/widgets/backup/photo_access_card.dart';
import 'package:immich_mobile/widgets/common/people_consent.dart';
import 'package:logging/logging.dart';

/// Asked once after the first sign-in instead of sending photos unasked, or leaving somebody to believe that they are
/// backed up. Where other devices are in the library already, the backup of this phone is the second choice, and no folder
/// that is there is taken without a word. It waits for an answer, also when the app was closed in between.
@RoutePage()
class BackupConsentPage extends ConsumerStatefulWidget {
  const BackupConsentPage({super.key});

  @override
  ConsumerState<BackupConsentPage> createState() => _BackupConsentPageState();
}

class _BackupConsentPageState extends ConsumerState<BackupConsentPage> {
  bool _isRead = false;
  bool _isBusy = false;

  /// Null while Drime is asked who else is in the library, or if that did not work
  ThisDevice? _device;
  bool _isLooking = true;
  String? _problem;

  /// What `answer` takes: null for a new folder, "/name" of one that is there, or the device whose place this phone takes
  String? _folder;
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_read());
    unawaited(_look());
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _look() async {
    setState(() {
      _isLooking = true;
      _problem = null;
    });
    ThisDevice? device;
    String? problem;
    try {
      device = ThisDevice.of(await DrimeService.instance.device('look'));
    } on DrimeException catch (error) {
      problem = error.message;
    } catch (error, stack) {
      Logger('BackupConsentPage').warning('Could not look for other devices', error, stack);
      problem = '';
    }
    if (mounted) {
      setState(() {
        _isLooking = false;
        _device = device ?? _device;
        _problem = problem == null ? null : [context.t.device_look_failed, problem].join(' ').trim();
        if (device != null && _name.text.isEmpty) {
          _name.text = device.name;
        }
      });
    }
  }

  Future<void> _chooseFolder() async {
    await context.pushRoute(const BackupFolderRoute());
    try {
      final device = ThisDevice.of(await DrimeService.instance.device());
      if (mounted) {
        setState(() => _device = device);
      }
    } catch (error, stack) {
      Logger('BackupConsentPage').warning('Could not read the folder', error, stack);
    }
  }

  Future<void> _read() async {
    final albums = ref.read(backupAlbumProvider.notifier);
    await ref.read(backgroundSyncProvider).syncLocal(full: true);
    await albums.getAll();
    if (mounted) {
      setState(() => _isRead = true);
    }
  }

  Future<void> _answer({required bool isYes}) async {
    if (_isBusy) {
      return;
    }
    setState(() => _isBusy = true);
    final settings = ref.read(settingsProvider);
    final sync = ref.read(backgroundSyncProvider);
    final backup = ref.read(backupProvider.notifier);
    final user = ref.read(currentUserProvider);
    try {
      final drime = DrimeService.instance;
      if (_name.text.trim() case final name when name.isNotEmpty && name != _device?.name) {
        await drime.device('rename', {'name': name});
      }
      await drime.device('answer', {'folder': _folder});
      // also without backup: the photos of the phone are shown together with those in Drime
      await ref.read(backupAlbumProvider.notifier).ensureChoice();
      await settings.write(.backupEnabled, isYes);
      await settings.write(.backupDecided, true);
    } catch (error, stack) {
      Logger('BackupConsentPage').severe('Could not keep the answer', error, stack);
      if (mounted) {
        setState(() {
          _isBusy = false;
          _problem = error is DrimeException ? error.message : context.t.scaffold_body_error_occurred;
        });
      }
      return;
    }
    unawaited(
      sync.syncRemote().then((isSynced) async {
        if (isYes && isSynced && user != null) {
          await backup.startForegroundBackup(user.id, isAsked: true);
        }
        await sync.hashAssets();
      }),
    );
    if (mounted) {
      final navigator = Navigator.of(context)..pop();
      unawaited(askAboutPeopleOnce(navigator));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final scope = ref.watch(backupScopeProvider);
    final albums = ref.watch(backupAlbumProvider);
    final device = _device;
    final isFurther = device?.isFurther ?? false;
    final isOff = _isBusy || _isLooking;
    final hasAccess = ref.watch(galleryPermissionNotifier).hasAccess;
    final selections = scope.selections([for (final album in albums) (id: album.id, name: album.name)]);
    final total = albums.fold(0, (sum, album) => sum + album.assetCount);
    final count = albums
        .where((album) => selections[album.id] == BackupSelection.selected)
        .fold(0, (sum, album) => sum + album.assetCount);
    final quiet = context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.onSurfaceVariant);

    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  crossAxisAlignment: .stretch,
                  spacing: 12,
                  children: [
                    Icon(Icons.cloud_upload_outlined, size: 56, color: context.primaryColor),
                    Text(
                      isFurther ? t.backup_consent_further_title : t.backup_consent_title,
                      textAlign: .center,
                      style: context.textTheme.headlineSmall?.copyWith(fontWeight: .bold),
                    ),
                    if (device != null && isFurther) _others(device),
                    if (device != null && (!isFurther || _folder == null)) ...[
                      Text(t.backup_consent_folder, textAlign: .center, style: quiet),
                      Text(device.path, textAlign: .center, style: context.textTheme.titleMedium),
                      TextButton(
                        onPressed: isOff ? null : () => unawaited(_chooseFolder()),
                        child: Text(t.backup_folder_choose),
                      ),
                    ],
                    if (hasAccess && !_isRead)
                      const Center(child: SizedBox.square(dimension: 24, child: CircularProgressIndicator()))
                    else if (hasAccess)
                      Text(
                        t.backup_consent_count(count: count, total: total),
                        textAlign: .center,
                        style: quiet,
                      ),
                    Text(
                      t.backup_consent_already,
                      textAlign: .center,
                      style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant),
                    ),
                    const PhotoAccessCard(),
                    Text(scope.summary(t), textAlign: .center, style: context.textTheme.titleSmall),
                    TextButton(
                      onPressed: _isBusy ? null : () => unawaited(context.pushRoute(const BackupAlbumSelectionRoute())),
                      child: Text(t.backup_consent_choose),
                    ),
                    const SizedBox(height: 8),
                    if (_isLooking || _isBusy)
                      const Center(child: SizedBox.square(dimension: 24, child: CircularProgressIndicator())),
                    if (_problem case final problem?) ...[
                      Text(
                        problem,
                        textAlign: .center,
                        style: context.textTheme.bodyMedium?.copyWith(color: context.colorScheme.error),
                      ),
                      TextButton(onPressed: isOff ? null : () => unawaited(_look()), child: Text(t.retry)),
                    ],
                    // for a further device showing the library comes first
                    FilledButton(
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                      onPressed: isOff ? null : () => unawaited(_answer(isYes: !isFurther)),
                      child: Text(isFurther ? t.backup_consent_no : t.backup_consent_yes),
                    ),
                    TextButton(
                      onPressed: isOff ? null : () => unawaited(_answer(isYes: isFurther)),
                      child: Text(isFurther ? t.backup_consent_further_yes : t.backup_consent_no),
                    ),
                    Text(
                      '${t.backup_consent_hint}\n\n${t.backup_consent_nothing_deleted}',
                      textAlign: .center,
                      style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Who is in the library, the name of this phone among them, and which folder it goes on in
  Widget _others(ThisDevice device) {
    final t = context.t;
    final names = [for (final other in device.others) other.name, ...device.loose].join(', ');
    return Card.filled(
      color: context.colorScheme.surfaceContainer,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: .stretch,
          spacing: 12,
          children: [
            Text(t.device_others_known(names: names)),
            TextField(
              controller: _name,
              enabled: !_isBusy,
              maxLength: 60,
              decoration: InputDecoration(
                labelText: t.device_name,
                counterText: '',
                border: const OutlineInputBorder(),
              ),
            ),
            InputDecorator(
              decoration: InputDecoration(labelText: t.device_folder, border: const OutlineInputBorder()),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String?>(
                  value: _folder,
                  isDense: true,
                  isExpanded: true,
                  onChanged: _isBusy ? null : (folder) => setState(() => _folder = folder),
                  items: [
                    DropdownMenuItem(child: Text(t.device_folder_new)),
                    for (final name in device.loose)
                      DropdownMenuItem(
                        value: '/$name',
                        child: Text(t.device_folder_go_on(name: name)),
                      ),
                    for (final other in device.others)
                      if (other.hasFolder)
                        DropdownMenuItem(
                          value: other.id,
                          child: Text(t.device_folder_replaces(name: other.name)),
                        ),
                  ],
                ),
              ),
            ),
            Text(
              _folder == null ? t.device_folder_new_description : t.device_folder_taken_description,
              style: context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
