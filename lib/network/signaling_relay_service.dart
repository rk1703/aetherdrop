import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';

typedef SignalMessageCallback = void Function(Map<String, dynamic> message);

class SignalingRelayService {
  static const String serverHost = 'https://ntfy.sh';
  static const String topicPrefix = 'aether_v1';

  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10);

  bool _isDisposed = false;
  HttpClientRequest? _deviceListenerRequest;
  HttpClientRequest? _pinListenerRequest;

  SignalMessageCallback? _onDeviceMessage;
  SignalMessageCallback? _onPinMessage;

  String? _currentDeviceId;
  String? get currentDeviceId => _currentDeviceId;
  String? _currentPin;
  final Set<String> _processedMessageIds = {};

  /// Start listening for signals directed to this device's ID
  void startListening({
    required String deviceId,
    required SignalMessageCallback onMessage,
  }) {
    _currentDeviceId = deviceId;
    _onDeviceMessage = onMessage;
    _listenToTopic(
      topic: '${topicPrefix}_node_$deviceId',
      isDeviceListener: true,
    );
  }

  /// Listen to temporary 6-digit PIN topic for ad-hoc internet transfers
  void listenToPin({
    required String pin,
    required SignalMessageCallback onMessage,
  }) {
    final cleanPin = pin.replaceAll(RegExp(r'\s+|-'), '');
    _currentPin = cleanPin;
    _onPinMessage = onMessage;
    _listenToTopic(
      topic: '${topicPrefix}_pin_$cleanPin',
      isDeviceListener: false,
    );
  }

  void stopListeningToPin() {
    _currentPin = null;
    _onPinMessage = null;
    try {
      _pinListenerRequest?.abort();
    } catch (_) {}
    _pinListenerRequest = null;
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
    if (kIsWeb) return false;
    try {
      final uri = Uri.parse('$serverHost/$topic');
      final request = await _client.postUrl(uri);
      request.headers.contentType = ContentType.json;
      final jsonBody = jsonEncode(message);
      request.add(utf8.encode(jsonBody));
      final response = await request.close().timeout(const Duration(seconds: 8));
      await response.drain();
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('[SignalingRelay] Error sending signal to $topic: $e');
      return false;
    }
  }

  /// Upload a file attachment to a topic and return the downloadable attachment URL
  Future<String?> uploadFileAttachment({
    required String topic,
    required File file,
    required String fileName,
    Function(int sentBytes, int totalBytes)? onProgress,
  }) async {
    if (kIsWeb) return null;
    try {
      final uri = Uri.parse('$serverHost/$topic');
      final request = await _client.putUrl(uri);
      request.headers.set('Filename', fileName);

      final totalBytes = await file.length();
      request.contentLength = totalBytes;

      final stream = file.openRead();
      int sent = 0;
      await for (final chunk in stream) {
        request.add(chunk);
        sent += chunk.length;
        onProgress?.call(sent, totalBytes);
      }

      final response = await request.close().timeout(const Duration(minutes: 5));
      if (response.statusCode != 200) {
        await response.drain();
        return null;
      }

      final responseBody = await response.transform(utf8.decoder).join();
      final parsed = jsonDecode(responseBody) as Map<String, dynamic>;
      final att = parsed['attachment'] as Map<String, dynamic>?;
      return att?['url'] as String?;
    } catch (e) {
      debugPrint('[SignalingRelay] uploadFileAttachment error to $topic: $e');
      return null;
    }
  }

  /// Download a file attachment from the relay directly to disk
  Future<bool> downloadFileAttachment({
    required String url,
    required String targetFilePath,
    Function(int receivedBytes, int totalBytes)? onProgress,
  }) async {
    if (kIsWeb) return false;
    try {
      final uri = Uri.parse(url);
      final request = await _client.getUrl(uri);
      final response = await request.close().timeout(const Duration(minutes: 5));
      if (response.statusCode != 200) return false;

      final totalBytes = response.contentLength;
      final file = File(targetFilePath);
      final sink = file.openWrite();
      int received = 0;

      await for (final chunk in response) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, totalBytes > 0 ? totalBytes : received);
      }

      await sink.flush();
      await sink.close();
      return true;
    } catch (e) {
      debugPrint('[SignalingRelay] downloadFileAttachment error: $e');
      return false;
    }
  }

  void _listenToTopic({
    required String topic,
    required bool isDeviceListener,
  }) async {
    if (kIsWeb || _isDisposed) return;

    while (!_isDisposed) {
      if (!isDeviceListener && _currentPin == null) break;

      try {
        // Query recent messages (?since=30s) to eliminate connection race conditions
        final uri = Uri.parse('$serverHost/$topic/json?since=30s');
        final request = await _client.getUrl(uri);
        request.headers.set(HttpHeaders.acceptHeader, 'application/x-ndjson');

        if (isDeviceListener) {
          _deviceListenerRequest = request;
        } else {
          _pinListenerRequest = request;
        }

        final response = await request.close();
        if (response.statusCode != 200) {
          await Future.delayed(const Duration(seconds: 3));
          continue;
        }

        final lines = response
            .transform(utf8.decoder)
            .transform(const LineSplitter());

        await for (final line in lines) {
          if (_isDisposed) break;
          if (!isDeviceListener && _currentPin == null) break;
          if (line.trim().isEmpty) continue;

          try {
            final parsed = jsonDecode(line) as Map<String, dynamic>;
            if (parsed['event'] == 'message' && parsed['message'] != null) {
              final msgId = parsed['id'] as String?;
              if (msgId != null) {
                if (_processedMessageIds.contains(msgId)) continue;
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
                if (isDeviceListener) {
                  _onDeviceMessage?.call(signalMsg);
                } else {
                  _onPinMessage?.call(signalMsg);
                }
              }
            }
          } catch (e) {
            debugPrint('[SignalingRelay] Parsing error: $e');
          }
        }
      } catch (e) {
        if (_isDisposed) break;
        // Reconnection backoff
        await Future.delayed(const Duration(seconds: 2));
      }
    }
  }

  void dispose() {
    _isDisposed = true;
    _onDeviceMessage = null;
    _onPinMessage = null;
    try {
      _deviceListenerRequest?.abort();
      _pinListenerRequest?.abort();
    } catch (_) {}
    _client.close(force: true);
  }
}
