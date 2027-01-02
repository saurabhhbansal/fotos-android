import 'package:immich_mobile/drime/agents/agent_format.dart';

typedef AgentPeopleResult = ({int applied, int already, Map<String, int> refused, String? undo});

/// What a change needs from the library. Items that an assistant may not know about (hidden, deleted, of shared albums) do
/// not exist here.
abstract interface class AgentLibrary {
  /// The ID an item has now, which may be another than the one the assistant saw. null: nothing can be changed on it,
  /// as it is gone or only on the phone.
  String? current(String item);
  bool isOnlyOnPhone(String item);
  bool isFavorite(String item);
  String caption(String item);

  /// null: it doesn't exist
  String? albumName(String album);
  Set<String> albumMembers(String album);
  String? personName(String person);

  Future<void> setFavorite(List<String> items, bool value);
  Future<void> setCaptions(Map<String, String> captions);

  /// [request]: the assistant's own ID for the album. Asked twice, there is still one.
  Future<String> createAlbum(String name, List<String> items, {required String request});
  Future<void> renameAlbum(String album, String name);
  Future<void> addToAlbum(String album, List<String> items);
  Future<void> removeFromAlbum(String album, List<String> items);

  /// Its photos stay.
  Future<void> deleteAlbum(String album);
  Future<void> setPersonName(String person, String name);

  /// The face of [person] in these items is theirs. `create`: makes the person, with this name.
  Future<AgentPeopleResult> addToPerson(String person, List<String> items, {String? from, String? create});
  Future<AgentPeopleResult> removeFromPerson(String person, List<String> items);
  Future<AgentPeopleResult> mergePeople(List<String> others, String into);
  Future<AgentPeopleResult> hidePerson(String person);

  /// How much is as before again
  Future<int> restorePeople(String undo);
}

/// Applies the changes of assistants, as `AgentApply.swift` of the iPhone app does. Each can be applied twice with the same
/// outcome: finished ones are known by their ID, and every operation compares what the assistant saw, what is there now and
/// what it wants. Where the person changed the same thing since, theirs stays.
///
/// Deleting and freeing up space are never done here. They become requests to the person.
class AgentApplier {
  static const _attempts = 3;
  static const _gone = 'No longer in the library (or hidden).';
  static const _onlyOnPhone = 'Not backed up yet; only the phone has it.';
  static const _albumGone = 'The album no longer exists.';
  static const _personGone = 'The person no longer exists.';
  static const _phoneWins = 'Changed on the phone in the meantime; the phone’s version was kept.';

  final AgentState state;
  final AgentLibrary library;

  /// Called after every step, so that at most one operation is repeated when the app ends.
  final Future<void> Function() save;

  const AgentApplier(this.state, this.library, this.save);

  Future<void> _finish(String id, AgentResult result, DateTime now, {String? client, String? note}) {
    state.put(
      AgentBatch(
        id: id,
        received: now,
        client: client,
        note: note,
        count: 1,
        results: [result],
        generation: state.generation,
      ),
    );
    return save();
  }

  Future<void> reject(AgentRejected rejected, DateTime now) async {
    if (rejected.id case final id? when !state.isDone(id)) {
      await _finish(id, AgentResult.rejected('change', rejected.reason), now);
    }
  }

  Future<void> refuse(AgentChange change, String why, DateTime now) async {
    if (!state.isDone(change.id)) {
      final result = AgentResult.rejected('change', why);
      await _finish(change.id, result, now, client: change.client, note: change.note);
    }
  }

  /// In the order they were uploaded. false: something could not be done now. It and the rest wait for the next time, as
  /// the order matters.
  Future<bool> apply(List<AgentChange> changes, DateTime now) async {
    // counts for every change that has not started, also for one listed before it
    final cancelled = {
      for (final change in changes)
        if (!state.isDone(change.id))
          for (final op in change.ops)
            if (op?.op == 'cancel') op!.change,
    };
    for (final change in changes) {
      if (state.isDone(change.id)) {
        continue;
      }
      if (cancelled.contains(change.id) && state.batch(change.id) == null) {
        final result = AgentResult('change', status: 'cancelled');
        await _finish(change.id, result, now, client: change.client, note: change.note);
      } else if (!await _apply(change, now)) {
        return false;
      }
    }
    return true;
  }

  Future<bool> _apply(AgentChange change, DateTime now) async {
    final batch =
        state.batch(change.id) ??
        AgentBatch(id: change.id, received: now, client: change.client, note: change.note, count: change.ops.length);
    while (!batch.isFinished) {
      final op = change.ops[batch.results.length];
      if (op == null) {
        batch.results.add(AgentResult.rejected('unknown', 'This part of the change could not be read.'));
      } else if (op.problem case final problem?) {
        batch.results.add(AgentResult.rejected(AgentText.isId(op.op) ? op.op : 'unknown', problem));
      } else {
        try {
          final (result, undo) = await _run(op, batch);
          batch.results.add(result);
          if (undo != null) {
            batch.undo.insert(0, undo);
          }
          batch.attempts = 0;
        } on Exception {
          if (++batch.attempts < _attempts) {
            state.put(batch);
            await save();
            return false;
          }
          batch.attempts = 0;
          final result = AgentResult(op.op, status: 'failed');
          result.reasons.add('The phone could not make this change.');
          batch.results.add(result);
        }
      }
      batch.generation = state.generation + 1;
      state.put(batch);
      await save();
    }
    return true;
  }

  String? _album(String? id) {
    final real = id != null && id.startsWith('new-') ? state.albumIds[id] : id;
    return real != null && library.albumName(real) != null ? real : null;
  }

  String? _person(String? id) {
    final real = state.personIds[id] ?? id;
    return real != null && library.personName(real) != null ? real : null;
  }

  /// The item as it is named now; else it counts as skipped.
  String? _current(String id, AgentResult result) {
    final now = library.current(id);
    if (now == null) {
      result.skip(1, library.isOnlyOnPhone(id) ? _onlyOnPhone : _gone);
    }
    return now;
  }

  /// Each once and only those that can be changed
  List<String> _present(List<String> ids, AgentResult result) =>
      {for (final id in ids.toSet()) ?_current(id, result)}.toList();

  /// What was done, and what takes it back
  Future<(AgentResult, AgentOp?)> _run(AgentOp op, AgentBatch batch) async {
    final result = AgentResult(op.op);
    AgentOp? undo;
    AgentOp back(String op, Map<String, Object?> how) => AgentOp({'op': op, ...how});
    void people(AgentPeopleResult done) {
      result
        ..applied = done.applied
        ..already += done.already;
      done.refused.forEach((why, count) => result.reject(count, why));
      if (done.undo case final what?) {
        undo = back('restore_people', {'undo': what});
      }
    }

    switch (op.op) {
      case 'set_favorite':
        final wanted = op.value!;
        final there = _present(op.items, result);
        final todo = there.where((item) => library.isFavorite(item) != wanted).toList();
        result.already += there.length - todo.length;
        if (todo.isNotEmpty) {
          await library.setFavorite(todo, wanted);
          result.applied = todo.length;
          undo = back('set_favorite', {'value': !wanted, 'items': todo});
        }

      case 'set_captions':
        final todo = <String, String>{};
        final before = <Map<String, String>>[];
        for (final (:id, :was, :text) in op.captions) {
          final item = _current(id, result);
          if (item == null) {
            continue;
          }
          final now = todo[item] ?? library.caption(item);
          if (now == text) {
            result.already++;
          } else if (now != was) {
            result.skip(1, _phoneWins);
          } else {
            todo[item] = text;
            result.applied++;
            before.add({'id': item, 'was': text, 'text': now});
          }
        }
        if (todo.isNotEmpty) {
          await library.setCaptions(todo);
          undo = back('set_captions', {'captions': before.reversed.toList()});
        }

      case 'create_album':
        final name = AgentText.name(op.name!);
        final there = _present(op.items, result);
        if (_album(op.album) != null) {
          result.already++;
        } else {
          final made = await library.createAlbum(name, there, request: op.album!);
          state.albumIds[op.album!] = made;
          result.applied = 1;
          undo = back('take_album_back', {'items': there, 'album': made, 'name': name});
        }

      case 'take_album_back':
        final album = op.album!;
        final now = library.albumName(album);
        if (now == null) {
          result.skip(1, _albumGone);
          break;
        }
        // what later changes put in went in for the same album; one with something of the person's own stays
        final put = {
          ...op.items,
          for (final batch in state.batches)
            for (final other in batch.undo)
              if (other.op == 'remove_from_album' && other.album == album) ...other.items,
        };
        if (now != op.name || !put.containsAll(library.albumMembers(album))) {
          result.skip(1, _phoneWins);
          break;
        }
        await library.deleteAlbum(album);
        result.applied = 1;

      case 'rename_album':
        final album = _album(op.album);
        final wanted = AgentText.name(op.name!);
        final now = album == null ? null : library.albumName(album);
        if (album == null || now == null) {
          result.skip(1, _albumGone);
        } else if (now == wanted) {
          result.already++;
        } else if (now != op.was) {
          result.skip(1, _phoneWins);
        } else {
          await library.renameAlbum(album, wanted);
          result.applied = 1;
          undo = back('rename_album', {'album': album, 'was': wanted, 'name': now});
        }

      case 'add_to_album' || 'remove_from_album':
        final album = _album(op.album);
        if (album == null) {
          result.skip(op.items.length, _albumGone);
          break;
        }
        final isAdding = op.op == 'add_to_album';
        final inside = library.albumMembers(album);
        final there = _present(op.items, result);
        final todo = there.where((item) => inside.contains(item) != isAdding).toList();
        result.already += there.length - todo.length;
        if (todo.isNotEmpty) {
          await (isAdding ? library.addToAlbum(album, todo) : library.removeFromAlbum(album, todo));
          result.applied = todo.length;
          undo = back(isAdding ? 'remove_from_album' : 'add_to_album', {'album': album, 'items': todo});
        }

      case 'name_person':
        final person = _person(op.person);
        final now = person == null ? null : library.personName(person);
        final wanted = AgentText.name(op.name!);
        if (person == null || now == null) {
          result.skip(1, _personGone);
        } else if (now == wanted) {
          result.already++;
        } else if (now != op.was) {
          result.skip(1, _phoneWins);
        } else {
          await library.setPersonName(person, wanted);
          result.applied = 1;
          undo = back('name_person', {'person': person, 'was': wanted, 'name': now});
        }

      case 'create_person':
        final there = _present(op.items, result);
        if (there.isNotEmpty) {
          // always the same for this ID, should the app end before it is noted
          final made = _person(op.person) ?? AgentText.madePerson(op.person!);
          people(await library.addToPerson(made, there, create: AgentText.name(op.name ?? '')));
          if (library.personName(made) != null) {
            state.personIds[op.person!] = made;
          }
        }

      case 'add_to_person':
        final person = _person(op.person);
        final from = _person(op.from);
        if (person == null || op.from != null && from == null) {
          result.skip(op.items.length, _personGone);
          break;
        }
        final there = _present(op.items, result);
        if (there.isNotEmpty) {
          people(await library.addToPerson(person, there, from: from));
        }

      case 'remove_from_person':
        final person = _person(op.person);
        if (person == null) {
          result.skip(op.items.length, _personGone);
          break;
        }
        final there = _present(op.items, result);
        if (there.isNotEmpty) {
          people(await library.removeFromPerson(person, there));
        }

      case 'merge_people':
        final person = _person(op.person);
        if (person == null) {
          result.skip(op.others.length, _personGone);
          break;
        }
        final others = <String>{};
        for (final (:id, :was) in op.others) {
          final other = _person(id);
          if (other == null) {
            result.skip(1, _personGone);
          } else if (library.personName(other) != was) {
            result.skip(1, _phoneWins);
          } else if (other != person) {
            others.add(other);
          }
        }
        if (others.isNotEmpty) {
          people(await library.mergePeople(others.toList(), person));
        }

      case 'hide_person':
        final person = _person(op.person);
        if (person == null) {
          result.skip(1, _personGone);
        } else if (library.personName(person) != op.was) {
          result.skip(1, _phoneWins);
        } else {
          people(await library.hidePerson(person));
        }

      case 'restore_people':
        result.applied = await library.restorePeople(op.json['undo'] as String);

      case 'delete_items' || 'free_up':
        final there = _present(op.items, result);
        if (there.isNotEmpty) {
          _wait(op, there, batch);
          return (result..status = AgentBatch.waitingStatus, null);
        }

      case 'delete_album':
        final album = _album(op.album);
        final name = album == null ? null : library.albumName(album);
        if (album == null || name == null) {
          result.skip(1, _albumGone);
        } else if (name != op.was) {
          result.skip(1, _phoneWins);
        } else {
          _wait(op, const [], batch, album: album, albumName: name);
          return (result..status = AgentBatch.waitingStatus, null);
        }

      case 'cancel':
        final target = op.change!;
        if (_withdraw(target)) {
          result.applied = 1;
        } else if (state.batch(target)?.status == 'cancelled') {
          result.already++;
        } else {
          result.reject(
            1,
            state.isDone(target)
                ? 'Already applied; the owner can undo it in the app under AI assistants → Activity.'
                : 'No such change.',
          );
        }

      default:
        return (AgentResult.rejected('unknown', 'This version of the app does not know this kind of change.'), null);
    }
    return (result..settle(), undo);
  }

  // Requests

  void _wait(AgentOp op, List<String> items, AgentBatch batch, {String? album, String? albumName}) {
    final request = AgentRequest(
      change: batch.id,
      index: batch.results.length,
      kind: op.op,
      items: items,
      album: album,
      albumName: albumName,
      client: batch.client,
      note: batch.note,
      received: batch.received,
    );
    state.requests
      ..removeWhere((other) => other.id == request.id)
      ..add(request);
  }

  /// The assistant takes its requests back.
  bool _withdraw(String change) {
    final batch = state.batch(change);
    if (batch == null || !batch.isWaiting) {
      return false;
    }
    for (final result in batch.results.where((result) => result.status == AgentBatch.waitingStatus)) {
      result.status = 'cancelled';
    }
    state.requests.removeWhere((request) => request.change == change);
    state.put(batch);
    return true;
  }

  /// This phone stops writing the list: whoever asked through it could never be told what became of it.
  Future<void> withdrawAll() async {
    for (final change in {for (final request in state.requests) request.change}) {
      _withdraw(change);
    }
    await save();
  }

  /// The person decided. [applied]: to how many items it was done
  Future<void> resolve(String request, {int applied = 0, int kept = 0, bool isDeclined = false}) async {
    final waiting = state.requests.where((other) => other.id == request).firstOrNull;
    if (waiting == null) {
      return;
    }
    state.requests.remove(waiting);
    final batch = state.batch(waiting.change);
    if (batch != null && waiting.index < batch.results.length) {
      final result = batch.results[waiting.index]..applied = applied;
      if (isDeclined) {
        result.status = 'declined';
      } else {
        result
          ..skip(kept, 'Kept by the owner, or could not be removed safely.')
          ..settle();
      }
      batch.generation = state.generation + 1;
      state.put(batch);
    }
    await save();
  }

  /// Takes a change back. What was changed again since stays. Returns how much was taken back; it counts as undone either
  /// way, unless something could not be done.
  Future<int> undo(String id) async {
    final batch = state.batch(id);
    if (batch == null || !batch.canUndo) {
      return 0;
    }
    var count = 0;
    final failed = <AgentOp>[];
    for (final op in batch.undo) {
      try {
        count += (await _run(op, AgentBatch(id: 'undo', received: DateTime.now(), count: 1))).$1.applied;
      } on Exception {
        failed.add(op);
      }
    }
    batch
      ..undo = failed
      ..isUndone = failed.isEmpty
      ..generation = state.generation + 1;
    state.put(batch);
    await save();
    return count;
  }
}
