import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../../core/models/device.dart';
import '../../core/models/file_metadata.dart';
import '../../features/identity/pairing_service.dart';

class LanClient {
  final HttpClient? _httpClient;

  LanClient() : _httpClient = kIsWeb ? null : HttpClient() {
    _httpClient?.connectionTimeout = const Duration(seconds: 3);
  }

  /// Send bidirectional pairing handshake to a remote peer over LAN/HTTP
  Future<bool> sendPairHandshake({
    required String targetIp,
    required int targetPort,
    required PairingPayload payload,
  }) async {
    if (kIsWeb || _httpClient == null) return false;

    try {
      final uri = Uri.parse('http://$targetIp:$targetPort/api/aether/pair-handshake');
      final request = await _httpClient.postUrl(uri);
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(payload.toJson()));

      final response = await request.close().timeout(const Duration(seconds: 4));
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('[LanClient] Pair handshake failed to $targetIp:$targetPort: $e');
      return false;
    }
  }

  /// Ping a potential LAN device IP:port to fetch its metadata
  Future<Device?> probeDevice(String ip, int port) async {
    if (kIsWeb || _httpClient == null) return null;

    try {
      final uri = Uri.parse('http://$ip:$port/api/aether/info');
      final request = await _httpClient.getUrl(uri);
      final response = await request.close().timeout(const Duration(seconds: 2));

      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        return Device.fromJson(json);
      }
    } catch (_) {
      // Unreachable on this IP/port
    }
    return null;
  }

  /// Beam text or link directly over local Wi-Fi
  Future<bool> sendText({
    required String targetIp,
    required int targetPort,
    required String senderAlias,
    required String text,
  }) async {
    if (kIsWeb || _httpClient == null) return false;

    try {
      final uri = Uri.parse('http://$targetIp:$targetPort/api/aether/text');
      final request = await _httpClient.postUrl(uri);
      request.headers.contentType = ContentType.json;

      final payload = jsonEncode({
        'senderAlias': senderAlias,
        'text': text,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      });

      request.write(payload);
      final response = await request.close().timeout(const Duration(seconds: 5));
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('[LanClient] Failed to send text: $e');
      return false;
    }
  }

  /// Send transfer invitation to remote peer
  Future<bool> requestTransfer({
    required String targetIp,
    required int targetPort,
    required String sessionId,
    required Device senderDevice,
    required List<SharedFileMetadata> files,
    String? text,
  }) async {
    if (kIsWeb || _httpClient == null) return false;

    try {
      final uri = Uri.parse('http://$targetIp:$targetPort/api/aether/transfer-request');
      final request = await _httpClient.postUrl(uri);
      request.headers.contentType = ContentType.json;

      final payload = jsonEncode({
        'sessionId': sessionId,
        'sender': senderDevice.toJson(),
        'files': files.map((f) => f.toJson()).toList(),
        'text': text,
      });

      request.write(payload);
      final response = await request.close().timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        return json['status'] == 'ACCEPTED';
      }
    } catch (e) {
      debugPrint('[LanClient] Transfer request failed: $e');
    }
    return false;
  }

  /// Stream a file directly to the recipient over LAN with socket backpressure
  Future<bool> streamFile({
    required String targetIp,
    required int targetPort,
    required String sessionId,
    required SharedFileMetadata fileMetadata,
    required Stream<List<int>> byteStream,
    int fileIndex = 0,
    int totalFiles = 1,
    int batchOffsetBytes = 0,
    int batchTotalBytes = 0,
    Function(int sentBytes)? onProgress,
  }) async {
    if (kIsWeb || _httpClient == null) return false;

    try {
      final uri = Uri.parse('http://$targetIp:$targetPort/api/aether/upload');
      final request = await _httpClient.postUrl(uri);

      request.headers.set('x-session-id', sessionId);
      request.headers.set('x-file-name', Uri.encodeComponent(fileMetadata.name));
      request.headers.set('x-file-size', fileMetadata.size.toString());
      request.headers.set('x-file-index', fileIndex.toString());
      request.headers.set('x-total-files', totalFiles.toString());
      request.headers.set('x-batch-bytes-offset', batchOffsetBytes.toString());
      request.headers.set(
        'x-batch-total-bytes',
        (batchTotalBytes > 0 ? batchTotalBytes : fileMetadata.size).toString(),
      );
      request.headers.contentType = ContentType.binary;
      if (fileMetadata.size > 0) {
        request.contentLength = fileMetadata.size;
      }

      var sentBytes = 0;
      var unflushedBytes = 0;
      await for (final chunk in byteStream) {
        request.add(chunk);
        sentBytes += chunk.length;
        unflushedBytes += chunk.length;
        // Flush every 1 MB so RAM stays low for multi-GB files and speed/ETA stay accurate
        if (unflushedBytes >= 1048576) {
          await request.flush();
          unflushedBytes = 0;
        }
        onProgress?.call(sentBytes);
      }
      await request.flush();

      final response = await request.close();
      await response.drain();
      return response.statusCode == 200;
    } catch (e) {
      debugPrint('[LanClient] Error streaming file over LAN: $e');
      return false;
    }
  }

  void close() {
    _httpClient?.close(force: true);
  }
}
