import 'dart:ffi';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:ok_http/ok_http.dart';
import 'package:web_socket/web_socket.dart';

class NetworkRepository {
  static http.Client? _client;
  static Pointer<Void>? _clientPointer;

  static Future<void> init() async {
    final clientPointer = Pointer<Void>.fromAddress(await networkApi.getClientPointer());
    if (clientPointer == _clientPointer) {
      return;
    }
    _clientPointer = clientPointer;
    _client?.close();
    _client = OkHttpClient.fromJniGlobalRef(
      clientPointer,
      configuration: const OkHttpClientConfiguration(
        connectTimeout: Duration(seconds: 30),
        readTimeout: Duration(seconds: 60),
        writeTimeout: Duration(seconds: 60),
      ),
    );
  }

  /// Signs the app's native side in at the server too: it loads pictures and video itself.
  static Future<void> setSession(String serverUrl, String token) => networkApi.setSession(serverUrl, token);

  // ignore: avoid-unused-parameters
  static Future<WebSocket> createWebSocket(Uri uri, {Map<String, String>? headers, Iterable<String>? protocols}) =>
      OkHttpWebSocket.connectFromJniGlobalRef(_clientPointer!, uri, protocols: protocols);

  /// Returns the HTTP client the app's native side shares with Dart.
  ///
  /// It is HttpClientManager's OkHttpClient.
  ///
  /// Must call [init] before using this method.
  static http.Client get client => _client!;

  @visibleForTesting
  static set client(http.Client client) => _client = client;
}
