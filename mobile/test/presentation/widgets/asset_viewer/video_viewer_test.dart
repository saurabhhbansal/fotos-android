import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/platform/playback_api.g.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/video_viewer.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/video_player_provider.dart';
import 'package:immich_mobile/providers/asset_viewer/viewer_sound.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:native_video_player/native_video_player.dart';

import '../../../infrastructure/repository.mock.dart';
import '../../../unit/factories/local_asset_factory.dart';
import '../../../unit/factories/remote_asset_factory.dart';
import '../../../unit/presentation/presentation_context.dart';

class _Connectivity extends Fake implements ConnectivityApi {
  bool isOnline = true;

  @override
  Future<List<NetworkCapability>> getCapabilities() async => isOnline ? [NetworkCapability.wifi] : [];
}

class _Media extends Fake implements AssetMediaRepository {
  File? file;
  final asked = <String>[];

  @override
  Future<File?> downloadOriginal(String remoteId, {required String name, required Completer<void> cancel}) async {
    asked.add(remoteId);
    return file;
  }

  @override
  Future<void> discard(File file) async {}
}

class _Sound extends Fake implements PlaybackApi {
  final audible = <bool>[];

  @override
  Future<void> followVolume(bool isOn) async {}

  @override
  Future<void> setAudible(bool isAudible) async => audible.add(isAudible);
}

/// The player on Android's side
class _Player {
  static const _channel = MethodChannel('me.albemala.native_video_player.api.7');

  final loaded = <String>[];
  var height = 1080;
  double? volume;
  double speed = 1;
  int? jumpedTo;
  var plays = 0;
  var isPlaying = false;

  _Player() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'loadVideoSource':
          loaded.add((call.arguments as Map)['path'] as String);
        case 'play':
          plays++;
          isPlaying = true;
        case 'setPlaybackSpeed':
          speed = (call.arguments as num).toDouble();
        case 'seekTo':
          jumpedTo = call.arguments as int;
        case 'setVolume':
          volume = (call.arguments as num).toDouble();
        case 'pause' || 'stop':
          isPlaying = false;
        case 'isPlaying':
          return isPlaying;
        case 'getVideoInfo':
          return {'height': height, 'width': height, 'duration': 9000};
      }
      return null;
    });
  }

  Future<void> say(WidgetTester tester, String method, [Object? value]) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, value)),
      (_) {},
    );
    await tester.pump();
    await tester.pump();
  }
}

void main() {
  late PresentationContext context;
  late MockStorageRepository storage;

  final local = LocalAssetFactory.create(id: 'local-1').copyWith(type: .video, playbackStyle: .video);
  final remote = RemoteAssetFactory.create(type: .video, localId: local.id);

  setUp(() async {
    context = await PresentationContext.create();
    storage = MockStorageRepository();
    final assets = context.service.asset.service;
    when(() => assets.getAsset(remote)).thenAnswer((_) async => remote);
    when(() => assets.getAsset(local)).thenAnswer((_) async => local);
    when(() => assets.getLocalAsset(local.id)).thenAnswer((_) async => local);
  });

  tearDown(() async {
    await context.dispose();
  });

  Future<VideoSource?> pumpViewer(WidgetTester tester, BaseAsset asset) async {
    await tester.pumpTestWidget(
      context,
      NativeVideoViewer(asset: asset, image: const SizedBox()),
      overrides: [storageRepositoryProvider.overrideWithValue(storage)],
      expectSettle: false,
    );
    return tester.state<NativeVideoViewerState>(find.byType(NativeVideoViewer)).videoSource;
  }

  testWidgets('plays the local file when it exists', (tester) async {
    final file = File('/videos/local-1.mp4');
    when(() => storage.getFileForAsset(local.id)).thenAnswer((_) async => file);

    final source = await pumpViewer(tester, remote);

    expect(source?.type, VideoSourceType.file);
    expect(source?.path, endsWith(file.path));
  });

  testWidgets('plays the server copy when the local file cannot be read', (tester) async {
    when(() => storage.getFileForAsset(local.id)).thenAnswer((_) async => null);

    final source = await pumpViewer(tester, remote);

    expect(source?.type, VideoSourceType.network);
    expect(source?.path, endsWith('/assets/${remote.id}/video/playback'));
  });

  testWidgets('gives up when a local only asset has no file', (tester) async {
    when(() => storage.getFileForAsset(local.id)).thenAnswer((_) async => null);

    final source = await pumpViewer(tester, local);

    expect(source, isNull);
  });

  group('a video', () {
    late _Connectivity connectivity;
    late _Media media;
    late _Player player;
    late _Sound sound;
    final online = RemoteAssetFactory.create(type: .video);
    final wheel = find.byWidgetPredicate((widget) => widget is AnimatedOpacity && widget.opacity == 1);

    setUp(() {
      connectivity = _Connectivity();
      media = _Media();
      player = _Player();
      sound = _Sound();
      when(() => context.service.asset.service.getAsset(online)).thenAnswer((_) async => online);
    });

    Future<void> open(WidgetTester tester, BaseAsset asset) async {
      await tester.pumpTestWidget(
        context,
        NativeVideoViewer(asset: asset, isCurrent: true, sound: .viewer, image: const SizedBox()),
        overrides: [
          storageRepositoryProvider.overrideWithValue(storage),
          connectivityApiProvider.overrideWithValue(connectivity),
          assetMediaRepositoryProvider.overrideWithValue(media),
          viewerMutedProvider.overrideWith((_) => ViewerSound(sound)),
        ],
        expectSettle: false,
      );
      tester.state<NativeVideoViewerState>(find.byType(NativeVideoViewer)).attach(NativeVideoPlayerController(7));
      await tester.pump();
      await tester.pump();
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }

    testWidgets('is tried once more from the whole file, and then says that the phone has no use for its format', (
      tester,
    ) async {
      media.file = File('/tmp/whole.mp4');
      await open(tester, online);
      expect(player.loaded.single, endsWith('/assets/${online.id}/video/playback'));

      await player.say(tester, 'onError', 'Response code: 500');
      expect(media.asked, [online.id]);
      expect(player.loaded.last, endsWith('/tmp/whole.mp4'));
      expect(find.byType(VideoTroubleNote), findsNothing);

      await player.say(tester, 'onError', 'Decoder failed');
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('This phone can’t play this video'), findsOneWidget);
      expect(find.textContaining('safe in Drime'), findsOneWidget);
      expect(wheel, findsNothing);
      expect(media.asked, hasLength(1));
      await close(tester);
    });

    testWidgets('is given up when the player says nothing at all', (tester) async {
      await open(tester, online);
      await tester.pump(const Duration(seconds: 46));
      await tester.pump();
      expect(media.asked, hasLength(1));
      expect(find.byType(VideoTroubleNote), findsOneWidget);
      await close(tester);
    });

    testWidgets('starts muted, and stops the music of other apps only while it is heard', (tester) async {
      await open(tester, online);
      await player.say(tester, 'onPlaybackReady');
      expect((player.isPlaying, player.volume), (true, 0));
      expect(sound.audible, isEmpty);

      final container = ProviderScope.containerOf(tester.element(find.byType(NativeVideoViewer)));
      final muted = container.read(viewerMutedProvider.notifier)
        ..volume(5)
        ..volume(4);
      await tester.pump();
      expect(player.volume, 0);
      muted.volume(5);
      await tester.pump();
      expect((player.volume, sound.audible.single), (1, true));
      muted.interrupted();
      await tester.pump();
      expect((player.isPlaying, sound.audible.last), (false, false));
      muted.volume(0);
      await tester.pump();
      expect(player.volume, 0);
      await close(tester);
    });

    testWidgets('in slow motion shows the longer time, and jumps to the right place', (tester) async {
      await open(tester, online);
      final container = ProviderScope.containerOf(tester.element(find.byType(NativeVideoViewer)));
      final provider = videoPlayerProvider(online.id);
      await player.say(tester, 'onPlaybackReady');
      expect(container.read(provider).duration, const Duration(seconds: 9));
      container.read(provider.notifier).setFrameRate(240);
      // 0.6 seconds at each end, and eight times the middle
      expect(container.read(provider).duration, const Duration(milliseconds: 63600));
      expect(player.speed, 1);

      await player.say(tester, 'onPlaybackPositionChanged', 1600);
      expect(player.speed, 0.125);
      expect(container.read(provider).position, const Duration(milliseconds: 8600));
      container.read(provider.notifier).seekTo(const Duration(milliseconds: 16600));
      await tester.pump(const Duration(milliseconds: 200));
      expect(player.jumpedTo, 2600);
      await player.say(tester, 'onPlaybackPositionChanged', 8500);
      expect(player.speed, 1);
      await close(tester);
    });

    testWidgets('waits for the connection and then starts by itself', (tester) async {
      connectivity.isOnline = false;
      await open(tester, online);
      await tester.pump(const Duration(seconds: 4));
      expect(find.textContaining('needs a connection'), findsOneWidget);
      expect(wheel, findsNothing);
      expect(player.loaded, isEmpty);

      connectivity.isOnline = true;
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.byType(VideoTroubleNote), findsNothing);
      expect(player.loaded, hasLength(1));
      await player.say(tester, 'onPlaybackReady');
      expect(player.plays, 1);
      await close(tester);
    });

    testWidgets('goes on where the connection broke', (tester) async {
      await open(tester, online);
      await player.say(tester, 'onPlaybackReady');
      await player.say(tester, 'onPlaybackPositionChanged', 4000);
      connectivity.isOnline = false;
      await player.say(tester, 'onError', 'Unable to connect');
      expect(find.textContaining('needs a connection'), findsOneWidget);
      expect(media.asked, isEmpty);

      connectivity.isOnline = true;
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      await player.say(tester, 'onPlaybackReady');
      expect(player.loaded, hasLength(2));
      expect(player.isPlaying, isTrue);
      await close(tester);
    });

    testWidgets('that has sound only says so instead of staying black', (tester) async {
      player.height = 0;
      await open(tester, online);
      await player.say(tester, 'onPlaybackReady');
      expect(find.byType(VideoTroubleNote), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      await player.say(tester, 'onPlaybackReady');
      expect(find.text('This phone can’t play this video'), findsOneWidget);
      expect(player.isPlaying, isFalse);
      await close(tester);
    });

    testWidgets('can be tried again when it could not be loaded', (tester) async {
      await open(tester, online);
      await player.say(tester, 'onError', 'Response code: 500');
      expect(find.text('This video couldn’t be loaded'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();
      expect(player.loaded, hasLength(2));
      expect(find.byType(VideoTroubleNote), findsNothing);
      await close(tester);
    });
  });
}
