import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import '../core/protocol/packet.dart';
import '../core/models/file_metadata.dart';

enum WebRtcConnectionState {
  disconnected,
  connecting,
  connected,
  failed,
}

class WebRtcService {
  RTCPeerConnection? _peerConnection;
  RTCDataChannel? _dataChannel;

  final _connectionStateController = StreamController<WebRtcConnectionState>.broadcast();
  Stream<WebRtcConnectionState> get connectionStateStream => _connectionStateController.stream;

  final _receivedTextController = StreamController<String>.broadcast();
  Stream<String> get receivedTextStream => _receivedTextController.stream;

  final _fileChunkController = StreamController<ParsedFileChunk>.broadcast();
  Stream<ParsedFileChunk> get fileChunkStream => _fileChunkController.stream;

  final _transferOfferController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get transferOfferStream => _transferOfferController.stream;

  // Free Google STUN Servers
  static final Map<String, dynamic> iceConfiguration = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
      {'urls': 'stun:stun2.l.google.com:19302'},
    ],
    'sdpSemantics': 'unified-plan',
  };

  Future<void> initializePeerConnection({
    required Function(RTCSessionDescription description) onLocalDescription,
    required Function(RTCIceCandidate candidate) onIceCandidate,
  }) async {
    _peerConnection = await createPeerConnection(iceConfiguration);

    _peerConnection!.onIceCandidate = (candidate) {
      if (candidate.candidate != null) {
        onIceCandidate(candidate);
      }
    };

    _peerConnection!.onConnectionState = (state) {
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
          _connectionStateController.add(WebRtcConnectionState.connecting);
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _connectionStateController.add(WebRtcConnectionState.connected);
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          _connectionStateController.add(WebRtcConnectionState.failed);
          break;
        default:
          break;
      }
    };

    // If we are receiver, listen for incoming DataChannel
    _peerConnection!.onDataChannel = (channel) {
      _dataChannel = channel;
      _setupDataChannelListeners();
    };
  }

  /// Sender creates an SDP offer
  Future<RTCSessionDescription> createOffer() async {
    // Create Data Channel with ordered delivery
    final dcInit = RTCDataChannelInit()
      ..ordered = true
      ..maxRetransmits = 30;

    _dataChannel = await _peerConnection!.createDataChannel('aetherdrop-data', dcInit);
    _setupDataChannelListeners();

    final offer = await _peerConnection!.createOffer();
    await _peerConnection!.setLocalDescription(offer);
    return offer;
  }

  /// Receiver creates an SDP answer from sender's offer
  Future<RTCSessionDescription> createAnswer(RTCSessionDescription offer) async {
    await _peerConnection!.setRemoteDescription(offer);
    final answer = await _peerConnection!.createAnswer();
    await _peerConnection!.setLocalDescription(answer);
    return answer;
  }

  /// Set remote answer (for Sender)
  Future<void> setRemoteAnswer(RTCSessionDescription answer) async {
    await _peerConnection!.setRemoteDescription(answer);
  }

  /// Add incoming ICE candidate
  Future<void> addCandidate(RTCIceCandidate candidate) async {
    await _peerConnection?.addCandidate(candidate);
  }

  void _setupDataChannelListeners() {
    if (_dataChannel == null) return;

    _dataChannel!.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelOpen) {
        _connectionStateController.add(WebRtcConnectionState.connected);
      } else if (state == RTCDataChannelState.RTCDataChannelClosed) {
        _connectionStateController.add(WebRtcConnectionState.disconnected);
      }
    };

    _dataChannel!.onMessage = (RTCDataChannelMessage message) {
      if (message.isBinary) {
        final parsedChunk = AetherPacket.parseFileChunkFrame(message.binary);
        if (parsedChunk != null) {
          _fileChunkController.add(parsedChunk);
        }
      } else {
        try {
          final jsonMsg = jsonDecode(message.text) as Map<String, dynamic>;
          if (jsonMsg['type'] == 'TRANSFER_OFFER') {
            _transferOfferController.add(jsonMsg);
          } else if (jsonMsg['type'] == 'TEXT_SHARE') {
            _receivedTextController.add(jsonMsg['text'] as String? ?? '');
          }
        } catch (_) {
          // Plain text fallback
          _receivedTextController.add(message.text);
        }
      }
    };
  }

  /// Send text or link instantly
  Future<void> sendText(String text) async {
    if (_dataChannel == null || _dataChannel!.state != RTCDataChannelState.RTCDataChannelOpen) {
      throw Exception('DataChannel is not open');
    }
    final payload = jsonEncode({
      'type': 'TEXT_SHARE',
      'text': text,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
    await _dataChannel!.send(RTCDataChannelMessage(payload));
  }

  /// Send transfer offer metadata
  Future<void> sendTransferOffer({
    required String sessionId,
    required List<SharedFileMetadata> files,
  }) async {
    if (_dataChannel == null) throw Exception('DataChannel not initialized');

    final payload = jsonEncode({
      'type': 'TRANSFER_OFFER',
      'sessionId': sessionId,
      'files': files.map((f) => f.toJson()).toList(),
      'totalBytes': files.fold<int>(0, (sum, f) => sum + f.size),
    });

    await _dataChannel!.send(RTCDataChannelMessage(payload));
  }

  /// Send a raw binary file chunk with backpressure awareness
  Future<void> sendBinaryChunk(Uint8List frame) async {
    if (_dataChannel == null) return;

    // Backpressure check: if buffer exceeds 8MB, pause briefly
    while ((_dataChannel!.bufferedAmount ?? 0) > 8 * 1024 * 1024) {
      await Future.delayed(const Duration(milliseconds: 20));
    }

    await _dataChannel!.send(RTCDataChannelMessage.fromBinary(frame));
  }

  void dispose() {
    _dataChannel?.close();
    _peerConnection?.close();
    _connectionStateController.close();
    _receivedTextController.close();
    _fileChunkController.close();
    _transferOfferController.close();
  }
}
