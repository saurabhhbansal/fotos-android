import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/store/person.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/smart/people_more.dart';
import 'package:immich_mobile/presentation/pages/people_collection.page.dart';
import 'package:immich_mobile/presentation/pages/person_review.page.dart';
import 'package:immich_mobile/presentation/widgets/people/person_pick_modal.widget.dart';
import 'package:immich_mobile/providers/infrastructure/people_groups.provider.dart';

import '../unit/presentation/presentation_context.dart';

class _Drime extends DrimeService {
  final answers = <String>[];
  final groups = <PeopleGroup>[];

  _Drime() : super(Uri.parse('http://127.0.0.1:1'), 'secret');

  @override
  Future<List<({int face, String? person, int photos})>> reviewPerson(String person) async => [
    (face: 1, person: null, photos: 1),
    (face: 2, person: 'other', photos: 7),
    (face: 3, person: null, photos: 1),
  ];

  @override
  Future<void> answerPerson(
    String person, {
    required bool isThem,
    required List<int> faces,
    required List<String> people,
  }) async => answers.add('$isThem $faces $people');

  @override
  Future<List<String>> alikePeople(String person) async => ['c'];

  @override
  Future<List<PeopleGroup>> peopleGroups({List<String>? people, String? name, bool isRemoved = false}) async {
    if (people != null) {
      groups.add((id: 'made', people: people, name: name));
    }
    return [...groups];
  }
}

void main() {
  late PresentationContext context;
  late _Drime drime;
  const people = [
    Person(id: 'a', name: 'Anna', isFavorite: true),
    Person(id: 'b', name: 'Berta'),
    Person(id: 'c', name: ''),
  ];

  setUp(() async {
    context = await PresentationContext.create();
    DrimeService.instance = drime = _Drime();
  });
  tearDown(() => context.dispose());

  Future<void> show(WidgetTester tester, Widget page) async {
    await tester.pumpTestWidget(
      context,
      page,
      overrides: [
        PersonStore.instance.all().overrideWith((ref) => Stream.value(people)),
        PersonStore.instance.hidden().overrideWith((ref) => Stream.value(const [])),
        peopleGroupsProvider.overrideWith(PeopleGroups.new),
      ],
    );
    await tester.pumpAndSettle();
  }

  testWidgets('what is tapped joins, what is declined is told at once', (tester) async {
    await show(
      tester,
      const PersonReviewPage(
        person: Person(id: 'a', name: 'Anna'),
      ),
    );
    expect(find.text('Tap everyone who is Anna'), findsOneWidget);
    expect(find.text('7 photos'), findsOneWidget);
    await tester.tap(find.byTooltip('Not this person').first);
    await tester.pumpAndSettle();
    expect(drime.answers, ['false [1] []']);
    await tester.tap(find.text('None of these'));
    await tester.pumpAndSettle();
    expect(drime.answers.last, 'false [3] [other]');
    expect(find.text('Nothing to review'), findsOneWidget);
  });

  testWidgets('several can be chosen: a group is made of them', (tester) async {
    await show(tester, const PeopleCollectionPage());
    await tester.tap(find.byTooltip('Select people'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Anna'));
    await tester.tap(find.text('Berta'));
    await tester.pumpAndSettle();
    expect(find.text('2 people selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Merge people'));
    await tester.pumpAndSettle();
    expect(find.text('Merge 2 people?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Create new group'));
    await tester.pumpAndSettle();
    expect(drime.groups.single.people, ['a', 'b']);
    expect(find.text('Anna, Berta'), findsOneWidget);
  });

  testWidgets('the most alike come first, and several are merged with one question', (tester) async {
    await show(
      tester,
      const Scaffold(
        body: PersonPickModal(
          without: Person(id: 'a', name: 'Anna'),
        ),
      ),
    );
    final names = tester.widgetList<CheckboxListTile>(find.byType(CheckboxListTile)).map((tile) => tile.key);
    expect(names, const [ValueKey('c'), ValueKey('b')]);
    await tester.tap(find.byType(CheckboxListTile).first);
    await tester.tap(find.byType(CheckboxListTile).last);
    await tester.pump();
    await tester.tap(find.text('Merge'));
    await tester.pumpAndSettle();
    expect(find.text('Merge 3 people?'), findsOneWidget);
  });
}
