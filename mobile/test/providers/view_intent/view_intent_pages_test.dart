import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/domain/models/timeline.model.dart';
import 'package:immich_mobile/domain/services/timeline.service.dart';
import 'package:immich_mobile/drime/edit_recipe.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/models/auth/auth_state.model.dart';
import 'package:immich_mobile/platform/view_intent_api.g.dart';
import 'package:immich_mobile/presentation/pages/edit/editor.provider.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/providers/view_intent/view_intent_handler_android.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/toast.service.dart';
import 'package:immich_mobile/services/view_intent.service.dart';
import 'package:immich_mobile/services/view_intent_asset_resolver.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../service.mocks.dart';
import '../../unit/presentation/presentation_context.dart';

/// The app's own pages, each with nothing but its name on it
class _Router extends RootStackRouter implements AppRouter {
  static AutoRoute _page(PageInfo page) => AutoRoute(
    page: PageInfo(page.name, builder: (_) => Scaffold(body: Text(page.name))),
  );

  @override
  RouteType get defaultRouteType => const RouteType.material();

  @override
  late final List<AutoRoute> routes = [
    for (final page in [
      SplashScreenRoute.page,
      TabShellRoute.page,
      BackupConsentRoute.page,
      AssetViewerRoute.page,
      LockedFolderRoute.page,
      EditImageRoute.page,
    ])
      _page(page),
  ];
}

class _Service extends Fake implements ViewIntentService {
  final removed = <String>[];

  @override
  Future<void> setManagedTempFilePath(String path) async {}

  @override
  Future<void> cleanupManagedTempFile() async {}

  @override
  Future<void> cleanupTempFile(String path) async => removed.add(path);
}

class _Resolver extends Mock implements ViewIntentAssetResolver {}

class _Auth extends AuthNotifier {
  _Auth(Ref ref) : super(MockAuthService(), MockUserService(), MockSecureStorageService(), MockWidgetService(), ref) {
    state = const AuthState(
      userId: 'me',
      userEmail: '',
      name: '',
      isAuthenticated: true,
      isAdmin: false,
      profileImagePath: '',
    );
  }
}

class _Toast extends Fake implements ToastService {
  final errors = <String>[];

  @override
  void error(String message, {ToastOption? toast}) => errors.add(message);
}

final _handler = Provider((ref) => AndroidViewIntentHandler(ref));

void main() {
  late PresentationContext context;
  late _Router router;
  late _Resolver resolver;
  late _Service service;
  late _Toast toast;
  late ProviderContainer container;
  final file = ViewIntentPayload(path: '/cache/view_intent_1.jpg', mimeType: 'image/jpeg');

  setUpAll(() => registerFallbackValue(file));

  setUp(() async {
    context = await PresentationContext.create();
    router = _Router();
    resolver = _Resolver();
    service = _Service();
    toast = _Toast();
    final now = DateTime(2027);
    final BaseAsset asset = ViewedFile(
      path: file.path!,
      name: 'a.jpg',
      type: .image,
      createdAt: now,
      updatedAt: now,
      playbackStyle: .image,
    );
    when(() => context.service.asset.service.watchAsset(asset)).thenAnswer((_) => const Stream.empty());
    when(() => resolver.resolve(any())).thenAnswer(
      (_) async => ViewIntentResolvedAsset(
        asset: asset,
        timelineService: TimelineService((
          assetSource: (_, _) async => [asset],
          bucketSource: () => Stream.value([const Bucket(assetCount: 1)]),
          origin: .deepLink,
        )),
        viewIntentFilePath: file.path,
      ),
    );
  });
  tearDown(() => context.dispose());

  List<String> pages() => [for (final page in router.stack) page.name!];

  /// The app with these pages open, one on the other
  Future<void> open(WidgetTester tester, List<PageRouteInfo> routes) async {
    container = ProviderContainer(
      overrides: [
        ...context.overrides,
        appRouterProvider.overrideWithValue(router),
        viewIntentServiceProvider.overrideWithValue(service),
        viewIntentAssetResolverProvider.overrideWithValue(resolver),
        toastServiceProvider.overrideWithValue(toast),
        authProvider.overrideWith(_Auth.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpTestWidget(
      context,
      Router<Object>(
        routerDelegate: router.delegate(deepLinkBuilder: (_) => DeepLink(routes)),
        routeInformationParser: router.defaultRouteParser(),
        routeInformationProvider: router.routeInfoProvider(),
      ),
    );
    await tester.pumpAndSettle();
    expect(pages(), [for (final route in routes) route.routeName]);
  }

  Future<void> show(WidgetTester tester) async {
    unawaited(container.read(_handler).handle(file));
    await tester.pumpAndSettle();
  }

  PageRouteInfo page(String name) => PageRouteInfo(name);

  testWidgets('a photo of another app comes on top: what was open is there afterwards', (tester) async {
    await open(tester, [page(TabShellRoute.name), page(BackupConsentRoute.name)]);
    await show(tester);
    expect(pages(), [TabShellRoute.name, BackupConsentRoute.name, AssetViewerRoute.name]);
    await router.maybePop();
    await tester.pumpAndSettle();
    expect(pages(), [TabShellRoute.name, BackupConsentRoute.name]);
  });

  testWidgets('when the app has just started the library lies below it', (tester) async {
    await open(tester, [page(SplashScreenRoute.name)]);
    await show(tester);
    expect(pages(), [TabShellRoute.name, AssetViewerRoute.name]);
  });

  testWidgets('a photo that is open makes room', (tester) async {
    await open(tester, [page(TabShellRoute.name), page(AssetViewerRoute.name)]);
    final before = router.stack.last;
    await show(tester);
    expect(pages(), [TabShellRoute.name, AssetViewerRoute.name]);
    expect(router.stack.last, isNot(same(before)));
  });

  testWidgets('the locked folder closes as well', (tester) async {
    await open(tester, [page(TabShellRoute.name), page(LockedFolderRoute.name), page(AssetViewerRoute.name)]);
    await show(tester);
    expect(pages(), [TabShellRoute.name, AssetViewerRoute.name]);
  });

  group('the editor', () {
    final editing = [page(TabShellRoute.name), page(AssetViewerRoute.name), page(EditImageRoute.name)];
    EditorProvider editor() => container.read(editorStateProvider.notifier);

    Future<void> edit(WidgetTester tester) async {
      await open(tester, editing);
      editor().init(const EditRecipe(), const ExifInfo(width: 10, height: 10));
      editor().rotateCW();
    }

    testWidgets('asks before an edit that is not saved goes', (tester) async {
      await edit(tester);
      await show(tester);
      await tester.tap(find.text(StaticTranslations.instance.cancel));
      await tester.pumpAndSettle();
      expect(pages(), [for (final route in editing) route.routeName]);
      expect(service.removed, [file.path]);
      verifyNever(() => resolver.resolve(any()));

      await show(tester);
      await tester.tap(find.text(StaticTranslations.instance.confirm));
      await tester.pumpAndSettle();
      expect(pages(), [TabShellRoute.name, AssetViewerRoute.name]);
    });

    testWidgets('is waited for while it saves', (tester) async {
      await edit(tester);
      editor().setIsEditing(true);
      await show(tester);
      expect(pages(), hasLength(3));
      expect(find.byType(AlertDialog), findsNothing);

      await router.maybePop();
      editor().setIsEditing(false);
      await tester.pumpAndSettle();
      expect(pages(), [TabShellRoute.name, AssetViewerRoute.name]);
      verify(() => resolver.resolve(any())).called(1);
    });
  });

  testWidgets('a file that can not be read is said, and nothing closes', (tester) async {
    await open(tester, [page(TabShellRoute.name), page(AssetViewerRoute.name)]);
    final before = router.stack.last;
    when(() => resolver.resolve(any())).thenThrow(StateError('unreadable'));
    await show(tester);
    expect(toast.errors, [StaticTranslations.instance.viewed_file_unreadable]);
    expect(router.stack.last, same(before));
  });
}
