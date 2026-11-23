import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../core/models/device.dart';
import '../core/models/file_metadata.dart';
import '../core/models/transfer_session.dart';
import '../features/identity/pairing_service.dart';
import 'lan/local_server.dart';
import 'lan/lan_client.dart';
import 'lan/lan_discovery_service.dart';
import 'webrtc_service.dart';

class SmartRouter {
  final Device localDevice;
  late final LocalHttpServer? _localServer;
  late final LanDiscoveryService? _lanDiscovery;
  late final LanClient? _lanClient;
  final WebRtcService _webRtcService = WebRtcService();

  List<Device> _nearbyLanDevices = [];
  List<Device> get nearbyLanDevices => _nearbyLanDevices;

  final _activeSessionsController = StreamController<List<TransferSession>>.broadcast();
  Stream<List<TransferSession>> get activeSessionsStream => _activeSessionsController.stream;

  final _nearbyDevicesController = StreamController<List<Device>>.broadcast();
  Stream<List<Device>> get nearbyDevicesStream => _nearbyDevicesController.stream;

  final Map<String, TransferSession> _sessions = {};
  Map<String, TransferSession> get sessions => _sessions;

  final PairHandshakeCallback? onPairHandshake;
  final FileProgressCallback? onFileProgress;
  final FileCompletedCallback? onFileCompleted;
  final DownloadDirectoryProvider? getDownloadDirectory;
  final TextReceivedCallback? onTextReceived;

  SmartRouter({
    required this.localDevice,
    this.onPairHandshake,
    this.onFileProgress,
    this.onFileCompleted,
    this.getDownloadDirectory,
    this.onTextReceived,
  }) {
    if (!kIsWeb) {
      _localServer = LocalHttpServer(
        localDevice: localDevice,
        onTransferRequest: _handleIncomingTransferApproval,
        onTextReceived: onTextReceived ?? _handleIncomingText,
        onPairHandshake: onPairHandshake,
        onFileProgress: onFileProgress,
        onFileCompleted: onFileCompleted,
        getDownloadDirectory: getDownloadDirectory,
      );

      _lanDiscovery = LanDiscoveryService(
        localDevice: localDevice,
        localPort: LocalHttpServer.defaultPort,
      );
      _lanClient = LanClient();
    } else {
      _localServer = null;
      _lanDiscovery = null;
      _lanClient = null;
    }
  }

  Future<void> initialize() async {
    final server = _localServer;
    final discovery = _lanDiscovery;
    if (!kIsWeb && server != null && discovery != null) {
      final port = await server.start();
      if (port != null) {
        await discovery.start();
        discovery.peersStream.listen((peers) {
          // Merge beacon discovered peers with any manually connected peers
          final manual = _nearbyLanDevices.where((d) => !peers.any((p) => p.id == d.id)).toList();
          _nearbyLanDevices = [...peers, ...manual];
          _nearbyDevicesController.add(_nearbyLanDevices);
        });
      }
    }
  }

  /// Probe a specific IP address directly across subnets/routers
  Future<Device?> probeAndConnectIp(String ip, [int port = LocalHttpServer.defaultPort]) async {
    final client = _lanClient;
    if (kIsWeb || client == null) return null;

    final device = await client.probeDevice(ip, port);
    if (device != null) {
      // Ensure the device knows its target IP
      final resolved = Device(
        id: device.id,
        alias: device.alias,
        platform: device.platform,
        lanIps: [ip],
        listenPort: port,
        x25519PublicKey: device.x25519PublicKey,
        ed25519PublicKey: device.ed25519PublicKey,
        lastSeen: DateTime.now(),
        isTrusted: device.isTrusted,
      );
      _nearbyLanDevices.removeWhere((d) => d.id == resolved.id);
      _nearbyLanDevices.insert(0, resolved);
      _nearbyDevicesController.add(_nearbyLanDevices);
      return resolved;
    }
    return null;
  }

  /// Stream a file directly to the recipient over LAN with backpressure
  Future<bool> streamFileToDevice({
    required Device targetDevice,
    required SharedFileMetadata file,
    required String sessionId,
    required Function(int sentBytes) onProgress,
  }) async {
    final client = _lanClient;
    if (!kIsWeb && client != null && targetDevice.lanIps.isNotEmpty && targetDevice.listenPort != null) {
      for (final ip in targetDevice.lanIps) {
        if (file.localPath == null) continue;
        final fileObj = File(file.localPath!);
        if (!fileObj.existsSync()) continue;
        final byteStream = fileObj.openRead();
        final ok = await client.streamFile(
          targetIp: ip,
          targetPort: targetDevice.listenPort!,
          sessionId: sessionId,
          fileMetadata: file,
          byteStream: byteStream,
          onProgress: onProgress,
        );
        if (ok) return true;
      }
    }
    return false;
  }

  /// Send bidirectional pairing handshake to a remote peer over LAN
  Future<bool> sendPairHandshake({
    required Device targetDevice,
    required PairingPayload payload,
  }) async {
    final client = _lanClient;
    if (!kIsWeb && client != null && targetDevice.lanIps.isNotEmpty && targetDevice.listenPort != null) {
      for (final ip in targetDevice.lanIps) {
        final ok = await client.sendPairHandshake(
          targetIp: ip,
          targetPort: targetDevice.listenPort!,
          payload: payload,
        );
        if (ok) return true;
      }
    }
    return false;
  }

  /// Automatically select best route (LAN direct or WAN WebRTC) and beam text
  Future<TransferRoute> sendText({
    required Device targetDevice,
    required String text,
  }) async {
    // 1. Try LAN Route first if target has local IP and client is available
    final client = _lanClient;
    if (!kIsWeb && client != null && targetDevice.lanIps.isNotEmpty && targetDevice.listenPort != null) {
      for (final ip in targetDevice.lanIps) {
        final success = await client.sendText(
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
    return true;
  }

  void _handleIncomingText(String senderAlias, String text) {
    debugPrint('[SmartRouter] Received text from $senderAlias: $text');
  }

  void dispose() {
    _localServer?.stop();
    _lanDiscovery?.stop();
    _lanClient?.close();
    _webRtcService.dispose();
    _activeSessionsController.close();
  }
}
