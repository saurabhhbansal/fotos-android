import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_api.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/presentation/pages/activities.page.dart';
import 'package:immich_mobile/presentation/widgets/album/album_talk.widget.dart';
import 'package:immich_mobile/providers/album_talk.provider.dart';

import '../unit/factories/remote_album_factory.dart';
import '../unit/presentation/presentation_context.dart';

const _album = '00000000-0000-4000-8005-000000000001';

class _Drime extends DrimeService {
  final asked = <String>[];
  final comments = <Map<String, Object?>>[
    {'id': 1, 'photo': 'p1', 'who': 'Anna', 'user': 'a', 'isMe': false, 'at': '2026-12-30T10:00:00Z'},
    {'id': 2, 'photo': 'p1', 'who': 'Anna', 'user': 'a', 'isMe': false, 'text': 'Nice', 'at': '2026-12-30T11:00:00Z'},
  ];
  bool isRefusing = false;

  _Drime() : super(Uri.parse('http://127.0.0.1:1'), 'secret');

  @override
  Future<Map<String, dynamic>> call(String path, [Map<String, Object?> body = const {}]) async {
    asked.add('${body['action']}');
    if (body['action'] == 'activity') {
      return {
        'events': [
          {
            'album': _album,
            'name': 'Goa',
            'who': 'Anna',
            'user': 'a',
            'isMe': false,
            'at': '2026-12-29T10:00:00Z',
            'photos': ['p1', 'p2'],
            'videos': 0,
          },
        ],
      };
    }
    if (isRefusing && body['action'] != 'talk') {
      throw const DrimeException(403, 'Drime does not allow that.');
    }
    switch (body['action']) {
      case 'like':
        comments.add({'id': 3, 'photo': (body['photos']! as List).first, 'who': 'Me', 'user': 'm', 'isMe': true});
      case 'comment':
        comments.add({'id': 4, 'photo': body['photo'], 'who': 'Me', 'user': 'm', 'isMe': true, 'text': body['text']});
      case 'uncomment':
        comments.removeWhere((comment) => comment['id'] == body['comment']);
    }
    return {
      'problem': null,
      'comments': [...comments],
    };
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

  test('likes of a day are one line, comments one each, the newest first', () {
    AlbumComment said(int id, String photo, String who, DateTime at, [String? text]) =>
        (id: id, photo: photo, who: (id: who, name: who, isMe: false), text: text, at: at);
    final day = DateTime(2026, 12, 30, 12);
    final updates = albumUpdates([
      said(1, 'a', '7', day),
      said(2, 'a', '7', day.add(const Duration(minutes: 1))),
      said(3, 'b', '7', day.add(const Duration(minutes: 2))),
      said(4, 'a', '8', day.add(const Duration(minutes: 3))),
      said(5, 'a', '8', day.add(const Duration(minutes: 4)), 'Nice'),
    ]);
    expect(
      [for (final update in updates) (update.who.id, update.photos.join(), update.text)],
      [('8', 'a', 'Nice'), ('8', 'a', null), ('7', 'ba', null)],
    );
  });

  testWidgets('the activity of an album: who added, liked and commented what', (tester) async {
    await tester.pumpTestWidget(
      context,
      ActivitiesPage(
        album: RemoteAlbumFactory.create(id: _album, name: 'Goa'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('added 2 photos', findRichText: true), findsOneWidget);
    expect(find.textContaining('liked 1 item', findRichText: true), findsOneWidget);
    expect(find.textContaining('commented: “Nice”', findRichText: true), findsOneWidget);

    await tester.tap(find.byType(AlbumLikeButton));
    await tester.pumpAndSettle();
    expect(drime.asked.last, 'like');
    expect(find.byIcon(Icons.thumb_up), findsOneWidget);
  });

  testWidgets('comments are written and deleted, and a refusal is said and keeps the text', (tester) async {
    await tester.pumpTestWidget(
      context,
      const Center(
        child: AlbumCommentsButton(album: _album, photo: 'p1'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
    await tester.tap(find.byType(AlbumCommentsButton));
    await tester.pumpAndSettle();
    expect(find.text('Nice'), findsOneWidget);

    drime.isRefusing = true;
    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    expect(find.text('Drime does not allow that.'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Hello');

    drime.isRefusing = false;
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '');
    expect(find.text('Hello'), findsOneWidget);
    await tester.tap(find.byType(PopupMenuButton<void>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete comment'));
    await tester.pumpAndSettle();
    expect(find.text('Hello'), findsNothing);
  });
}
