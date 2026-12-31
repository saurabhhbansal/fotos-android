import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/device_permission.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/widgets/common/photos_consent.dart';
import 'package:mocktail/mocktail.dart';

import '../unit/presentation/presentation_context.dart';

class _Permission extends Mock implements DevicePermissionService {}

void main() {
  late PresentationContext context;
  late _Permission android;

  setUp(() async {
    context = await PresentationContext.create();
    android = _Permission();
    when(() => android.galleryStatus()).thenAnswer((_) async => DevicePermissionStatus.denied);
    when(() => android.requestGallery()).thenAnswer((_) async => DevicePermissionStatus.granted);
  });
  tearDown(() => context.dispose());

  Future<NavigatorState> show(WidgetTester tester) async {
    await tester.pumpTestWidget(context, const Scaffold(body: Text('start')));
    return tester.state<NavigatorState>(find.byType(Navigator).last);
  }

  testWidgets('Android asks about the photos only after the app has said what for', (tester) async {
    final permission = GalleryPermissionNotifier(android);
    final asking = askForPhotos(await show(tester), permission);
    await tester.pumpAndSettle();
    expect(find.textContaining('your own Drime account'), findsOneWidget);
    expect(find.textContaining('when, where'), findsOneWidget);
    verifyNever(() => android.requestGallery());
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(await asking, DevicePermissionStatus.granted);
    verify(() => android.requestGallery()).called(1);
  });

  testWidgets('who says not now is left alone', (tester) async {
    final permission = GalleryPermissionNotifier(android);
    final asking = askForPhotos(await show(tester), permission);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(await asking, DevicePermissionStatus.denied);
    expect(Store.tryGet(StoreKey.photosNotNow), true);
    await permission.askAgain();
    verifyNever(() => android.requestGallery());
  });

  testWidgets('with access there is no page', (tester) async {
    when(() => android.galleryStatus()).thenAnswer((_) async => DevicePermissionStatus.granted);
    expect(await askForPhotos(await show(tester), GalleryPermissionNotifier(android)), DevicePermissionStatus.granted);
    await tester.pumpAndSettle();
    expect(find.text('start'), findsOneWidget);
  });
}
