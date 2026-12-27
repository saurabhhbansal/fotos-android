import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/widgets/settings/agent_activity.dart';
import 'package:immich_mobile/widgets/settings/agent_request.page.dart';
import 'package:immich_mobile/widgets/settings/agent_settings.dart';

import '../unit/presentation/presentation_context.dart';

class _Drime extends DrimeService {
  final asked = <(String, Map<String, Object?>)>[];
  Exception? problem;
  final state = <String, dynamic>{
    'isViewOnly': false,
    'sharing': {'changes': false, 'people': false, 'locations': false, 'originals': false, 'pictures': 0},
    'requests': <Map<String, dynamic>>[],
    'history': <Map<String, dynamic>>[],
  };

  _Drime() : super(Uri.parse('http://127.0.0.1:1'), 'secret');

  @override
  Future<Map<String, dynamic>> agents([String action = 'state', Map<String, Object?> how = const {}]) async {
    if (problem case final problem?) {
      throw problem;
    }
    if (action != 'state') {
      asked.add((action, how));
    }
    if (action == 'sharing') {
      state['sharing'] = how;
    }
    return {...state};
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

  Future<void> show(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.reset);
    await tester.pumpTestWidget(context, page);
    await tester.pump(const Duration(milliseconds: 400));
  }

  const link = {
    'host': 'fotos.me.workers.dev',
    'url': 'https://fotos.me.workers.dev/mcp',
    'key': 'a-long-key-0123456789',
  };

  testWidgets('a server is set up with a token or by hand', (tester) async {
    await show(tester, const Scaffold(body: AgentSettings()));
    expect(find.text('Set up with Cloudflare'), findsOneWidget);
    await tester.tap(find.text('Connect a server you made yourself'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextField).first, 'https://mine.example');
    await tester.enterText(find.byType(TextField).last, 'a long secret');
    await tester.tap(find.text('Continue'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(drime.asked.single.$1, 'byHand');
    expect(drime.asked.single.$2, {'address': 'https://mine.example', 'secret': 'a long secret'});

    drime.state['ask'] = {
      'kind': 'account',
      'accounts': [
        {'id': 'a', 'name': 'Home'},
      ],
    };
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    await tester.tap(find.text('Home'));
    expect(drime.asked.last.$1, 'choose');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a connected server shows its address, but not the key', (tester) async {
    drime.state['link'] = {...link, 'isMade': true, 'hasSignIn': true};
    await show(tester, const Scaffold(body: AgentSettings()));
    expect(find.text('fotos.me.workers.dev'), findsOneWidget);
    expect(find.textContaining('a-long-key-0123456789'), findsNothing);
    expect(find.text('Remove server'), findsOneWidget);
    expect(find.text('Update server'), findsNothing);
    await tester.tap(find.text('Allow changes'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(drime.asked.last.$1, 'sharing');
    expect(drime.asked.last.$2['changes'], isTrue);
    await tester.tap(find.text('Disconnect'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(drime.asked.map((call) => call.$1), isNot(contains('disconnect')), reason: 'it asks first');
    await tester.tap(find.text('Disconnect').last);
    await tester.pump(const Duration(milliseconds: 400));
    expect(drime.asked.last.$1, 'disconnect');
    expect(tester.takeException(), null);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a phone that only looks can’t set anything up', (tester) async {
    drime.state['isViewOnly'] = true;
    await show(tester, const Scaffold(body: AgentSettings()));
    expect(find.byType(FilledButton), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a proposal says how much is left of it, and can be turned down', (tester) async {
    final request = {
      'id': 'chg_1#0',
      'kind': 'delete_items',
      'items': ['p1', 'p2'],
      'client': 'Claude',
      'note': 'Blurred',
      'received': 0,
    };
    await show(tester, AgentRequestPage(request: request));
    expect(find.text('Delete 2 items'), findsOneWidget);
    expect(find.text('“Blurred”'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('p1')));
    await tester.pump();
    expect(find.text('Delete 1 item'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('p2')));
    await tester.pump();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    await tester.tap(find.text('Don’t do this'));
    await tester.pump();
    expect(drime.asked.single.$2, {'id': 'chg_1#0', 'isDeclined': true});
  });

  testWidgets('what was changed can be taken back', (tester) async {
    drime.state['history'] = [
      {
        'id': 'chg_1',
        'received': 0,
        'client': 'Claude',
        'status': 'applied',
        'canUndo': true,
        'results': [
          {'op': 'set_favorite', 'status': 'applied', 'applied': 3},
        ],
      },
    ];
    await show(tester, const AgentActivityPage());
    expect(find.text('Favorites: 3 items'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pump();
    expect(drime.asked.single.$1, 'undo');
  });

  testWidgets('an album goes as a whole: nothing to choose', (tester) async {
    await show(
      tester,
      const AgentRequestPage(
        request: {
          'id': 'r',
          'kind': 'delete_album',
          'album': 'album-1',
          'items': ['p5'],
          'client': 'Claude',
          'received': 0,
        },
      ),
    );
    expect(find.byKey(const ValueKey('p5')), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsNothing);
    await tester.tap(find.byKey(const ValueKey('p5')));
    await tester.pump();
    expect(find.byIcon(Icons.circle_outlined), findsNothing);
  });

  testWidgets('says why there is no activity to show, and forgets a problem that is over', (tester) async {
    drime.problem = const DrimeException(0, 'No connection to Drime.');
    await show(tester, const AgentActivityPage());
    expect(find.text('No connection to Drime.'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await show(tester, const Scaffold(body: AgentSettings()));
    expect(find.text('No connection to Drime.'), findsOneWidget);
    drime.problem = null;
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(find.text('No connection to Drime.'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
