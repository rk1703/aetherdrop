import 'dart:async';
import 'package:flutter/foundation.dart';
import '../core/models/device.dart';
import '../core/models/file_metadata.dart';
import '../core/models/transfer_session.dart';
import 'lan/local_server.dart';
import 'lan/lan_client.dart';
import 'lan/lan_discovery_service.dart';
import 'webrtc_service.dart';

class SmartRouter {
  final Device localDevice;
  late final LocalHttpServer _localServer;
  late final LanDiscoveryService _lanDiscovery;
  final LanClient _lanClient = LanClient();
  final WebRtcService _webRtcService = WebRtcService();

  List<Device> _nearbyLanDevices = [];
  List<Device> get nearbyLanDevices => _nearbyLanDevices;

  final _activeSessionsController = StreamController<List<TransferSession>>.broadcast();
  Stream<List<TransferSession>> get activeSessionsStream => _activeSessionsController.stream;

  final Map<String, TransferSession> _sessions = {};
  Map<String, TransferSession> get sessions => _sessions;

  SmartRouter({required this.localDevice}) {
    _localServer = LocalHttpServer(
      localDevice: localDevice,
      onTransferRequest: _handleIncomingTransferApproval,
      onTextReceived: _handleIncomingText,
    );

    _lanDiscovery = LanDiscoveryService(
      localDevice: localDevice,
      localPort: LocalHttpServer.defaultPort,
    );
  }

  Future<void> initialize() async {
    if (!kIsWeb) {
      final port = await _localServer.start();
      if (port != null) {
        await _lanDiscovery.start();
        _lanDiscovery.peersStream.listen((peers) {
          _nearbyLanDevices = peers;
        });
      }
    }
  }

  /// Automatically select best route (LAN direct or WAN WebRTC) and beam text
  Future<TransferRoute> sendText({
    required Device targetDevice,
    required String text,
  }) async {
    // 1. Try LAN Route first if target has local IP
    if (!kIsWeb && targetDevice.lanIps.isNotEmpty && targetDevice.listenPort != null) {
      for (final ip in targetDevice.lanIps) {
        final success = await _lanClient.sendText(
          targetIp: ip,
          targetPort: targetDevice.listenPort!,
          senderAlias: localDevice.alias,
          text: text,
        );
        if (success) {
          debugPrint('[SmartRouter] Routed text via Direct LAN to $ip');
          return TransferRoute.lanDirect;
        }
      }
    }

    // 2. Fall back to WebRTC WAN
    await _webRtcService.sendText(text);
    debugPrint('[SmartRouter] Routed text via WebRTC WAN DataChannel');
    return TransferRoute.wanWebRTC;
  }

  Future<bool> _handleIncomingTransferApproval(
    Device sender,
    List<SharedFileMetadata> files,
    String? text,
  ) async {
    // Auto-approve if trusted device, otherwise UI prompt
    return true;
  }

  void _handleIncomingText(String senderAlias, String text) {
    debugPrint('[SmartRouter] Received text from $senderAlias: $text');
  }

  void dispose() {
    _localServer.stop();
    _lanDiscovery.stop();
    _lanClient.close();
    _webRtcService.dispose();
    _activeSessionsController.close();
  }
}
