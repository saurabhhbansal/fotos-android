import 'dart:io';

import 'package:crop_image/crop_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';
import 'package:immich_mobile/presentation/pages/edit/edit.page.dart';
import 'package:immich_mobile/presentation/pages/edit/editor.provider.dart';

import '../unit/presentation/presentation_context.dart';

void main() {
  late PresentationContext context;

  setUp(() async => context = await PresentationContext.create());
  tearDown(() => context.dispose());

  testWidgets('light, colours and looks are saved with crop and turn', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    EditRecipe? saved;
    late WidgetRef ref;
    final image = Image(image: MemoryImage(File('assets/fotos-logo.png').readAsBytesSync()));
    await tester.pumpTestWidget(
      context,
      Consumer(
        builder: (_, widgetRef, _) {
          ref = widgetRef;
          return EditImagePage(image: image, applyEdits: (recipe) async => saved = recipe);
        },
      ),
      expectSettle: false,
    );
    // a real picture is read outside of the test's clock
    await tester.runAsync(() => precacheImage(image.image, tester.element(find.byType(EditImagePage))));
    ref
        .read(editorStateProvider.notifier)
        .init(const EditRecipe(rotation: 90, look: EditLook.warm), const ExifInfo(width: 1000, height: 800));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Adjust'));
    await tester.pumpAndSettle();
    expect(find.byType(Slider), findsNWidgets(4));
    await tester.drag(find.byType(Slider).first, const Offset(60, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Looks'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Vivid'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final recipe = ref.read(editorStateProvider).recipe;
    expect((recipe.rotation, recipe.look, recipe.isWhole), (90, EditLook.vivid, true));
    expect(recipe.tones.brightness, greaterThan(0));

    // the photo as it was taken, while a finger rests on it
    final finger = await tester.startGesture(tester.getCenter(find.byType(CropImage)));
    await tester.pump(const Duration(seconds: 1));
    final original = find.byWidgetPredicate((widget) => widget is Image && widget.fit == BoxFit.contain);
    expect(original, findsOneWidget);
    await finger.up();
    await tester.pumpAndSettle();
    expect(original, findsNothing);

    await tester.tap(find.byIcon(Icons.undo_rounded));
    await tester.pumpAndSettle();
    expect(ref.read(editorStateProvider).recipe.look, EditLook.warm);
    await tester.tap(find.byIcon(Icons.redo_rounded));
    await tester.pumpAndSettle();
    expect(ref.read(editorStateProvider).recipe.toJson(), recipe.toJson());
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(Icons.done_rounded));
    await tester.pump(const Duration(seconds: 1));
    expect(saved?.toJson(), recipe.toJson());
    // until the note about it is gone
    await tester.pump(const Duration(seconds: 10));
  });

  test('the shape of the original, when its size is known', () {
    expect(const EditorState(originalWidth: 400, originalHeight: 200).originalRatio, 2);
    expect(const EditorState().originalRatio, isNull);
  });
}
