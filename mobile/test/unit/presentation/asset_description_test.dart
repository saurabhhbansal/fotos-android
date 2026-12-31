import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_details/description.widget.dart';
import 'package:mocktail/mocktail.dart';

import '../factories/local_asset_factory.dart';
import 'presentation_context.dart';

void main() {
  late PresentationContext context;
  final (photo, next) = (LocalAssetFactory.create(id: 'one'), LocalAssetFactory.create(id: 'two'));
  final shown = ValueNotifier<(BaseAsset, ExifInfo?)?>(null);

  setUpAll(() => registerFallbackValue(photo));

  setUp(() async {
    context = await PresentationContext.create();
    when(() => context.service.asset.service.saveCaption(any(), any())).thenAnswer((_) async {});
  });

  tearDown(() => context.dispose());

  Future<void> open(WidgetTester tester, {String? caption}) async {
    shown.value = (photo, ExifInfo(description: caption));
    await tester.pumpTestWidget(
      context,
      ValueListenableBuilder(
        valueListenable: shown,
        builder: (_, value, _) => switch (value) {
          null => const SizedBox(),
          (final asset, final details) => SheetAssetDescription(asset: asset, exifInfo: details),
        },
      ),
    );
  }

  List<Object?> saved() => verify(() => context.service.asset.service.saveCaption(captureAny(), captureAny())).captured;

  testWidgets('a caption for a photo that is not backed up is saved when the details close', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), 'At the lake');
    shown.value = null;
    await tester.pump();
    expect(saved(), [photo, 'At the lake']);
  });

  testWidgets('it belongs to the photo it was written for', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), 'First');
    shown.value = (next, const ExifInfo(description: 'Second'));
    await tester.pump();
    expect(saved(), [photo, 'First']);
    expect(find.text('Second'), findsOneWidget);
    shown.value = null;
    await tester.pump();
    verifyNever(() => context.service.asset.service.saveCaption(any(), any()));
  });

  testWidgets('it is saved when the app goes to the background, once', (tester) async {
    await open(tester, caption: 'Old');
    await tester.enterText(find.byType(TextField), 'New');
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    expect(saved(), [photo, 'New']);
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  });

  testWidgets('details that arrive while typing do not take the text away', (tester) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), 'Half a sen');
    shown.value = (photo, const ExifInfo(make: 'Samsung', description: 'Old'));
    await tester.pump();
    expect(find.text('Half a sen'), findsOneWidget);
  });
}
