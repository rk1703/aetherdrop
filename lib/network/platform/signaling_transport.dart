import 'dart:typed_data';

import 'signaling_transport_io.dart'
    if (dart.library.js_interop) 'signaling_transport_web.dart';

abstract class SignalingTransport {
  Future<bool> postJson(String url, Map<String, dynamic> message);

  Future<String?> putStream({
    required String url,
    required Stream<List<int>> byteStream,
    required int totalBytes,
    required String fileName,
    Function(int sentBytes, int totalBytes)? onProgress,
  });

  Future<String?> putBytes({
    required String url,
    required Uint8List bytes,
    required String fileName,
    Function(int sentBytes, int totalBytes)? onProgress,
  });

  Future<bool> downloadToFile({
    required String url,
    required String targetFilePath,
    Function(int receivedBytes, int totalBytes)? onProgress,
  });

  void startTopicListener({
    required String slotKey,
    required String sseUrl,
    required String ndjsonUrl,
    required void Function(String jsonLine) onJsonMessage,
    required bool Function() shouldContinue,
  });

  void stopTopicListener(String slotKey);

  void dispose();
}

SignalingTransport createSignalingTransport() => createPlatformSignalingTransport();
