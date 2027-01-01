import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/platform/local_image_api.g.dart';
import 'package:immich_mobile/platform/remote_image_api.g.dart';
import 'package:immich_mobile/presentation/widgets/images/remote_image_provider.dart';

void main() {
  const remoteApi = 'dev.flutter.pigeon.immich_mobile.RemoteImageApi';
  const localApi = 'dev.flutter.pigeon.immich_mobile.LocalImageApi';
  const remote = BasicMessageChannel<Object?>('$remoteApi.requestImage', RemoteImageApi.pigeonChannelCodec);
  const local = BasicMessageChannel<Object?>('$localApi.requestImage', LocalImageApi.pigeonChannelCodec);

  testWidgets('a small copy that is gone from the gallery leaves the picture to Drime', (tester) async {
    final asked = <String>[];
    tester.binding.defaultBinaryMessenger
      ..setMockDecodedMessageHandler<Object?>(local, (message) async {
        asked.add('phone ${(message! as List<Object?>).first}');
        return const <Object?>[null];
      })
      ..setMockDecodedMessageHandler<Object?>(remote, (message) {
        asked.add('drime');
        return Completer<Object?>().future;
      });

    await tester.pumpWidget(
      const MaterialApp(
        home: Image(
          image: RemoteImageProvider(url: 'https://example.test/photo', smallCopy: (id: '7', size: Size.square(320))),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(asked, ['phone 7', 'drime']);
  });
}
