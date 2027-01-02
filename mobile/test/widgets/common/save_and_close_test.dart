import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/server/person.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/presentation/widgets/people/person_edit_name_modal.widget.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:mocktail/mocktail.dart';

import '../../medium/repository_context.dart';
import '../../widget_tester_extensions.dart';

class _MockPersonApi extends Mock implements PersonApiRepository {}

void main() {
  testWidgets('Save tapped twice sends it once and closes only the dialog', (tester) async {
    final ctx = MediumRepositoryContext();
    final api = _MockPersonApi();
    final done = <Completer<Person>>[];
    const person = Person(id: '00000000-0000-0000-0000-000000000001', name: 'Alice');
    registerFallbackValue(person);
    when(() => api.update(any(), name: any(named: 'name'))).thenAnswer((_) {
      final answer = Completer<Person>();
      done.add(answer);
      return answer.future;
    });
    await tester.runAsync(() async {
      final user = await ctx.newUser();
      await ctx.newPerson(id: person.id, ownerId: user.id, name: 'Alice');
    });
    await tester.pumpConsumerWidget(
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (page) => Scaffold(
                body: TextButton(
                  onPressed: () => showDialog<String>(
                    context: page,
                    builder: (_) => const PersonNameEditForm(person: person),
                  ),
                  child: const Text('PERSON PAGE'),
                ),
              ),
            ),
          ),
          child: const Text('LIBRARY'),
        ),
      ),
      overrides: [
        driftProvider.overrideWithValue(ctx.db),
        Store.db.overrideWithValue(ctx.db),
        personApiRepositoryProvider.overrideWithValue(api),
      ],
    );
    await tester.tap(find.text('LIBRARY'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PERSON PAGE'));
    await tester.pumpAndSettle();
    final save = tester.getCenter(find.text('Save'));
    await tester.tapAt(save);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tapAt(save);
    await tester.pump(const Duration(milliseconds: 150));
    expect(done, hasLength(1));
    await tester.runAsync(() async {
      for (final answer in done) {
        answer.complete(person);
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(find.byType(PersonNameEditForm), findsNothing);
    expect(find.text('PERSON PAGE'), findsOneWidget, reason: 'the page behind stays');
  });
}
