import 'dart:async';

import 'package:flutter/material.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/smart/smart_index.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/widgets/common/confirm_dialog.dart';
import 'package:immich_mobile/widgets/common/people_consent.dart';

/// "Search and people": whether faces may be looked for, and whether a copy of the people is kept in the person's own Drime (`PeopleSwitches` of the iPhone app)
class PeopleSettings extends StatefulWidget {
  const PeopleSettings({super.key});

  @override
  State<PeopleSettings> createState() => _PeopleSettingsState();
}

class _PeopleSettingsState extends State<PeopleSettings> {
  PeopleState? _state;
  LookingState? _looking;
  Timer? _again;
  bool _isBusy = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    unawaited(_do('state'));
    unawaited(_look());
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  /// How far the photos are looked at, asked again and again while the page is open
  Future<void> _look([String action = 'state', Map<String, Object?> how = const {}]) async {
    _again?.cancel();
    try {
      final looking = await DrimeService.instance.looking(action, how);
      if (mounted) {
        setState(() => _looking = looking);
      }
    } on Exception catch (error) {
      if (mounted && action != 'state') {
        setState(() => _problem = '$error');
      }
    }
    if (mounted) {
      _again?.cancel();
      _again = Timer(Duration(seconds: _looking?.isWorking ?? false ? 3 : 15), () => unawaited(_look()));
    }
  }

  Future<void> _regroup() async {
    final t = context.t;
    final isSure = await showDialog<bool>(
      context: context,
      builder: (_) =>
          ConfirmDialog(title: t.people_regroup_title, content: t.people_regroup_about, ok: t.people_regroup_ok),
    );
    if (isSure == true && mounted) {
      setState(() => _isBusy = true);
      await _look('regroup');
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  /// What it does now, or why it waits
  String _about(LookingState looking) {
    final t = context.t;
    final left = looking.all - looking.done - looking.failed;
    if (left <= 0) {
      return looking.failed > 0 ? t.looking_failed(count: looking.failed) : t.looking_all;
    }
    if (looking.isWorking) {
      final minutes = looking.perPicture == null ? null : (looking.perPicture! * left).inMinutes + 1;
      return switch (minutes) {
        null => t.looking_now,
        < 90 => t.looking_minutes(count: minutes),
        _ => t.looking_hours(count: (minutes / 60).round()),
      };
    }
    return switch (looking.wait) {
      SmartWait.saving => t.looking_wait_saving,
      SmartWait.heat => t.looking_wait_heat,
      SmartWait.charger => t.looking_wait_charger,
      SmartWait.wifi => t.looking_wait_wifi,
      SmartWait.connection => t.looking_wait_connection,
      SmartWait.restore => t.backup_wait_restore,
      null => t.looking_later,
    };
  }

  List<Widget> _buildLooking(LookingState looking) {
    final t = context.t;
    const padding = EdgeInsets.symmetric(horizontal: 20);
    return [
      SwitchListTile.adaptive(
        contentPadding: padding,
        value: looking.isOn,
        onChanged: (isOn) => unawaited(_look('choose', {'isOn': isOn})),
        title: Text(t.looking),
        subtitle: Text(t.looking_about),
      ),
      if (looking.isOn) ...[
        SwitchListTile.adaptive(
          contentPadding: padding,
          value: looking.isOnlyCharging,
          onChanged: (isOn) => unawaited(_look('choose', {'isOnlyCharging': isOn})),
          title: Text(t.looking_charging),
          subtitle: Text(t.looking_charging_about),
        ),
        ListTile(
          contentPadding: padding,
          title: Text(t.looking_done),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_about(looking)),
              if (looking.done < looking.all) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(value: looking.done / looking.all),
              ],
            ],
          ),
          trailing: Text(t.looking_count(done: looking.done, all: looking.all)),
        ),
        if (looking.failed > 0 && !looking.isWorking)
          ListTile(
            contentPadding: padding,
            title: Text(t.looking_retry),
            subtitle: looking.done + looking.failed < looking.all
                ? Text(t.looking_failed(count: looking.failed))
                : null,
            onTap: () => unawaited(_look('retry')),
          ),
      ],
      const Divider(),
    ];
  }

  Future<void> _do(String action) async {
    setState(() => _isBusy = true);
    try {
      _state = await DrimeService.instance.peopleCopy(action);
      _problem = null;
    } on Exception catch (error) {
      _problem = '$error';
    }
    if (mounted) {
      setState(() => _isBusy = false);
    }
  }

  Future<void> _allow(PeopleState state) async {
    await Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => PeopleConsentPage(state: state)));
    if (mounted) {
      await _do('state');
    }
  }

  /// Turned off, and what happens with the people found so far
  Future<void> _refuse(PeopleState state) async {
    if (!state.isAnyoneKnown && !state.isThere) {
      return _do('refuse');
    }
    final t = context.t;
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.people_group_stop),
        content: Text(t.people_group_stop_about),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(t.cancel)),
          TextButton(onPressed: () => Navigator.of(context).pop('refuse'), child: Text(t.people_group_stop_keep)),
          TextButton(
            onPressed: () => Navigator.of(context).pop('forget'),
            child: Text(t.people_group_stop_delete, style: TextStyle(color: context.colorScheme.error)),
          ),
        ],
      ),
    );
    if (action != null && mounted) {
      await _do(action);
    }
  }

  Future<void> _forget() async {
    final t = context.t;
    final isSure = await showDialog<bool>(
      context: context,
      builder: (_) => ConfirmDialog(title: t.people_delete_title, content: t.people_delete_about, ok: t.delete),
    );
    if (isSure == true && mounted) {
      await _do('forget');
    }
  }

  Future<void> _stop() async {
    final t = context.t;
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.people_in_drime_stop),
        content: Text(t.people_in_drime_stop_about),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(t.cancel)),
          TextButton(onPressed: () => Navigator.of(context).pop('stop'), child: Text(t.people_in_drime_leave)),
          TextButton(
            onPressed: () => Navigator.of(context).pop('erase'),
            child: Text(t.people_in_drime_delete, style: TextStyle(color: context.colorScheme.error)),
          ),
        ],
      ),
    );
    if (action != null && mounted) {
      await _do(action);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final state = _state;
    final isAllowed = state?.isAllowed ?? false;
    final notes = [
      if (state != null && isAllowed && !state.isPossible) t.people_in_drime_not_here,
      if (state?.isErasing ?? false) t.people_in_drime_deleting,
      if (state != null && state.isOlderThere && !state.isKept) t.people_in_drime_older,
      ?_problem,
    ];
    final looking = _looking;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 16),
      children: [
        if (looking != null && looking.isPossible) ..._buildLooking(looking),
        SwitchListTile.adaptive(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          value: isAllowed,
          onChanged: _isBusy || state == null || !state.canFind
              ? null
              : (isOn) => unawaited(isOn ? _allow(state) : _refuse(state)),
          title: Text(t.people_group),
          subtitle: Text(t.people_group_about),
        ),
        if (isAllowed)
          SwitchListTile.adaptive(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            value: state?.isKept ?? false,
            onChanged: _isBusy || state == null || !state.isPossible
                ? null
                : (isOn) => unawaited(isOn ? _do('keep') : _stop()),
            title: Text(t.people_in_drime),
            subtitle: Text(t.people_in_drime_about),
            isThreeLine: true,
          ),
        if (looking != null && (isAllowed || looking.people > 0))
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            title: Text(t.people_found),
            trailing: Text('${looking.people}'),
          ),
        if (isAllowed && (looking?.people ?? 0) > 0)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            enabled: !_isBusy,
            title: Text(t.people_regroup),
            onTap: () => unawaited(_regroup()),
          ),
        // turned off, and people from before were kept
        if (state != null && !isAllowed && state.isAnyoneKnown)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            enabled: !_isBusy,
            title: Text(t.people_delete, style: TextStyle(color: context.colorScheme.error)),
            onTap: () => unawaited(_forget()),
          ),
        // turned off, and a copy from before is still there
        if (state != null && state.isPossible && !(isAllowed && state.isKept) && state.isThere && !state.isErasing)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 20),
            enabled: !_isBusy,
            title: Text(t.people_in_drime_delete, style: TextStyle(color: context.colorScheme.error)),
            onTap: () => unawaited(_stop()),
          ),
        for (final note in notes)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
            child: Text(note, style: context.textTheme.bodySmall),
          ),
        if (_isBusy) const Padding(padding: EdgeInsets.all(20), child: LinearProgressIndicator()),
      ],
    );
  }
}
