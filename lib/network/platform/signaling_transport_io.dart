import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'signaling_transport.dart';

class _IoListenerSlot {
  bool cancelled = false;
  HttpClientRequest? activeRequest;
}

class IoSignalingTransport implements SignalingTransport {
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10);

  bool _isDisposed = false;
  final Map<String, _IoListenerSlot> _slots = {};

  @override
  Future<bool> postJson(String url, Map<String, dynamic> message) async {
    try {
      final uri = Uri.parse(url);
      final request = await _client.postUrl(uri);
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(jsonEncode(message)));
      final response = await request.close().timeout(const Duration(seconds: 8));
      await response.drain();
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('[SignalingRelay] Error sending signal to $url: $e');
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
    try {
      final uri = Uri.parse(url);
      final request = await _client.putUrl(uri);
      request.headers.set('Filename', fileName);
      request.contentLength = totalBytes;

      int sent = 0;
      await for (final chunk in byteStream) {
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
      debugPrint('[SignalingRelay] putStream error to $url: $e');
      return null;
    }
  }

  @override
  Future<String?> putBytes({
    required String url,
    required Uint8List bytes,
    required String fileName,
    Function(int sentBytes, int totalBytes)? onProgress,
  }) {
    return putStream(
      url: url,
      byteStream: Stream<List<int>>.value(bytes),
      totalBytes: bytes.length,
      fileName: fileName,
      onProgress: onProgress,
    );
  }

  @override
  Future<bool> downloadToFile({
    required String url,
    required String targetFilePath,
    Function(int receivedBytes, int totalBytes)? onProgress,
  }) async {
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
      debugPrint('[SignalingRelay] downloadToFile error: $e');
      return false;
    }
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
    if (_isDisposed) return;

    final slot = _IoListenerSlot();
    _slots[slotKey] = slot;

    unawaited(_runListenerLoop(
      slot: slot,
      ndjsonUrl: ndjsonUrl,
      onJsonMessage: onJsonMessage,
      shouldContinue: shouldContinue,
    ));
  }

  Future<void> _runListenerLoop({
    required _IoListenerSlot slot,
    required String ndjsonUrl,
    required void Function(String jsonLine) onJsonMessage,
    required bool Function() shouldContinue,
  }) async {
    while (!_isDisposed && !slot.cancelled && shouldContinue()) {
      try {
        final uri = Uri.parse(ndjsonUrl);
        final request = await _client.getUrl(uri);
        request.headers.set(HttpHeaders.acceptHeader, 'application/x-ndjson');
        slot.activeRequest = request;

        final response = await request.close();
        if (response.statusCode != 200) {
          await response.drain();
          await Future.delayed(const Duration(seconds: 3));
          continue;
        }

        final lines = response
            .transform(utf8.decoder)
            .transform(const LineSplitter());

        await for (final line in lines) {
          if (_isDisposed || slot.cancelled || !shouldContinue()) break;
          if (line.trim().isNotEmpty) {
            onJsonMessage(line);
          }
        }
      } catch (e) {
        if (_isDisposed || slot.cancelled || !shouldContinue()) break;
        await Future.delayed(const Duration(seconds: 2));
      }
    }
  }

  @override
  void stopTopicListener(String slotKey) {
    final slot = _slots.remove(slotKey);
    if (slot != null) {
      slot.cancelled = true;
      try {
        slot.activeRequest?.abort();
      } catch (_) {}
      slot.activeRequest = null;
    }
  }

  @override
  void dispose() {
    _isDisposed = true;
    for (final key in _slots.keys.toList()) {
      stopTopicListener(key);
    }
    _client.close(force: true);
  }
}

SignalingTransport createPlatformSignalingTransport() => IoSignalingTransport();
