import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'platform/signaling_transport.dart';

typedef SignalMessageCallback = void Function(Map<String, dynamic> message);

class SignalingRelayService {
  static const String serverHost = 'https://ntfy.sh';
  static const String topicPrefix = 'aether_v1';

  static const String _slotDevice = 'device';
  static const String _slotReceivePin = 'receive_pin';
  static const String _slotSendPin = 'send_pin';

  final SignalingTransport _transport = createSignalingTransport();

  bool _isDisposed = false;
  SignalMessageCallback? _onDeviceMessage;
  SignalMessageCallback? _onReceivePinMessage;
  SignalMessageCallback? _onSendPinMessage;

  String? _currentDeviceId;
  String? get currentDeviceId => _currentDeviceId;
  String? _currentReceivePin;
  String? _currentSendPin;
  final Set<String> _processedMessageIds = {};

  /// Start listening for signals directed to this device's ID
  void startListening({
    required String deviceId,
    required SignalMessageCallback onMessage,
  }) {
    _currentDeviceId = deviceId;
    _onDeviceMessage = onMessage;
    _listenToTopic(
      slotKey: _slotDevice,
      topic: '${topicPrefix}_node_$deviceId',
      onDecoded: (msg) => _onDeviceMessage?.call(msg),
      shouldContinue: () => !_isDisposed && _currentDeviceId == deviceId,
    );
  }

  /// Listen to temporary 6-digit PIN topic for ad-hoc incoming transfers
  void listenToPin({
    required String pin,
    required SignalMessageCallback onMessage,
  }) {
    final cleanPin = pin.replaceAll(RegExp(r'\s+|-'), '');
    _currentReceivePin = cleanPin;
    _onReceivePinMessage = onMessage;
    _listenToTopic(
      slotKey: _slotReceivePin,
      topic: '${topicPrefix}_pin_$cleanPin',
      onDecoded: (msg) => _onReceivePinMessage?.call(msg),
      shouldContinue: () => !_isDisposed && _currentReceivePin == cleanPin,
    );
  }

  void stopListeningToPin() {
    _currentReceivePin = null;
    _onReceivePinMessage = null;
    _transport.stopTopicListener(_slotReceivePin);
  }

  /// Listen to a remote peer's 6-digit PIN topic while initiating a transfer or pairing,
  /// without disturbing this device's own incoming Receive PIN listener.
  void listenToSendPin({
    required String pin,
    required SignalMessageCallback onMessage,
  }) {
    final cleanPin = pin.replaceAll(RegExp(r'\s+|-'), '');
    _currentSendPin = cleanPin;
    _onSendPinMessage = onMessage;
    _listenToTopic(
      slotKey: _slotSendPin,
      topic: '${topicPrefix}_pin_$cleanPin',
      onDecoded: (msg) => _onSendPinMessage?.call(msg),
      shouldContinue: () => !_isDisposed && _currentSendPin == cleanPin,
    );
  }

  void stopListeningToSendPin() {
    _currentSendPin = null;
    _onSendPinMessage = null;
    _transport.stopTopicListener(_slotSendPin);
  }

  /// Send a signal payload to a remote device by deviceId
  Future<bool> sendToDevice({
    required String targetDeviceId,
    required Map<String, dynamic> message,
  }) async {
    final topic = '${topicPrefix}_node_$targetDeviceId';
    return await sendSignal(topic: topic, message: message);
  }

  /// Send a signal payload to a remote peer using their 6-digit PIN
  Future<bool> sendToPin({
    required String pin,
    required Map<String, dynamic> message,
  }) async {
    final cleanPin = pin.replaceAll(RegExp(r'\s+|-'), '');
    final topic = '${topicPrefix}_pin_$cleanPin';
    return await sendSignal(topic: topic, message: message);
  }

  /// Publish a signal payload to a specific topic
  Future<bool> sendSignal({
    required String topic,
    required Map<String, dynamic> message,
  }) async {
    final uri = '$serverHost/$topic';
    return await _transport.postJson(uri, message);
  }

  /// Upload raw bytes to a topic and return the downloadable attachment URL (works on Web & Native)
  Future<String?> uploadFileBytes({
    required String topic,
    required Uint8List bytes,
    required String fileName,
    Function(int sentBytes, int totalBytes)? onProgress,
  }) async {
    return await _transport.putBytes(
      url: '$serverHost/$topic',
      bytes: bytes,
      fileName: fileName,
      onProgress: onProgress,
    );
  }

  /// Upload a file stream to a topic and return the downloadable attachment URL (Native)
  Future<String?> uploadFileStream({
    required String topic,
    required Stream<List<int>> byteStream,
    required int totalBytes,
    required String fileName,
    Function(int sentBytes, int totalBytes)? onProgress,
  }) async {
    return await _transport.putStream(
      url: '$serverHost/$topic',
      byteStream: byteStream,
      totalBytes: totalBytes,
      fileName: fileName,
      onProgress: onProgress,
    );
  }

  /// Download a file attachment from the relay directly to disk (Native)
  Future<bool> downloadFileAttachment({
    required String url,
    required String targetFilePath,
    Function(int receivedBytes, int totalBytes)? onProgress,
  }) async {
    return await _transport.downloadToFile(
      url: url,
      targetFilePath: targetFilePath,
      onProgress: onProgress,
    );
  }

  void _listenToTopic({
    required String slotKey,
    required String topic,
    required SignalMessageCallback onDecoded,
    required bool Function() shouldContinue,
  }) {
    if (_isDisposed) return;

    final ndjsonUrl = '$serverHost/$topic/json?since=30s';
    final sseUrl = '$serverHost/$topic/sse?since=30s';

    _transport.startTopicListener(
      slotKey: slotKey,
      sseUrl: sseUrl,
      ndjsonUrl: ndjsonUrl,
      shouldContinue: shouldContinue,
      onJsonMessage: (line) {
        try {
          final parsed = jsonDecode(line) as Map<String, dynamic>;
          if (parsed['event'] == 'message' && parsed['message'] != null) {
            final msgId = parsed['id'] as String?;
            if (msgId != null) {
              if (_processedMessageIds.contains(msgId)) return;
              _processedMessageIds.add(msgId);
              if (_processedMessageIds.length > 500) {
                _processedMessageIds.remove(_processedMessageIds.first);
              }
            }
            final payloadRaw = parsed['message'];
            Map<String, dynamic>? signalMsg;
            if (payloadRaw is Map<String, dynamic>) {
              signalMsg = payloadRaw;
            } else if (payloadRaw is String) {
              final trimmed = payloadRaw.trim();
              if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
                try {
                  signalMsg = jsonDecode(trimmed) as Map<String, dynamic>;
                } catch (_) {}
              }
            }

            if (signalMsg != null) {
              onDecoded(signalMsg);
            }
          }
        } catch (e) {
          debugPrint('[SignalingRelay] Parsing error: $e');
        }
      },
    );
  }

  void dispose() {
    _isDisposed = true;
    _onDeviceMessage = null;
    _onReceivePinMessage = null;
    _onSendPinMessage = null;
    _transport.dispose();
  }
}
