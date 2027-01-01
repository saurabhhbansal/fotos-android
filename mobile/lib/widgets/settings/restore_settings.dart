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
  /// Whether what this app took off the phone comes back
  bool _withFreed = true;

  /// Folders of devices whose other photos come back as well
  Set<String> _devices = const {};

  @override
  void dispose() {
    unawaited(WakelockPlus.disable());
    super.dispose();
  }

  /// How much the choice brings back
  RestoreAmount _chosen(RestoreOverview overview) {
    final amounts = [
      if (_withFreed) overview.freed,
      for (final MapEntry(:key, :value) in overview.devices.entries)
        if (_devices.contains(key)) value,
    ];
    return (
      count: amounts.fold(0, (sum, amount) => sum + amount.count),
      bytes: amounts.fold(0, (sum, amount) => sum + amount.bytes),
    );
  }

  Future<void> _start(RestoreOriginals restore, RestoreAmount chosen) async {
    final isSure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t.restore_originals),
        content: Text(context.t.restore_confirm(count: chosen.count, space: formatBytes(chosen.bytes))),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(context.t.cancel)),
          TextButton(onPressed: () => Navigator.of(context).pop(true), child: Text(context.t.restore_start)),
        ],
      ),
    );
    if (isSure == true) {
      unawaited(restore.start(_devices, withFreed: _withFreed));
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
    final chosen = _chosen(overview);
    final isAnythingMissing = overview.freed.count > 0 || overview.devices.values.any((amount) => amount.count > 0);

    String nameOf(String device) => device.isEmpty ? context.t.restore_no_folder : overview.names[device] ?? device;

    return [
      if (restore.state.finished != null && restore.state.done > 0)
        _Text(context.t.restore_finished(count: restore.state.done)),
      if (overview.problems > 0) ...[
        _Text(context.t.restore_problems(count: overview.problems)),
        Center(
          child: TextButton(onPressed: () => unawaited(restore.retry()), child: Text(context.t.retry)),
        ),
      ],
      if (overview.freed.count > 0)
        _Choice(
          title: context.t.restore_freed,
          amount: overview.freed,
          isChosen: _withFreed,
          onChanged: (isIn) => setState(() => _withFreed = isIn),
        ),
      if (!overview.knowsFreed && overview.devices.values.any((amount) => amount.count > 0))
        _Text(context.t.restore_unknown_freed),
      for (final MapEntry(key: device, :value) in overview.devices.entries)
        if (value.count > 0)
          _Choice(
            title: device == overview.own && device.isNotEmpty
                ? context.t.restore_deleted_here(name: nameOf(device))
                : nameOf(device),
            amount: value,
            isChosen: _devices.contains(device),
            onChanged: (isIn) =>
                setState(() => _devices = isIn ? {..._devices, device} : ({..._devices}..remove(device))),
          ),
      if (overview.hidden > 0) _Text(context.t.restore_hidden(count: overview.hidden)),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: FilledButton(
          onPressed: chosen.count == 0 ? null : () => _start(restore, chosen),
          child: Text(isAnythingMissing ? context.t.restore_start : context.t.restore_nothing),
        ),
      ),
    ];
  }
}

class _Choice extends StatelessWidget {
  final String title;
  final RestoreAmount amount;
  final bool isChosen;
  final ValueChanged<bool> onChanged;

  const _Choice({required this.title, required this.amount, required this.isChosen, required this.onChanged});

  @override
  Widget build(BuildContext context) => CheckboxListTile(
    title: Text(title),
    subtitle: Text('${context.t.items_count(count: amount.count)} • ${formatBytes(amount.bytes)}'),
    value: isChosen,
    onChanged: (value) => onChanged(value ?? false),
  );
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
