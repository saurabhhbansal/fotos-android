import 'dart:async';

import 'package:flutter/material.dart';
import 'package:immich_mobile/drime/drime_service.dart';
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
  bool _isBusy = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    unawaited(_do('state'));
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
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 16),
      children: [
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
