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
import 'platform/content_stream.dart';
import 'platform/web_download.dart';
import 'signaling_relay_service.dart';
import 'webrtc_service.dart';

class SmartRouter {
  final Device localDevice;
  late final LocalHttpServer? _localServer;
  late final LanDiscoveryService? _lanDiscovery;
  late final LanClient? _lanClient;
  final WebRtcService _webRtcService = WebRtcService();
  final SignalingRelayService _signalingRelay = SignalingRelayService();

  String? _activeWebRtcTargetKey;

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
    } else {
      _localServer = null;
      _lanDiscovery = null;
      _lanClient = null;
    }

    // Wire WebRTC callbacks on ALL platforms (including Web / PWA)
    _webRtcService.onFileProgress = (
      sessionId,
      fileName,
      receivedBytes,
      totalBytes, {
      int fileIndex = 0,
      int totalFiles = 1,
      int batchOffsetBytes = 0,
      int batchTotalBytes = 0,
    }) {
      onFileProgress?.call(
        sessionId,
        fileName,
        receivedBytes,
        totalBytes,
        fileIndex: fileIndex,
        totalFiles: totalFiles,
        batchOffsetBytes: batchOffsetBytes,
        batchTotalBytes: batchTotalBytes,
      );
    };
    _webRtcService.onFileCompleted = (
      sessionId,
      fileName,
      savedPath,
      totalBytes, {
      int fileIndex = 0,
      int totalFiles = 1,
      int batchOffsetBytes = 0,
      int batchTotalBytes = 0,
    }) {
      onFileCompleted?.call(
        sessionId,
        fileName,
        savedPath,
        totalBytes,
        fileIndex: fileIndex,
        totalFiles: totalFiles,
        batchOffsetBytes: batchOffsetBytes,
        batchTotalBytes: batchTotalBytes,
      );
    };
    _webRtcService.getDownloadDirectory = getDownloadDirectory;
    _webRtcService.receivedTextStream.listen((text) {
      onTextReceived?.call('Remote Peer (WAN)', text);
    });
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

    // Start listening on Signaling Relay for Internet / WebRTC transfers (Native & Web)
    _signalingRelay.startListening(
      deviceId: localDevice.id,
      onMessage: (msg) async {
        await _handleIncomingSignal(msg);
      },
    );
  }

  /// Listen to temporary 6-digit PIN topic on Signaling Relay (for Receiver)
  void listenToPin(String pin) {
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
    final ts = msg['ts'] as int?;
    final isStaleSignal = ts != null && (DateTime.now().millisecondsSinceEpoch - ts).abs() > 45000;

    if (type == 'OFFER') {
      if (isStaleSignal) return;
      final sdp = msg['sdp'] as String?;
      if (sdp != null) {
        _activeWebRtcTargetKey = replyPin != null ? 'pin_$replyPin' : (senderId ?? 'incoming');
        await _webRtcService.initializePeerConnection(
          onIceCandidate: (candidate) {
            final candMsg = {
              'type': 'CANDIDATE',
              'from': localDevice.id,
              'ts': DateTime.now().millisecondsSinceEpoch,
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
          'ts': DateTime.now().millisecondsSinceEpoch,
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
      if (isStaleSignal) return;
      final sdp = msg['sdp'] as String?;
      if (sdp != null) {
        final answerDesc = RTCSessionDescription(sdp, 'answer');
        await _webRtcService.setRemoteAnswer(answerDesc);
      }
    } else if (type == 'CANDIDATE') {
      if (isStaleSignal) return;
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
    } else if (type == 'RELAY_TEXT') {
      if (isStaleSignal) return;
      final text = msg['text'] as String?;
      final senderAlias = msg['alias'] as String? ?? 'Remote Peer (Relay)';
      if (text != null && text.isNotEmpty) {
        onTextReceived?.call(senderAlias, text);
      }
    } else if (type == 'RELAY_FILE_OFFER') {
      if (isStaleSignal) return;
      final fileUrl = msg['url'] as String?;
      final fileName = msg['fileName'] as String? ?? 'received_file';
      final fileSize = msg['fileSize'] as int? ?? 0;
      final sessionId = msg['sessionId'] as String? ?? 'relay_${DateTime.now().millisecondsSinceEpoch}';
      if (fileUrl != null && fileUrl.isNotEmpty) {
        if (kIsWeb) {
          onFileProgress?.call(sessionId, fileName, (fileSize * 0.5).round(), fileSize);
          final savedLabel = await downloadUrlToBrowser(fileUrl, fileName);
          onFileCompleted?.call(
            sessionId,
            fileName,
            savedLabel.isNotEmpty ? savedLabel : 'Browser Downloads',
            fileSize,
          );
          return;
        }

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
    final targetKey = 'dev_$targetDeviceId';
    if (_webRtcService.isConnected && _activeWebRtcTargetKey == targetKey) return true;
    _activeWebRtcTargetKey = targetKey;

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
              'ts': DateTime.now().millisecondsSinceEpoch,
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
          'ts': DateTime.now().millisecondsSinceEpoch,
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
    final targetKey = 'pin_$cleanPin';
    if (_webRtcService.isConnected && _activeWebRtcTargetKey == targetKey) return true;
    _activeWebRtcTargetKey = targetKey;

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
      _signalingRelay.listenToSendPin(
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
              'ts': DateTime.now().millisecondsSinceEpoch,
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
          'ts': DateTime.now().millisecondsSinceEpoch,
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

  /// Stream a file to a recipient: automatically selects fast LAN, WebRTC WAN, or Cloud Relay
  Future<bool> streamFileToDevice({
    required Device targetDevice,
    required SharedFileMetadata file,
    required String sessionId,
    int fileIndex = 0,
    int totalFiles = 1,
    int batchOffsetBytes = 0,
    int batchTotalBytes = 0,
    required Function(int sentBytes) onProgress,
  }) async {
    final hasBytes = file.bytes != null;
    final hasPath = !kIsWeb && file.localPath != null && await canReadFileOrContent(file.localPath!);
    if (!hasBytes && !hasPath) return false;

    final int effectiveSize = hasBytes
        ? file.bytes!.length
        : (file.size > 0 ? file.size : await resolveFileOrContentSize(file.localPath!));

    // 1. Try High-Speed Direct LAN first (Native only)
    final client = _lanClient;
    if (!kIsWeb && client != null && hasPath && targetDevice.lanIps.isNotEmpty && targetDevice.listenPort != null) {
      for (final ip in targetDevice.lanIps) {
        try {
          final ok = await client.streamFile(
            targetIp: ip,
            targetPort: targetDevice.listenPort!,
            sessionId: sessionId,
            fileMetadata: file,
            byteStream: openFileOrContentStream(file.localPath!),
            fileIndex: fileIndex,
            totalFiles: totalFiles,
            batchOffsetBytes: batchOffsetBytes,
            batchTotalBytes: batchTotalBytes,
            onProgress: onProgress,
          );
          if (ok) {
            debugPrint('[SmartRouter] Successfully streamed file over Direct LAN ($ip)');
            return true;
          }
        } catch (_) {}
      }
    }

    // 2. Fall back to WebRTC WAN (works across PC Web, Android PWA, Desktop, Mobile)
    debugPrint('[SmartRouter] Connecting via WebRTC Signaling Relay for ${targetDevice.alias}...');
    try {
      final connected = await connectWebRtc(targetDevice.id);
      if (connected) {
        debugPrint('[SmartRouter] WebRTC connected! Streaming file over WebRTC WAN...');
        final ok = hasBytes
            ? await _webRtcService.streamBytes(
                bytes: file.bytes!,
                sessionId: sessionId,
                metadata: file,
                fileIndex: fileIndex,
                totalFiles: totalFiles,
                batchOffsetBytes: batchOffsetBytes,
                batchTotalBytes: batchTotalBytes,
                onProgress: onProgress,
              )
            : await _webRtcService.streamStream(
                byteStream: openFileOrContentStream(file.localPath!),
                fileSize: effectiveSize,
                sessionId: sessionId,
                metadata: file,
                fileIndex: fileIndex,
                totalFiles: totalFiles,
                batchOffsetBytes: batchOffsetBytes,
                batchTotalBytes: batchTotalBytes,
                onProgress: onProgress,
              );
        if (ok) return true;
      }
    } catch (_) {}

    // 3. Fall back to Encrypted Cloud Relay (Bypasses strict carrier CGNAT)
    debugPrint('[SmartRouter] WebRTC unreachable. Falling back to Cloud Relay for ${targetDevice.alias}...');
    final topic = '${SignalingRelayService.topicPrefix}_node_${targetDevice.id}';
    final fileUrl = hasBytes
        ? await _signalingRelay.uploadFileBytes(
            topic: topic,
            bytes: file.bytes!,
            fileName: file.name,
            onProgress: (sent, total) => onProgress(sent),
          )
        : await _signalingRelay.uploadFileStream(
            topic: topic,
            byteStream: openFileOrContentStream(file.localPath!),
            totalBytes: effectiveSize,
            fileName: file.name,
            onProgress: (sent, total) => onProgress(sent),
          );
    if (fileUrl != null) {
      await _signalingRelay.sendSignal(
        topic: topic,
        message: {
          'type': 'RELAY_FILE_OFFER',
          'from': localDevice.id,
          'ts': DateTime.now().millisecondsSinceEpoch,
          'url': fileUrl,
          'fileName': file.name,
          'fileSize': effectiveSize,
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

  /// Stream a file directly to a recipient using a 6-digit PIN across LAN/Internet (Web & Native)
  Future<bool> streamFileToPin({
    required String pin,
    required SharedFileMetadata file,
    required String sessionId,
    int fileIndex = 0,
    int totalFiles = 1,
    int batchOffsetBytes = 0,
    int batchTotalBytes = 0,
    required Function(int sentBytes) onProgress,
  }) async {
    final hasBytes = file.bytes != null;
    final hasPath = !kIsWeb && file.localPath != null && await canReadFileOrContent(file.localPath!);
    if (!hasBytes && !hasPath) return false;

    final int effectiveSize = hasBytes
        ? file.bytes!.length
        : (file.size > 0 ? file.size : await resolveFileOrContentSize(file.localPath!));
    final cleanPin = pin.replaceAll(RegExp(r'\s+|-'), '');

    // 1. Try high-speed WebRTC DataChannel first (works directly on same Wi-Fi & over internet!)
    try {
      final connected = await connectWebRtcByPin(cleanPin);
      if (connected) {
        debugPrint('[SmartRouter] WebRTC connected! Streaming file over WebRTC...');
        final ok = hasBytes
            ? await _webRtcService.streamBytes(
                bytes: file.bytes!,
                sessionId: sessionId,
                metadata: file,
                fileIndex: fileIndex,
                totalFiles: totalFiles,
                batchOffsetBytes: batchOffsetBytes,
                batchTotalBytes: batchTotalBytes,
                onProgress: onProgress,
              )
            : await _webRtcService.streamStream(
                byteStream: openFileOrContentStream(file.localPath!),
                fileSize: effectiveSize,
                sessionId: sessionId,
                metadata: file,
                fileIndex: fileIndex,
                totalFiles: totalFiles,
                batchOffsetBytes: batchOffsetBytes,
                batchTotalBytes: batchTotalBytes,
                onProgress: onProgress,
              );
        if (ok) return true;
      }
    } catch (e) {
      debugPrint('[SmartRouter] WebRTC PIN attempt failed: $e');
    }

    // 2. Fall back to Cloud Relay (Bypasses carrier CGNAT/firewalls)
    debugPrint('[SmartRouter] WebRTC unreachable. Streaming file via Cloud Relay for PIN $cleanPin...');
    final topic = '${SignalingRelayService.topicPrefix}_pin_$cleanPin';
    final fileUrl = hasBytes
        ? await _signalingRelay.uploadFileBytes(
            topic: topic,
            bytes: file.bytes!,
            fileName: file.name,
            onProgress: (sent, total) => onProgress(sent),
          )
        : await _signalingRelay.uploadFileStream(
            topic: topic,
            byteStream: openFileOrContentStream(file.localPath!),
            totalBytes: effectiveSize,
            fileName: file.name,
            onProgress: (sent, total) => onProgress(sent),
          );
    if (fileUrl != null) {
      await _signalingRelay.sendSignal(
        topic: topic,
        message: {
          'type': 'RELAY_FILE_OFFER',
          'from': localDevice.id,
          'ts': DateTime.now().millisecondsSinceEpoch,
          'url': fileUrl,
          'fileName': file.name,
          'fileSize': effectiveSize,
          'sessionId': sessionId,
        },
      );
      return true;
    }
    return false;
  }

  /// Send text or link to a remote receiver using a 6-digit PIN
  Future<bool> sendTextToPin({
    required String pin,
    required String text,
  }) async {
    final cleanPin = pin.replaceAll(RegExp(r'\s+|-'), '');
    try {
      final connected = await connectWebRtcByPin(cleanPin);
      if (connected) {
        await _webRtcService.sendText(text);
        return true;
      }
    } catch (_) {}

    // Fallback to encrypted signaling relay message if WebRTC ICE fails
    return await _signalingRelay.sendToPin(
      pin: cleanPin,
      message: {
        'type': 'RELAY_TEXT',
        'from': localDevice.id,
        'alias': localDevice.alias,
        'ts': DateTime.now().millisecondsSinceEpoch,
        'text': text,
      },
    );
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

  /// Automatically select best route (LAN direct, WebRTC WAN, or Relay) and beam text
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
    final connected = await connectWebRtc(targetDevice.id);
    if (connected && _webRtcService.isConnected) {
      await _webRtcService.sendText(text);
      return TransferRoute.wanWebRTC;
    }

    // Signaling relay fallback for text when behind strict symmetric NAT
    final relayed = await _signalingRelay.sendToDevice(
      targetDeviceId: targetDevice.id,
      message: {
        'type': 'RELAY_TEXT',
        'from': localDevice.id,
        'alias': localDevice.alias,
        'ts': DateTime.now().millisecondsSinceEpoch,
        'text': text,
      },
    );
    if (relayed) return TransferRoute.wanWebRTC;

    throw Exception('Unable to reach ${targetDevice.alias}');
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
