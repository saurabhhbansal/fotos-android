import 'dart:async';

import 'package:flutter/material.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:intl/intl.dart';

/// What the changes of assistants are called
abstract final class AgentWords {
  static String request(Translations t, Map<String, dynamic> request) {
    final count = (request['items'] as List).length;
    return switch (request['kind']) {
      'free_up' => t.agents_free_up(count: count),
      'delete_album' => t.agents_delete_album(name: '${request['albumName'] ?? ''}'),
      _ => t.agents_delete_items(count: count),
    };
  }

  /// Which assistant, and when
  static String origin(Map<String, dynamic> of) => [
    if (of['client'] case final String client) client,
    DateFormat.yMMMd().add_jm().format(DateTime.fromMillisecondsSinceEpoch(of['received'] as int)),
  ].join(' · ');

  static IconData icon(String op) => switch (op) {
    'free_up' => Icons.cleaning_services_outlined,
    'delete_items' || 'delete_album' => Icons.delete_outline,
    'set_favorite' => Icons.favorite_border,
    'set_captions' => Icons.notes,
    _ when op.contains('album') => Icons.photo_album_outlined,
    _ when op.contains('person') || op.contains('people') => Icons.person_outline,
    _ => Icons.auto_awesome_outlined,
  };

  static String op(Translations t, String op) => switch (op) {
    'set_favorite' => t.agents_op_set_favorite,
    'set_captions' => t.agents_op_set_captions,
    'create_album' => t.agents_op_create_album,
    'rename_album' => t.agents_op_rename_album,
    'add_to_album' => t.agents_op_add_to_album,
    'remove_from_album' => t.agents_op_remove_from_album,
    'name_person' => t.agents_op_name_person,
    'create_person' => t.agents_op_create_person,
    'add_to_person' => t.agents_op_add_to_person,
    'remove_from_person' => t.agents_op_remove_from_person,
    'merge_people' => t.agents_op_merge_people,
    'hide_person' => t.agents_op_hide_person,
    'delete_items' => t.agents_op_delete_items,
    'free_up' => t.agents_op_free_up,
    'delete_album' => t.agents_op_delete_album,
    'cancel' => t.agents_op_cancel,
    _ => t.agents_op_change,
  };

  static String status(Translations t, Map<String, dynamic> result) {
    final applied = result['applied'] as int? ?? 0;
    return switch (result['status']) {
      'applied' => applied == 0 ? t.agents_already : t.agents_status_applied(count: applied),
      'partial' => t.agents_partial(
        done: applied,
        skipped: (result['skipped'] as int? ?? 0) + (result['rejected'] as int? ?? 0),
      ),
      'skipped' => t.agents_status_skipped,
      'rejected' => t.agents_status_rejected,
      'declined' => t.agents_status_declined,
      'cancelled' => t.agents_status_cancelled,
      'waiting_for_review' => t.agents_status_waiting,
      _ => t.agents_status_failed,
    };
  }
}

/// What assistants changed, newest first, each with a way back
class AgentActivityPage extends StatefulWidget {
  const AgentActivityPage({super.key});

  @override
  State<AgentActivityPage> createState() => _AgentActivityPageState();
}

class _AgentActivityPageState extends State<AgentActivityPage> {
  List<Map<String, dynamic>>? _history;

  /// Why there is nothing to show
  String? _problem;
  bool _isBusy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_do('state'));
  }

  Future<void> _do(String action, [Map<String, Object?> how = const {}]) async {
    if (_history != null) {
      setState(() => _isBusy = true);
    }
    String? problem;
    Map<String, dynamic>? state;
    try {
      state = await DrimeService.instance.agents(action, how);
    } on Exception catch (error) {
      problem = error is DrimeException
          ? error.message
          : mounted
          ? context.t.scaffold_body_error_occurred
          : null;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _isBusy = false;
      _history = (state?['history'] as List?)?.cast<Map<String, dynamic>>() ?? _history;
      _problem = _history == null ? problem : null;
    });
    if (action == 'undo' && state != null) {
      problem = _aboutUndo(how['id'], state['undone']);
    }
    if (problem != null && _history != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(problem)));
    }
  }

  /// What there is to say after "Undo": something could not be taken back, or nothing was left to take back because it
  /// was changed again since. null: it is undone.
  String? _aboutUndo(Object? id, Object? undone) {
    final change = _history?.where((change) => change['id'] == id).firstOrNull;
    if (change != null && change['status'] != 'undone') {
      return context.t.agents_undo_failed;
    }
    return undone == 0 ? context.t.agents_undo_nothing : null;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final history = _history;
    return Scaffold(
      appBar: AppBar(centerTitle: false, title: Text(t.agents_activity)),
      body: history == null
          ? Center(
              child: switch (_problem) {
                null => const CircularProgressIndicator(),
                final problem => Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(problem, textAlign: TextAlign.center),
                ),
              },
            )
          : history.isEmpty
          ? Center(
              child: Padding(padding: const EdgeInsets.all(24), child: Text(t.agents_activity_empty)),
            )
          : ListView(
              children: [
                for (final change in history)
                  ListTile(
                    isThreeLine: true,
                    leading: Icon(AgentWords.icon('${(change['results'] as List).firstOrNull?['op'] ?? ''}')),
                    title: Text(AgentWords.origin(change), style: context.textTheme.labelMedium),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final result in (change['results'] as List).cast<Map<String, dynamic>>()) ...[
                          Text('${AgentWords.op(t, '${result['op']}')}: ${AgentWords.status(t, result)}'),
                          for (final reason in (result['reasons'] as List? ?? const []).take(3))
                            Text('$reason', style: context.textTheme.bodySmall),
                        ],
                        if (change['note'] case final String note) Text('“$note”', style: context.textTheme.bodySmall),
                      ],
                    ),
                    trailing: change['status'] == 'undone'
                        ? Text(t.agents_undone)
                        : change['canUndo'] == true
                        ? TextButton(
                            onPressed: _isBusy ? null : () => _do('undo', {'id': change['id']}),
                            child: Text(t.undo),
                          )
                        : null,
                  ),
              ],
            ),
    );
  }
}
