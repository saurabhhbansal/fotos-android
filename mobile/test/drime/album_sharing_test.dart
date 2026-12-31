import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/presentation/pages/album_options.page.dart';

import '../unit/factories/remote_album_factory.dart';
import '../unit/presentation/presentation_context.dart';

class _Drime extends DrimeService {
  final asked = <(String, String, Map<String, Object?>)>[];
  AlbumSharing sharing;

  /// Copying waits for this; then it answers as if nobody had cancelled
  Completer<void>? copying;

  _Drime(this.sharing) : super(Uri.parse('http://127.0.0.1:1'), 'secret');

  @override
  Future<AlbumSharing> share(String album, [String action = 'show', Map<String, Object?> how = const {}]) async {
    asked.add((album, action, how));
    return sharing = switch (action) {
      'invite' => AlbumSharing(
        album: sharing.album,
        people: [(id: 'p', number: 20, email: how['email']! as String, name: 'Anna', canEdit: how['canEdit'] as bool?)],
      ),
      'link' => AlbumSharing(
        album: sharing.album,
        link: (url: 'https://dri.me/x', download: how['download'] as bool?, expires: null, isLocked: false),
      ),
      'unlink' => AlbumSharing(album: sharing.album),
      _ => sharing,
    };
  }

  @override
  Future<Map<String, dynamic>> call(String path, [Map<String, Object?> body = const {}]) async {
    if (path != 'share') {
      return super.call(path, body);
    }
    asked.add(('', '${body['action']}', body));
    return const {};
  }

  @override
  Future<({String? problem, AlbumSharing sharing})> copyAlbum(
    String album, {
    required bool isPlain,
    required String job,
    void Function(int done, int total)? progress,
  }) async {
    asked.add((album, 'copy', {'isPlain': isPlain}));
    progress?.call(1, 2);
    await copying?.future;
    return (sharing: sharing = const AlbumSharing(album: 'shared'), problem: '1 of 2 added.');
  }
}

void main() {
  late PresentationContext context;

  setUp(() async => context = await PresentationContext.create());
  tearDown(() => context.dispose());

  testWidgets('an album is copied first, then shared with whom the person confirmed', (tester) async {
    final drime = DrimeService.instance = _Drime(const AlbumSharing(missing: 2, bytes: 2048));
    final album = RemoteAlbumFactory.create();
    await tester.pumpTestWidget(context, AlbumOptionsPage(album: album));
    await tester.pumpAndSettle();
    expect(find.textContaining('2.0 KiB'), findsOneWidget);

    await tester.tap(find.text('Invite People'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'nobody');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    expect(drime.asked.map((call) => call.$2), ['show'], reason: 'this is no address');
    await tester.enterText(find.byType(TextField), 'anna@example.org');
    await tester.pumpAndSettle();
    expect(find.textContaining('Drime sends anna@example.org'), findsOneWidget);
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();

    expect(drime.asked.map((call) => (call.$1, call.$2)).skip(1), [(album.id, 'copy'), ('shared', 'invite')]);
    expect(drime.asked.last.$3, {'email': 'anna@example.org', 'canEdit': false});
    expect(find.text('Anna'), findsOneWidget);
    expect(find.text('1 of 2 added.'), findsOneWidget);
    expect(tester.takeException(), null);
  });

  testWidgets('a person is removed only after a question, and who may add is one switch', (tester) async {
    final drime = DrimeService.instance = _Drime(
      const AlbumSharing(
        album: 'shared',
        people: [(id: 'p', number: 9, email: 'a@b.de', name: 'Anna', canEdit: false)],
      ),
    );
    await tester.pumpTestWidget(context, AlbumOptionsPage(album: RemoteAlbumFactory.create()));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(drime.asked.last.$2, 'permitAll');
    expect(drime.asked.last.$3['canEdit'], true);

    await tester.tap(find.byWidgetPredicate((widget) => widget is PopupMenuButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove user'));
    await tester.pumpAndSettle();
    expect(find.text('Remove this person?'), findsOneWidget);
    expect(drime.asked.last.$2, 'permitAll');
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(drime.asked.last.$2, 'remove');
    expect(drime.asked.last.$3['person'], 'p');
  });

  testWidgets('a copying that still runs is followed again when the page opens', (tester) async {
    final drime = DrimeService.instance = _Drime(const AlbumSharing(missing: 3, copying: 'job-1'))
      ..copying = Completer();
    await tester.pumpTestWidget(context, AlbumOptionsPage(album: RemoteAlbumFactory.create()));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(drime.asked.map((call) => call.$2), ['show', 'copy']);
    expect(find.text('Cancel'), findsOneWidget);
    drime.copying!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Cancel'), findsNothing);
    expect(tester.takeException(), null);
  });

  testWidgets('a link is made and turned off', (tester) async {
    final drime = DrimeService.instance = _Drime(const AlbumSharing(album: 'shared'));
    await tester.pumpTestWidget(context, AlbumOptionsPage(album: RemoteAlbumFactory.create()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Share Link'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create link'));
    await tester.pumpAndSettle();
    expect(drime.asked.map((call) => call.$2), ['show', 'link'], reason: 'nothing was missing');
    expect(drime.asked.last.$3, {'download': true, 'expires': null, 'password': null});
    expect(find.text('https://dri.me/x'), findsOneWidget);

    await tester.tap(find.text('Turn off link'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(drime.asked.last.$2, 'unlink');
    expect(find.text('https://dri.me/x'), findsNothing);
  });

  for (final (what, button) in [('link', 'Create link'), ('invitation', 'Share')]) {
    testWidgets('no $what after Cancel, even when the copying was just done', (tester) async {
      final drime = DrimeService.instance = _Drime(const AlbumSharing(missing: 2))..copying = Completer();
      await tester.pumpTestWidget(context, AlbumOptionsPage(album: RemoteAlbumFactory.create()));
      await tester.pumpAndSettle();
      await tester.tap(find.text(what == 'link' ? 'Share Link' : 'Invite People'));
      await tester.pumpAndSettle();
      if (what == 'invitation') {
        await tester.enterText(find.byType(TextField), 'anna@example.org');
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text(button));
      // (the bar in the page never settles)
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('Cancel'));
      drime.copying!.complete();
      await tester.pumpAndSettle();
      expect(drime.asked.map((call) => call.$2), ['show', 'copy', 'stop', 'show']);
      expect(find.text('Cancel'), findsNothing);
      expect(tester.takeException(), null);
    });
  }

  testWidgets('somebody else’s album can only be left', (tester) async {
    DrimeService.instance = _Drime(const AlbumSharing(album: 'shared', isMine: false));
    await tester.pumpTestWidget(context, AlbumOptionsPage(album: RemoteAlbumFactory.create()));
    await tester.pumpAndSettle();
    expect(find.text('Invite People'), findsNothing);
    expect(find.text('Share Link'), findsNothing);
    expect(find.text('Leave album'), findsOneWidget);
  });
}
