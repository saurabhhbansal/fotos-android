import 'dart:async';
import 'dart:io';

import 'package:crop_image/crop_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/aspect_ratios.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';
import 'package:immich_mobile/presentation/pages/edit/edit.page.dart';
import 'package:immich_mobile/presentation/pages/edit/editor.provider.dart';

import '../../../unit/presentation/presentation_context.dart';

/// A picture that never arrives
class _Never extends ImageProvider<_Never> {
  @override
  Future<_Never> obtainKey(ImageConfiguration configuration) async => this;
  @override
  ImageStreamCompleter loadImage(_Never key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(Completer<ImageInfo>().future);
}

void main() {
  late PresentationContext context;
  late WidgetRef ref;

  setUp(() async => context = await PresentationContext.create());
  tearDown(() => context.dispose());

  Future<void> open(
    WidgetTester tester,
    Future<void> Function(EditRecipe) apply, {
    Size size = const Size(1080, 2340),
    ImageProvider? provider,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final image = Image(image: provider ?? MemoryImage(File('assets/fotos-logo.png').readAsBytesSync()));
    await tester.pumpTestWidget(
      context,
      Consumer(
        builder: (c, widgetRef, _) {
          ref = widgetRef;
          return TextButton(
            onPressed: () => Navigator.of(c).push(
              MaterialPageRoute<void>(
                builder: (_) => EditImagePage(image: image, applyEdits: apply),
              ),
            ),
            child: const Text('OPEN'),
          );
        },
      ),
      expectSettle: false,
    );
    await tester.pump(const Duration(seconds: 1));
    if (provider == null) {
      await tester.runAsync(() => precacheImage(image.image, tester.element(find.text('OPEN'))));
    }
    ref.read(editorStateProvider.notifier).init(const EditRecipe(), const ExifInfo(width: 1000, height: 800));
    await tester.tap(find.text('OPEN'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await frames(tester);
  }

  testWidgets('while it saves the editor stays, asks nothing and takes no changes', (tester) async {
    final done = Completer<void>();
    EditRecipe? sent;
    await open(tester, (recipe) {
      sent = recipe;
      return done.future;
    });
    await tester.tap(find.byIcon(Icons.rotate_right));
    await frames(tester);
    await tester.tap(find.byIcon(Icons.done_rounded));
    await tester.pump();

    await back(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(EditImagePage), findsOneWidget);
    await tester.tap(find.byIcon(Icons.rotate_right), warnIfMissed: false);
    await frames(tester);
    expect(sent!.rotation, 90);
    expect(ref.read(editorStateProvider).recipe.rotation, 90);

    done.complete();
    await frames(tester);
    expect(find.byType(EditImagePage), findsNothing);
    expect(find.text('OPEN'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a save that fails gives the editor back', (tester) async {
    await open(tester, (recipe) async => throw Exception('no connection'));
    await tester.tap(find.byIcon(Icons.rotate_right));
    await frames(tester);
    await tester.tap(find.byIcon(Icons.done_rounded));
    await frames(tester);
    await back(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Confirm'));
    await frames(tester);
    expect(find.byType(EditImagePage), findsNothing);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('what lies on top of the editor when the save ends is not closed in its place', (tester) async {
    final done = Completer<void>();
    await open(tester, (recipe) => done.future);
    await tester.tap(find.byIcon(Icons.rotate_right));
    await frames(tester);
    await tester.tap(find.byIcon(Icons.done_rounded));
    await tester.pump();
    final navigator = Navigator.of(tester.element(find.byType(EditImagePage)));
    unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const Text('ON TOP'))));
    await frames(tester);
    done.complete();
    await frames(tester);
    expect(find.text('ON TOP'), findsOneWidget);
    navigator.pop();
    await frames(tester);
    expect(find.byType(EditImagePage), findsNothing);
    expect(find.text('OPEN'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  group('a format', () {
    final square = find.descendant(
      of: find.ancestor(of: find.text('1:1'), matching: find.byType(Column)).first,
      matching: find.byType(IconButton),
    );

    testWidgets('can not be chosen before the picture is there', (tester) async {
      await open(tester, (recipe) async {}, provider: _Never());
      expect(tester.widget<IconButton>(square).onPressed, isNull);
    });

    testWidgets('can be chosen afterwards', (tester) async {
      await open(tester, (recipe) async {});
      await tester.tap(square);
      await frames(tester);
      expect(ref.read(editorStateProvider).aspectRatio, CropAspectRatio.ratio1x1);
    });
  });

  for (final (name, size) in [
    ('landscape', const Size(780, 360)),
    ('a longer phone in landscape', const Size(915, 412)),
    ('split screen', const Size(360, 390)),
    ('a small phone', const Size(360, 640)),
  ]) {
    testWidgets('the photo keeps its room beside the tools: $name', (tester) async {
      tester.view.padding = const FakeViewPadding(top: 72);
      tester.view.viewPadding = const FakeViewPadding(top: 72);
      await open(tester, (recipe) async {}, size: size * 3);
      for (final tab in ['Crop', 'Adjust', 'Looks']) {
        await tester.tap(find.text(tab));
        await frames(tester);
        final picture = tester.getSize(find.byType(CropImage));
        expect(picture.height, greaterThan(size.height * 0.25), reason: '$tab: $picture');
        expect(picture.width, greaterThan(size.width * 0.3), reason: '$tab: $picture');
      }
      await tester.ensureVisible(find.text('Vivid'));
      await tester.tap(find.text('Vivid'));
      await frames(tester);
      expect(tester.takeException(), isNull);
    });
  }
}
