import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/device_list.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/device.provider.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:immich_mobile/widgets/common/text_dialog.dart';
import 'package:logging/logging.dart';

typedef _Folder = ({int id, String name});

/// Chooses the backup folder in Drime: folder after folder, or a typed path. Nothing is moved.
@RoutePage()
class BackupFolderPage extends ConsumerStatefulWidget {
  const BackupFolderPage({super.key});

  @override
  ConsumerState<BackupFolderPage> createState() => _BackupFolderPageState();
}

class _BackupFolderPageState extends ConsumerState<BackupFolderPage> {
  static const _uploads = 'Camera uploads';
  static final _log = Logger('BackupFolderPage');

  /// The folders from the top of the Drive to the one that is open
  List<_Folder> _way = const [];

  /// What is in it, null while that is loading
  List<_Folder>? _folders;
  String? _problem;
  bool _isBusy = false;

  List<String> get _names => [for (final folder in _way) folder.name];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  static List<_Folder> _read(dynamic list) => [
    for (final folder in list as List) (id: folder['id'] as int, name: folder['name'] as String),
  ];

  static String _said(Object error, StackTrace stack, String fallback) {
    if (error is DrimeException) {
      return error.message;
    }
    _log.warning('Drime did not answer as expected', error, stack);
    return fallback;
  }

  void _open(List<_Folder> way) {
    setState(() => _way = way);
    unawaited(_load());
  }

  Future<void> _load() async {
    final way = _way;
    setState(() {
      _folders = null;
      _problem = null;
    });
    List<_Folder>? folders;
    String? problem;
    try {
      folders = _read((await DrimeService.instance.device('folders', {'id': way.lastOrNull?.id}))['folders']);
    } catch (error, stack) {
      problem = mounted ? _said(error, stack, context.t.scaffold_body_error_occurred) : null;
    }
    // (another one was opened meanwhile)
    if (mounted && identical(way, _way)) {
      setState(() {
        _folders = folders;
        _problem = problem;
      });
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_isBusy) {
      return;
    }
    setState(() => _isBusy = true);
    try {
      await action();
    } catch (error, stack) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_said(error, stack, context.t.scaffold_body_error_occurred))));
      }
    }
    if (mounted) {
      setState(() => _isBusy = false);
    }
  }

  Future<_Folder> _make(String name, _Folder? parent) async {
    final made = await DrimeService.instance.device('make', {'name': name, 'parent': parent?.id});
    return (id: made['id'] as int, name: made['name'] as String);
  }

  Future<void> _makeHere() async {
    final name = await askForText(context, title: context.t.backup_folder_new, hint: context.t.name);
    if (name != null) {
      // one with this name that is there already is opened
      await _run(() async => _open([..._way, await _make(name, _way.lastOrNull)]));
    }
  }

  Future<void> _type() async {
    final text = await askForText(
      context,
      title: context.t.backup_folder_type,
      hint: context.t.backup_folder_type_hint,
    );
    if (text == null) {
      return;
    }
    await _run(() async {
      final reply = await DrimeService.instance.device('type', {'path': text});
      var way = _read(reply['way']);
      final missing = (reply['missing'] as List).cast<String>();
      if (!mounted) {
        return;
      }
      if (missing.isNotEmpty) {
        final path = [for (final folder in way) folder.name, ...missing].join('/');
        final isMade = await showDialog<bool>(
          context: context,
          builder: (context) => ConfirmDialog(
            title: context.t.backup_folder_create_title,
            content: context.t.backup_folder_create_description(path: path),
            ok: context.t.create,
          ),
        );
        if (isMade != true) {
          return;
        }
        for (final name in missing) {
          way = [...way, await _make(name, way.lastOrNull)];
        }
      }
      if (mounted) {
        _open(way);
      }
    });
  }

  /// [folder]: null for this phone's own one in "Camera uploads"
  Future<void> _use(_Folder? folder) => _run(() async {
    final reply = await DrimeService.instance.device('choose', {'id': folder?.id});
    if (reply['takenBy'] case final String name) {
      if (!mounted) {
        return;
      }
      final replaces = await showDialog<bool>(
        context: context,
        builder: (context) => ConfirmDialog(
          title: context.t.backup_folder_taken_title(name: name),
          content: context.t.backup_folder_taken_description,
          ok: context.t.backup_folder_replace,
        ),
      );
      if (replaces != true) {
        return;
      }
      await DrimeService.instance.device('choose', {'id': folder?.id, 'replaces': true});
    }
    ref.invalidate(thisDeviceProvider);
    if (mounted) {
      Navigator.of(context).pop();
    }
  });

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final folders = _folders;
    final canUse = !LocationRules.isNowhere(_names, _uploads);
    final current = ref.watch(thisDeviceProvider).valueOrNull?.path ?? '';
    final quiet = context.textTheme.bodySmall?.copyWith(color: context.colorScheme.onSurfaceVariant);
    final here = _names.map((name) => '$name/').join();
    return PopScope(
      canPop: _way.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_isBusy) {
          _open(_way.sublist(0, _way.length - 1));
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_way.lastOrNull?.name ?? 'Drime'),
          leading: BackButton(onPressed: () => unawaited(Navigator.of(context).maybePop())),
          actions: [
            if (_way.isEmpty)
              TextButton(onPressed: _isBusy ? null : () => unawaited(_type()), child: Text(t.backup_folder_type))
            else
              IconButton(
                onPressed: _isBusy ? null : () => unawaited(_makeHere()),
                icon: const Icon(Icons.create_new_folder_outlined),
                tooltip: t.backup_folder_new,
              ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(4),
            child: SizedBox(height: 4, child: _isBusy ? const LinearProgressIndicator() : null),
          ),
        ),
        body: ListView(
          children: [
            if (_way.isEmpty) ...[
              ListTile(
                leading: Icon(Icons.smartphone_rounded, color: context.primaryColor),
                title: Text(t.backup_folder_own),
                subtitle: Text(t.backup_folder_own_description),
                onTap: _isBusy ? null : () => unawaited(_use(null)),
              ),
              const Divider(),
            ],
            if (_problem case final problem?) ...[
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(problem, textAlign: .center),
              ),
              TextButton(onPressed: () => unawaited(_load()), child: Text(t.retry)),
            ] else if (folders == null)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (folders.isEmpty)
              ListTile(title: Text(t.backup_folder_empty, style: quiet)),
            for (final folder in folders ?? const <_Folder>[])
              ListTile(
                leading: Icon(Icons.folder_rounded, color: context.primaryColor),
                title: Text(folder.name),
                trailing: '$current/'.startsWith('$here${folder.name}/')
                    ? Icon(Icons.check_rounded, color: context.primaryColor)
                    : null,
                onTap: _isBusy ? null : () => _open([..._way, folder]),
              ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                canUse
                    ? t.backup_folder_hint_here
                    : (_way.isEmpty ? t.backup_folder_hint_top : t.backup_folder_hint_uploads),
                style: quiet,
              ),
            ),
          ],
        ),
        bottomNavigationBar: canUse
            ? SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
                  child: FilledButton(
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: _isBusy || folders == null ? null : () => unawaited(_use(_way.last)),
                    child: Text(t.backup_folder_use),
                  ),
                ),
              )
            : null,
      ),
    );
  }
}
