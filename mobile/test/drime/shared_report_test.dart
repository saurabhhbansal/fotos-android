import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/drime/drime_service.dart';
import 'package:immich_mobile/drime/shared_hidden.dart';
import 'package:immich_mobile/widgets/sharing/shared_invitations.dart';
import 'package:immich_mobile/widgets/sharing/shared_report.dart';

import '../unit/presentation/presentation_context.dart';

class _Drime extends DrimeService {
  final done = <(List<HiddenThing>, bool)>[];
  List<AlbumInvitation> invitations = [
    (folder: 5, album: 'Party', person: (id: 9, name: 'Other', email: 'other@example.invalid')),
  ];
  List<HiddenThing> hidden = [];

  _Drime() : super(Uri.parse('http://127.0.0.1:1'), 'secret');

  @override
  Future<SharedHiddenState> sharedHidden() async => (invitations: invitations, hidden: hidden);

  @override
  Future<SharedHiddenState> hideShared(List<HiddenThing> things, {required bool isHidden}) async {
    done.add((things, isHidden));
    invitations = const [];
    hidden = isHidden ? things : const [];
    return sharedHidden();
  }
}

void main() {
  late PresentationContext context;
  late _Drime drime;
  final mails = <String>[];
  String? copied;

  setUp(() async {
    context = await PresentationContext.create();
    DrimeService.instance = drime = _Drime();
    mails.clear();
    copied = null;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
      mails.add((call.arguments as Map)['url'] as String);
      return false;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
  });
  tearDown(() => context.dispose());

  testWidgets('who invites is said first; the album shows after a yes', (tester) async {
    await tester.pumpTestWidget(context, const Scaffold(body: SharedInvitations()));
    await tester.pumpAndSettle();
    expect(find.text('Other invites you to “Party”'), findsOneWidget);
    expect(find.text('other@example.invalid'), findsOneWidget);
    await tester.tap(find.text('Show album'));
    await tester.pumpAndSettle();
    final (things, isHidden) = drime.done.single;
    expect((things.single.kind, things.single.id, isHidden), (HiddenKind.album, 5, false));
    expect(find.text('Show album'), findsNothing);
  });

  testWidgets('a report hides at once and is a mail the person sends', (tester) async {
    const subject = (folder: 5, album: 'Party', photo: 77, person: (id: 9, name: 'Other', email: null));
    await tester.pumpTestWidget(context, const SharedReportPage(subject: subject));
    await tester.pumpAndSettle();
    final send = find.widgetWithText(FilledButton, 'Report');
    expect(tester.widget<FilledButton>(send).onPressed, null, reason: 'a reason first');
    await tester.tap(find.text('Spam or fraud'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Block Other'));
    await tester.tap(find.text('Block Other'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pumpAndSettle();
    final (things, isHidden) = drime.done.single;
    expect([for (final thing in things) (thing.kind, thing.id)], [(HiddenKind.photo, 77), (HiddenKind.person, 9)]);
    expect(isHidden, true);
    // no app for mail here: the text is copied, and the address is said
    expect(find.textContaining(fotosMail), findsOneWidget);
    expect(copied, contains('Reason: Spam or fraud\nAlbum: Party (5)\nPhoto: 77\nPerson: Other (9)'));
    expect(tester.takeException(), null);
  });

  test('a comment is reported by itself, with whoever wrote it', () {
    const subject = (folder: 5, album: 'Party', photo: 77, person: (id: 9, name: 'Other', email: null));
    const comment = (id: 3, text: 'Not nice');
    expect(
      [for (final thing in subject.hides(isBlocked: true, comment: comment)) (thing.kind, thing.id, thing.name)],
      [(HiddenKind.comment, 3, 'Not nice'), (HiddenKind.person, 9, 'Other')],
    );
    expect(subject.mail('Spam', comment: comment), contains('Photo: 77\nComment 3: Not nice\nPerson: Other (9)'));
  });

  testWidgets('what is hidden can be shown again', (tester) async {
    drime.hidden = [(kind: HiddenKind.person, id: 9, name: 'Other'), (kind: HiddenKind.photo, id: 77, name: 'Party')];
    await tester.pumpTestWidget(context, const SharedHiddenPage());
    await tester.pumpAndSettle();
    expect(find.text('Photo in “Party”'), findsOneWidget);
    await tester.tap(find.text('Unblock'));
    await tester.pumpAndSettle();
    expect((drime.done.single.$1.single.id, drime.done.single.$2), (9, false));
    expect(find.text('Nothing is hidden'), findsOneWidget);
  });

  test('somebody Drime did not name goes with the album', () {
    const subject = (folder: 5, album: 'Party', photo: null, person: null);
    expect([for (final thing in subject.hides(isBlocked: true)) (thing.kind, thing.id)], [(HiddenKind.album, 5)]);
  });

  test('of several devices the later word counts, at the same time the one that hides', () {
    HiddenEntry entry(double at, {required bool isHidden}) =>
        HiddenEntry.of(HiddenKind.person, 1, isHidden: isHidden, at: at);
    final one = HiddenList([entry(10, isHidden: true)]);
    expect(
      one
          .merged([
            HiddenList([entry(11, isHidden: false)]),
          ])
          .isHidden(HiddenKind.person, 1),
      false,
    );
    expect(
      one
          .merged([
            HiddenList([entry(10, isHidden: false)]),
          ])
          .isHidden(HiddenKind.person, 1),
      true,
    );
    expect(
      one
          .merged([
            HiddenList([entry(9, isHidden: false)]),
          ])
          .isHidden(HiddenKind.person, 1),
      true,
    );
    // a clock that is slow
    final now = DateTime.fromMillisecondsSinceEpoch(5000);
    expect(one.changed(HiddenKind.person, 1, isHidden: false, at: now).isHidden(HiddenKind.person, 1), false);
    expect(HiddenList.isFile('shared-hidden-a (1).json', of: 'a'), true);
    expect(HiddenList.isFile('drime-photos-album-7.json'), false);
    expect(HiddenList.read([1, 2, 3]), null);
  });
}
