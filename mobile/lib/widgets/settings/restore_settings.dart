import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/drime/restore_originals.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/providers/infrastructure/restore.provider.dart';
import 'package:immich_mobile/utils/bytes_units.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// "Restore Originals": every photo that is only in Drime back onto this phone
class RestoreSettings extends ConsumerStatefulWidget {
  const RestoreSettings({super.key});

  @override
  ConsumerState<RestoreSettings> createState() => _RestoreSettingsState();
}

class _RestoreSettingsState extends ConsumerState<RestoreSettings> {
  /// null: this phone only
  Set<String>? _devices;

  @override
  void dispose() {
    unawaited(WakelockPlus.disable());
    super.dispose();
  }

  Future<void> _start(RestoreOriginals restore, RestoreOverview overview, Set<String> devices) async {
    final chosen = overview.devices.entries.where((device) => devices.contains(device.key));
    final count = chosen.fold(0, (sum, device) => sum + device.value.count);
    final bytes = chosen.fold(0, (sum, device) => sum + device.value.bytes);
    final isSure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t.restore_originals),
        content: Text(context.t.restore_confirm(count: count, space: formatBytes(bytes))),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(context.t.cancel)),
          TextButton(onPressed: () => Navigator.of(context).pop(true), child: Text(context.t.restore_start)),
        ],
      ),
    );
    if (isSure == true) {
      unawaited(restore.start(devices));
    }
  }

  @override
  Widget build(BuildContext context) {
    final restore = ref.watch(restoreProvider).valueOrNull;
    if (restore == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final state = restore.state;
    // the screen stays on here, as Android stops the app soon after it goes dark
    unawaited(WakelockPlus.toggle(enable: restore.isRunning));

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 16),
      children: [
        _Text(context.t.restore_about),
        if (state.isActive) _Progress(restore: restore) else ..._choice(context, restore),
        const Divider(height: 32),
        SwitchListTile(
          title: Text(context.t.restore_wifi_only),
          value: state.wifiOnly,
          onChanged: (value) => unawaited(restore.options(wifiOnly: value)),
        ),
        SwitchListTile(
          title: Text(context.t.restore_charging_only),
          value: state.chargingOnly,
          onChanged: (value) => unawaited(restore.options(chargingOnly: value)),
        ),
        ListTile(
          title: Text(context.t.restore_keep_free),
          trailing: DropdownButton<int>(
            value: RestoreRules.keepChoices.contains(state.keepGB) ? state.keepGB : 10,
            items: [
              for (final choice in RestoreRules.keepChoices) DropdownMenuItem(value: choice, child: Text('$choice GB')),
            ],
            onChanged: (value) => unawaited(restore.options(keepGB: value)),
          ),
        ),
      ],
    );
  }

  List<Widget> _choice(BuildContext context, RestoreOriginals restore) {
    final found = ref.watch(restoreOverviewProvider);
    final overview = found.valueOrNull;
    if (overview == null) {
      return [
        found.hasError
            ? _Text(context.t.restore_unreachable)
            : const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
        if (found.hasError)
          Center(
            child: TextButton(onPressed: () => ref.invalidate(restoreOverviewProvider), child: Text(context.t.refresh)),
          ),
      ];
    }
    final devices = _devices ?? {if (overview.own.isNotEmpty) overview.own};
    final count = overview.devices.entries
        .where((device) => devices.contains(device.key))
        .fold(0, (sum, device) => sum + device.value.count);

    return [
      if (restore.state.finished != null && restore.state.done > 0)
        _Text(context.t.restore_finished(count: restore.state.done)),
      for (final MapEntry(key: name, :value) in overview.devices.entries)
        CheckboxListTile(
          title: Text(
            name == overview.own && name.isNotEmpty
                ? context.t.restore_this_phone(name: overview.names[name] ?? name)
                : (name.isEmpty ? context.t.restore_no_folder : overview.names[name] ?? name),
          ),
          subtitle: Text('${context.t.items_count(count: value.count)} • ${formatBytes(value.bytes)}'),
          value: devices.contains(name),
          onChanged: (isIn) =>
              setState(() => _devices = isIn == true ? {...devices, name} : ({...devices}..remove(name))),
        ),
      if (overview.hidden > 0) _Text(context.t.restore_hidden(count: overview.hidden)),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: FilledButton(
          onPressed: count == 0 ? null : () => _start(restore, overview, devices),
          child: Text(count == 0 ? context.t.restore_nothing : context.t.restore_start),
        ),
      ),
    ];
  }
}

class _Text extends StatelessWidget {
  final String text;

  const _Text(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    child: Text(text, style: context.textTheme.bodyMedium),
  );
}

class _Progress extends StatelessWidget {
  final RestoreOriginals restore;

  const _Progress({required this.restore});

  @override
  Widget build(BuildContext context) {
    final state = restore.state;
    final total = state.doneBytes + restore.leftBytes;
    final status = switch (restore.waitsFor) {
      _ when state.isPaused => context.t.restore_paused,
      RestoreWait.charger => context.t.restore_waits_charger,
      RestoreWait.wifi => context.t.restore_waits_wifi,
      RestoreWait.connection => context.t.restore_unreachable,
      RestoreWait.permission => context.t.restore_waits_permission,
      null when restore.isRunning => context.t.restore_left(count: restore.left, space: formatBytes(restore.leftBytes)),
      null => context.t.restore_waits,
    };

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.t.restore_done(count: state.done), style: context.textTheme.titleMedium),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: total == 0 ? 0 : state.doneBytes / total),
          const SizedBox(height: 8),
          Text(status, style: context.textTheme.bodyMedium),
          if (restore.tooLarge > 0) Text(context.t.restore_too_large(count: restore.tooLarge)),
          if (restore.failed > 0) Text(context.t.restore_failed(count: restore.failed)),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton.tonal(
                onPressed: () => unawaited(state.isPaused ? restore.resume() : restore.pause()),
                child: Text(state.isPaused ? context.t.resume : context.t.pause),
              ),
              const SizedBox(width: 12),
              TextButton(onPressed: () => unawaited(restore.end()), child: Text(context.t.restore_end)),
            ],
          ),
        ],
      ),
    );
  }
}
