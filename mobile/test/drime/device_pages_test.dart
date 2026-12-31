import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/pages/backup/backup_folder.page.dart';

import '../unit/presentation/presentation_context.dart';

class _Drime extends DrimeService {
  final asked = <Map<String, Object?>>[];

  _Drime() : super(Uri.parse('http://127.0.0.1:1'), 'secret');

  static Map<String, Object?> _folder(int id, String name) => {'id': id, 'name': name};

  @override
  Future<Map<String, dynamic>> call(String path, [Map<String, Object?> body = const {}]) async {
    expect(path, 'device');
    asked.add(body);
    return switch (body['action']) {
      'folders' => {
        'folders': switch (body['id']) {
          null => [_folder(1, 'Camera uploads'), _folder(2, 'Family')],
          1 => [_folder(3, 'iPhone')],
          _ => const <Object>[],
        },
      },
      'type' => {
        'way': [_folder(2, 'Family')],
        'missing': ['2026', 'Pixel'],
      },
      'make' => _folder(10 + asked.length, body['name']! as String),
      'choose' when body['id'] == 3 && body['replaces'] != true => {'takenBy': 'Anna’s iPhone'},
      _ => {
        'name': 'Pixel',
        'path': 'Camera uploads/Pixel',
        'library': null,
        'isAsked': true,
        'isFurther': false,
        'isMissing': false,
        'others': const <Object>[],
        'loose': const <Object>[],
        'choices': const <Object>[],
      },
    };
  }

  Iterable<Map<String, Object?>> of(String action) => asked.where((body) => body['action'] == action);
}

/// (the bar at the top moves as long as a question is open)
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  late PresentationContext context;
  late _Drime drime;

  setUp(() async {
    context = await PresentationContext.create();
    DrimeService.instance = drime = _Drime();
  });

  tearDown(() => context.dispose());

  testWidgets('the folder of another device is only taken after asking', (tester) async {
    await tester.pumpTestWidget(context, const BackupFolderPage());
    await _settle(tester);
    expect(find.text('Back up to this folder'), findsNothing);
    await tester.tap(find.text('Camera uploads'));
    await _settle(tester);
    expect(find.text('Back up to this folder'), findsNothing, reason: 'it holds the folders of all devices');
    await tester.tap(find.text('iPhone'));
    await _settle(tester);
    await tester.tap(find.text('Back up to this folder'));
    await _settle(tester);
    expect(find.text('This is the folder of “Anna’s iPhone”'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(drime.of('choose').where((body) => body['replaces'] == true), isEmpty);
    await tester.tap(find.text('Back up to this folder'));
    await _settle(tester);
    await tester.tap(find.text('This phone replaces it'));
    await _settle(tester);
    expect(drime.of('choose').last, {'id': 3, 'replaces': true, 'action': 'choose'});
  });

  testWidgets('a typed path is made after asking', (tester) async {
    await tester.pumpTestWidget(context, const BackupFolderPage());
    await _settle(tester);
    await tester.tap(find.text('Type a path'));
    await _settle(tester);
    await tester.enterText(find.byType(TextField), 'Family/2026/Pixel');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(find.text('“Family/2026/Pixel” is not in your Drime yet.'), findsOneWidget);
    expect(drime.of('make'), isEmpty);
    await tester.tap(find.text('Create'));
    await _settle(tester);
    expect(drime.of('make').map((body) => body['name']), ['2026', 'Pixel']);
    expect(find.text('Pixel'), findsOneWidget);
    expect(find.text('Back up to this folder'), findsOneWidget);
  });
}
