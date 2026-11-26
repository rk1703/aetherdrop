import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import '../core/models/device.dart';
import '../core/models/file_metadata.dart';
import '../core/models/transfer_session.dart';
import '../features/identity/pairing_service.dart';
import 'lan/local_server.dart';
import 'lan/lan_client.dart';
import 'lan/lan_discovery_service.dart';
import 'signaling_relay_service.dart';
import 'webrtc_service.dart';

class SmartRouter {
  final Device localDevice;
  late final LocalHttpServer? _localServer;
  late final LanDiscoveryService? _lanDiscovery;
  late final LanClient? _lanClient;
  final WebRtcService _webRtcService = WebRtcService();
  final SignalingRelayService _signalingRelay = SignalingRelayService();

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
  final Future<PairingPayload> Function()? reciprocalPayloadProvider;

  WebRtcService get webRtcService => _webRtcService;

  SmartRouter({
    required this.localDevice,
    this.onPairHandshake,
    this.onFileProgress,
    this.onFileCompleted,
    this.getDownloadDirectory,
    this.onTextReceived,
    this.reciprocalPayloadProvider,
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

      _webRtcService.onFileProgress = (sessionId, fileName, receivedBytes, totalBytes) {
        onFileProgress?.call(sessionId, fileName, receivedBytes, totalBytes);
      };
      _webRtcService.onFileCompleted = (sessionId, fileName, savedPath, totalBytes) {
        onFileCompleted?.call(sessionId, fileName, savedPath, totalBytes);
      };
      _webRtcService.getDownloadDirectory = getDownloadDirectory;
      _webRtcService.receivedTextStream.listen((text) {
        onTextReceived?.call('Remote Peer (WAN)', text);
      });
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
          final manual = _nearbyLanDevices.where((d) => !peers.any((p) => p.id == d.id)).toList();
          _nearbyLanDevices = [...peers, ...manual];
          _nearbyDevicesController.add(_nearbyLanDevices);
        });
      }
    }

    // Start listening on Signaling Relay for Internet / WAN transfers
    if (!kIsWeb) {
      _signalingRelay.startListening(
        deviceId: localDevice.id,
        onMessage: (msg) async {
          await _handleIncomingSignal(msg);
        },
      );
    }
  }

  /// Listen to temporary 6-digit PIN topic on Signaling Relay (for Receiver)
  void listenToPin(String pin) {
    if (kIsWeb) return;
    final cleanPin = pin.replaceAll(RegExp(r'\s+|-'), '');
    _signalingRelay.listenToPin(
      pin: cleanPin,
      onMessage: (msg) async {
        if (msg['from'] == localDevice.id) return;
        await _handleIncomingSignal(msg, replyPin: cleanPin);
      },
    );
  }

  void stopListeningToPin() {
    _signalingRelay.stopListeningToPin();
  }

  Future<void> _handleIncomingSignal(Map<String, dynamic> msg, {String? replyPin}) async {
    final senderId = msg['from'] as String?;
    if (senderId == localDevice.id) return;
    final type = msg['type'] as String?;

    if (type == 'OFFER') {
      final sdp = msg['sdp'] as String?;
      if (sdp != null) {
        await _webRtcService.initializePeerConnection(
          onIceCandidate: (candidate) {
            final candMsg = {
              'type': 'CANDIDATE',
              'from': localDevice.id,
              'candidate': candidate.candidate,
              'sdpMid': candidate.sdpMid,
              'sdpMLineIndex': candidate.sdpMLineIndex,
            };
            if (replyPin != null) {
              _signalingRelay.sendToPin(pin: replyPin, message: candMsg);
            }
            if (senderId != null) {
              _signalingRelay.sendToDevice(
                targetDeviceId: senderId,
                message: candMsg,
              );
            }
          },
        );
        final offerDesc = RTCSessionDescription(sdp, 'offer');
        final answerDesc = await _webRtcService.createAnswer(offerDesc);
        final ansMsg = {
          'type': 'ANSWER',
          'from': localDevice.id,
          'sdp': answerDesc.sdp,
        };
        if (replyPin != null) {
          await _signalingRelay.sendToPin(pin: replyPin, message: ansMsg);
        }
        if (senderId != null) {
          await _signalingRelay.sendToDevice(
            targetDeviceId: senderId,
            message: ansMsg,
          );
        }
      }
    } else if (type == 'ANSWER') {
      final sdp = msg['sdp'] as String?;
      if (sdp != null) {
        final answerDesc = RTCSessionDescription(sdp, 'answer');
        await _webRtcService.setRemoteAnswer(answerDesc);
      }
    } else if (type == 'CANDIDATE') {
      final candidateStr = msg['candidate'] as String?;
      final sdpMid = msg['sdpMid'] as String?;
      final sdpMLineIndex = msg['sdpMLineIndex'] as int?;
      if (candidateStr != null) {
        final candidate = RTCIceCandidate(candidateStr, sdpMid, sdpMLineIndex);
        await _webRtcService.addCandidate(candidate);
      }
    } else if (type == 'PAIR_PAYLOAD') {
      final payloadMap = msg['payload'] as Map<String, dynamic>?;
      if (payloadMap != null && onPairHandshake != null) {
        try {
          final payload = PairingPayload.fromJson(payloadMap);
          final accepted = await onPairHandshake!(payload);
          // If accepted and we have a reciprocal payload provider, reply with our identity!
          if (accepted && reciprocalPayloadProvider != null) {
            final myPayload = await reciprocalPayloadProvider!();
            final reciprocalMsg = {
              'type': 'PAIR_PAYLOAD',
              'from': localDevice.id,
              'payload': myPayload.toJson(),
            };
            if (replyPin != null) {
              await _signalingRelay.sendToPin(pin: replyPin, message: reciprocalMsg);
            }
            if (senderId != null) {
              await _signalingRelay.sendToDevice(targetDeviceId: senderId, message: reciprocalMsg);
            }
          }
        } catch (e) {
          debugPrint('[SmartRouter] Error handling PAIR_PAYLOAD: $e');
        }
      }
    } else if (type == 'RELAY_FILE_OFFER') {
      final fileUrl = msg['url'] as String?;
      final fileName = msg['fileName'] as String? ?? 'received_file';
      final fileSize = msg['fileSize'] as int? ?? 0;
      final sessionId = msg['sessionId'] as String? ?? 'relay_${DateTime.now().millisecondsSinceEpoch}';
      if (fileUrl != null && fileUrl.isNotEmpty) {
        String targetDir = '';
        if (getDownloadDirectory != null) {
          targetDir = await getDownloadDirectory!();
        }
        if (targetDir.isEmpty) {
          targetDir = Directory.current.path;
        }
        final dir = Directory(targetDir);
        if (!dir.existsSync()) dir.createSync(recursive: true);

        var targetFile = File('${dir.path}${Platform.pathSeparator}$fileName');
        if (targetFile.existsSync()) {
          final dotIndex = fileName.lastIndexOf('.');
          final namePart = dotIndex != -1 ? fileName.substring(0, dotIndex) : fileName;
          final extPart = dotIndex != -1 ? fileName.substring(dotIndex) : '';
          int counter = 1;
          while (targetFile.existsSync()) {
            targetFile = File('${dir.path}${Platform.pathSeparator}$namePart ($counter)$extPart');
            counter++;
          }
        }

        final success = await _signalingRelay.downloadFileAttachment(
          url: fileUrl,
          targetFilePath: targetFile.path,
          onProgress: (received, total) {
            onFileProgress?.call(sessionId, fileName, received, total > 0 ? total : fileSize);
          },
        );

        if (success) {
          final actualBytes = targetFile.existsSync() ? targetFile.lengthSync() : fileSize;
          onFileCompleted?.call(sessionId, fileName, targetFile.path, actualBytes);
        }
      }
    }
  }

  /// Connect to a remote peer via WebRTC using deviceId signaling
  Future<bool> connectWebRtc(String targetDeviceId) async {
    if (_webRtcService.isConnected) return true;

    final completer = Completer<bool>();
    StreamSubscription? sub;

    sub = _webRtcService.connectionStateStream.listen((state) {
      if (state == WebRtcConnectionState.connected) {
        if (!completer.isCompleted) completer.complete(true);
      } else if (state == WebRtcConnectionState.failed) {
        if (!completer.isCompleted) completer.complete(false);
      }
    });

    try {
      await _webRtcService.initializePeerConnection(
        onIceCandidate: (candidate) {
          _signalingRelay.sendToDevice(
            targetDeviceId: targetDeviceId,
            message: {
              'type': 'CANDIDATE',
              'from': localDevice.id,
              'candidate': candidate.candidate,
              'sdpMid': candidate.sdpMid,
              'sdpMLineIndex': candidate.sdpMLineIndex,
            },
          );
        },
      );

      final offer = await _webRtcService.createOffer();
      await _signalingRelay.sendToDevice(
        targetDeviceId: targetDeviceId,
        message: {
          'type': 'OFFER',
          'from': localDevice.id,
          'alias': localDevice.alias,
          'sdp': offer.sdp,
        },
      );

      final connected = await completer.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () => false,
      );
      sub.cancel();
      return connected;
    } catch (e) {
      debugPrint('[SmartRouter] connectWebRtc error: $e');
      sub.cancel();
      return false;
    }
  }

  /// Connect to a remote peer via WebRTC using a 6-digit PIN
  Future<bool> connectWebRtcByPin(String pin) async {
    final cleanPin = pin.replaceAll(RegExp(r'\s+|-'), '');
    if (_webRtcService.isConnected) return true;

    final completer = Completer<bool>();
    StreamSubscription? sub;

    sub = _webRtcService.connectionStateStream.listen((state) {
      if (state == WebRtcConnectionState.connected) {
        if (!completer.isCompleted) completer.complete(true);
      } else if (state == WebRtcConnectionState.failed) {
        if (!completer.isCompleted) completer.complete(false);
      }
    });

    try {
      _signalingRelay.listenToPin(
        pin: cleanPin,
        onMessage: (msg) async {
          if (msg['from'] == localDevice.id) return;
          await _handleIncomingSignal(msg, replyPin: cleanPin);
        },
      );

      await _webRtcService.initializePeerConnection(
        onIceCandidate: (candidate) {
          _signalingRelay.sendToPin(
            pin: cleanPin,
            message: {
              'type': 'CANDIDATE',
              'from': localDevice.id,
              'candidate': candidate.candidate,
              'sdpMid': candidate.sdpMid,
              'sdpMLineIndex': candidate.sdpMLineIndex,
            },
          );
        },
      );

      final offer = await _webRtcService.createOffer();
      await _signalingRelay.sendToPin(
        pin: cleanPin,
        message: {
          'type': 'OFFER',
          'from': localDevice.id,
          'alias': localDevice.alias,
          'sdp': offer.sdp,
        },
      );

      final connected = await completer.future.timeout(
        const Duration(seconds: 14),
        onTimeout: () => false,
      );
      sub.cancel();
      return connected;
    } catch (e) {
      debugPrint('[SmartRouter] connectWebRtcByPin error: $e');
      sub.cancel();
      return false;
    }
  }

  /// Probe a specific IP address directly across subnets/routers
  Future<Device?> probeAndConnectIp(String ip, [int port = LocalHttpServer.defaultPort]) async {
    final client = _lanClient;
    if (kIsWeb || client == null) return null;

    final device = await client.probeDevice(ip, port);
    if (device != null) {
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

  /// Stream a file to a recipient: automatically selects fast LAN or WebRTC WAN
  Future<bool> streamFileToDevice({
    required Device targetDevice,
    required SharedFileMetadata file,
    required String sessionId,
    required Function(int sentBytes) onProgress,
  }) async {
    if (file.localPath == null) return false;
    final fileObj = File(file.localPath!);
    if (!fileObj.existsSync()) return false;

    // 1. Try High-Speed Direct LAN first (if target has local IPs)
    final client = _lanClient;
    if (!kIsWeb && client != null && targetDevice.lanIps.isNotEmpty && targetDevice.listenPort != null) {
      for (final ip in targetDevice.lanIps) {
        try {
          final ok = await client.streamFile(
            targetIp: ip,
            targetPort: targetDevice.listenPort!,
            sessionId: sessionId,
            fileMetadata: file,
            byteStream: fileObj.openRead(),
            onProgress: onProgress,
          );
          if (ok) {
            debugPrint('[SmartRouter] Successfully streamed file over Direct LAN ($ip)');
            return true;
          }
        } catch (_) {}
      }
    }

    // 2. Fall back to WebRTC WAN (Different network / Cellular data)
    debugPrint('[SmartRouter] LAN route unreachable. Connecting via WebRTC Signaling Relay...');
    try {
      final connected = await connectWebRtc(targetDevice.id);
      if (connected) {
        debugPrint('[SmartRouter] WebRTC connected! Streaming file over WebRTC WAN...');
        final ok = await _webRtcService.streamFile(
          file: fileObj,
          sessionId: sessionId,
          metadata: file,
          onProgress: onProgress,
        );
        if (ok) return true;
      }
    } catch (_) {}

    // 3. Fall back to Encrypted Cloud Relay (Bypasses strict carrier CGNAT)
    debugPrint('[SmartRouter] WebRTC unreachable. Falling back to Encrypted Cloud Relay for ${targetDevice.alias}...');
    final topic = '${SignalingRelayService.topicPrefix}_node_${targetDevice.id}';
    final fileUrl = await _signalingRelay.uploadFileAttachment(
      topic: topic,
      file: fileObj,
      fileName: file.name,
      onProgress: (sent, total) => onProgress(sent),
    );
    if (fileUrl != null) {
      await _signalingRelay.sendSignal(
        topic: topic,
        message: {
          'type': 'RELAY_FILE_OFFER',
          'from': localDevice.id,
          'url': fileUrl,
          'fileName': file.name,
          'fileSize': await fileObj.length(),
          'sessionId': sessionId,
        },
      );
      return true;
    }
    return false;
  }

  /// Broadcast signed pairing payload to a 6-digit PIN topic over the internet
  Future<bool> sendPairingPayloadToPin({
    required String pin,
    required PairingPayload payload,
  }) async {
    final cleanPin = pin.replaceAll(RegExp(r'\s+|-'), '');
    return await _signalingRelay.sendToPin(
      pin: cleanPin,
      message: {
        'type': 'PAIR_PAYLOAD',
        'from': localDevice.id,
        'payload': payload.toJson(),
      },
    );
  }

  /// Stream a file directly to a recipient using a 6-digit PIN across the internet
  Future<bool> streamFileToPin({
    required String pin,
    required SharedFileMetadata file,
    required String sessionId,
    required Function(int sentBytes) onProgress,
  }) async {
    if (file.localPath == null) return false;
    final fileObj = File(file.localPath!);
    if (!fileObj.existsSync()) return false;

    final cleanPin = pin.replaceAll(RegExp(r'\s+|-'), '');

    // 1. Try high-speed WebRTC DataChannel first
    try {
      final connected = await connectWebRtcByPin(cleanPin);
      if (connected) {
        debugPrint('[SmartRouter] WebRTC connected! Streaming file over WebRTC...');
        final ok = await _webRtcService.streamFile(
          file: fileObj,
          sessionId: sessionId,
          metadata: file,
          onProgress: onProgress,
        );
        if (ok) return true;
      }
    } catch (e) {
      debugPrint('[SmartRouter] WebRTC PIN attempt failed: $e');
    }

    // 2. Fall back to Encrypted Cloud Relay (Bypasses carrier CGNAT/firewalls)
    debugPrint('[SmartRouter] WebRTC unreachable. Streaming file via Encrypted Cloud Relay for PIN $cleanPin...');
    final topic = '${SignalingRelayService.topicPrefix}_pin_$cleanPin';
    final fileUrl = await _signalingRelay.uploadFileAttachment(
      topic: topic,
      file: fileObj,
      fileName: file.name,
      onProgress: (sent, total) => onProgress(sent),
    );
    if (fileUrl != null) {
      await _signalingRelay.sendSignal(
        topic: topic,
        message: {
          'type': 'RELAY_FILE_OFFER',
          'from': localDevice.id,
          'url': fileUrl,
          'fileName': file.name,
          'fileSize': await fileObj.length(),
          'sessionId': sessionId,
        },
      );
      return true;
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
    final client = _lanClient;
    if (!kIsWeb && client != null && targetDevice.lanIps.isNotEmpty && targetDevice.listenPort != null) {
      for (final ip in targetDevice.lanIps) {
        try {
          final success = await client.sendText(
            targetIp: ip,
            targetPort: targetDevice.listenPort!,
            senderAlias: localDevice.alias,
            text: text,
          );
          if (success) {
            return TransferRoute.lanDirect;
          }
        } catch (_) {}
      }
    }

    // WebRTC WAN fallback
    if (!_webRtcService.isConnected) {
      await connectWebRtc(targetDevice.id);
    }
    await _webRtcService.sendText(text);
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
    _signalingRelay.dispose();
    _webRtcService.dispose();
    _activeSessionsController.close();
  }
}
