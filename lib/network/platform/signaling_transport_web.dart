import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;
import 'signaling_transport.dart';

class WebSignalingTransport implements SignalingTransport {
  bool _isDisposed = false;
  final Map<String, web.EventSource> _eventSources = {};

  @override
  Future<bool> postJson(String url, Map<String, dynamic> message) async {
    if (_isDisposed) return false;
    try {
      final headers = web.Headers();
      headers.append('Content-Type', 'application/json');
      final init = web.RequestInit(
        method: 'POST',
        headers: headers,
        body: jsonEncode(message).toJS,
      );
      final response = await web.window.fetch(url.toJS, init).toDart.timeout(
            const Duration(seconds: 8),
          );
      return response.ok;
    } catch (e) {
      debugPrint('[SignalingRelayWeb] postJson error to $url: $e');
      return false;
    }
  }

  @override
  Future<String?> putStream({
    required String url,
    required Stream<List<int>> byteStream,
    required int totalBytes,
    required String fileName,
    Function(int sentBytes, int totalBytes)? onProgress,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in byteStream) {
      builder.add(chunk);
    }
    return putBytes(
      url: url,
      bytes: builder.takeBytes(),
      fileName: fileName,
      onProgress: onProgress,
    );
  }

  @override
  Future<String?> putBytes({
    required String url,
    required Uint8List bytes,
    required String fileName,
    Function(int sentBytes, int totalBytes)? onProgress,
  }) async {
    if (_isDisposed) return null;
    try {
      final headers = web.Headers();
      headers.append('Filename', fileName);
      final init = web.RequestInit(
        method: 'PUT',
        headers: headers,
        body: bytes.toJS,
      );
      onProgress?.call((bytes.length * 0.25).round(), bytes.length);
      final response = await web.window.fetch(url.toJS, init).toDart.timeout(
            const Duration(minutes: 5),
          );
      if (!response.ok) return null;

      onProgress?.call(bytes.length, bytes.length);
      final text = (await response.text().toDart).toDart;
      final parsed = jsonDecode(text) as Map<String, dynamic>;
      final att = parsed['attachment'] as Map<String, dynamic>?;
      return att?['url'] as String?;
    } catch (e) {
      debugPrint('[SignalingRelayWeb] putBytes error to $url: $e');
      return null;
    }
  }

  @override
  Future<bool> downloadToFile({
    required String url,
    required String targetFilePath,
    Function(int receivedBytes, int totalBytes)? onProgress,
  }) async {
    // Web uses browser downloads directly via web_download_web.dart
    return false;
  }

  @override
  void startTopicListener({
    required String slotKey,
    required String sseUrl,
    required String ndjsonUrl,
    required void Function(String jsonLine) onJsonMessage,
    required bool Function() shouldContinue,
  }) {
    stopTopicListener(slotKey);
    if (_isDisposed || !shouldContinue()) return;

    try {
      final source = web.EventSource(sseUrl);
      source.onmessage = ((web.MessageEvent event) {
        if (_isDisposed || !shouldContinue()) {
          stopTopicListener(slotKey);
          return;
        }
        final raw = event.data?.dartify()?.toString();
        if (raw != null && raw.trim().isNotEmpty) {
          onJsonMessage(raw);
        }
      }).toJS;
      source.onerror = ((web.Event _) {
        if (_isDisposed || !shouldContinue()) {
          stopTopicListener(slotKey);
        }
      }).toJS;

      _eventSources[slotKey] = source;
    } catch (e) {
      debugPrint('[SignalingRelayWeb] EventSource error for $sseUrl: $e');
    }
  }

  @override
  void stopTopicListener(String slotKey) {
    final source = _eventSources.remove(slotKey);
    if (source != null) {
      try {
        source.close();
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    for (final key in _eventSources.keys.toList()) {
      stopTopicListener(key);
    }
  }
}

SignalingTransport createPlatformSignalingTransport() => WebSignalingTransport();
