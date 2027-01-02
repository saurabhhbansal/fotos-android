import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/server_info.provider.dart';
import 'package:immich_mobile/utils/debug_print.dart';
import 'package:logging/logging.dart';
import 'package:socket_io_client/socket_io_client.dart';

part 'websocket.provider.freezed.dart';

@freezed
abstract class WebsocketState with _$WebsocketState {
  const factory WebsocketState({Socket? socket, required bool isConnected}) = _WebsocketState;
}

class WebsocketNotifier extends StateNotifier<WebsocketState> {
  WebsocketNotifier(this._ref) : super(const WebsocketState(socket: null, isConnected: false));

  final _log = Logger('WebsocketNotifier');
  final Ref _ref;

  @override
  void dispose() {
    state.socket?.dispose();
    super.dispose();
  }

  /// Connects websocket to server unless an active socket already exists
  void connect() {
    if (state.socket?.active == true) {
      return;
    }
    state.socket?.dispose();
    final authenticationState = _ref.read(authProvider);

    if (authenticationState.isAuthenticated) {
      try {
        final endpoint = Uri.parse(Store.get(StoreKey.serverEndpoint));
        dPrint(() => "Attempting to connect to websocket");
        // Configure socket transports must be specified
        final Socket socket = io(
          endpoint.origin,
          OptionBuilder()
              .setPath("${endpoint.path}/socket.io")
              .setTransports(['websocket'])
              .setWebSocketConnector(NetworkRepository.createWebSocket)
              .enableReconnection()
              .enableForceNew()
              .enableForceNewConnection()
              .enableAutoConnect()
              .build(),
        );

        state = WebsocketState(isConnected: false, socket: socket);

        socket.onConnect((_) {
          dPrint(() => "Established Websocket Connection");
          state = WebsocketState(isConnected: true, socket: socket);
          _refreshServerInfo();
        });

        socket.onDisconnect((_) {
          dPrint(() => "Disconnect to Websocket Connection");
          state = WebsocketState(isConnected: false, socket: socket);
        });

        socket.on('error', (errorMessage) {
          _log.severe("Websocket Error - $errorMessage");
          state = WebsocketState(isConnected: false, socket: socket);
        });

        // the one thing the in-app server says on its own: the library changed
        socket.on('on_asset_update', _handleRemoteChange);
      } catch (e) {
        dPrint(() => "[WEBSOCKET] Catch Websocket Error - $e");
      }
    }
  }

  void disconnect() {
    dPrint(() => "Attempting to disconnect from websocket");

    state.socket?.dispose();
    state = const WebsocketState(isConnected: false, socket: null);
  }

  void _refreshServerInfo() {
    unawaited(_ref.read(serverInfoProvider.notifier).getServerFeatures());
    unawaited(_ref.read(serverInfoProvider.notifier).getServerConfig());
  }

  void _handleRemoteChange(dynamic _) {
    unawaited(_ref.read(backgroundSyncProvider).syncRemote(enqueue: true));
  }
}

final websocketProvider = StateNotifierProvider<WebsocketNotifier, WebsocketState>((ref) {
  return WebsocketNotifier(ref);
});
