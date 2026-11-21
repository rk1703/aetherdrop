import 'dart:async';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import '../../core/crypto/crypto_service.dart';
import '../../core/protocol/packet.dart';

typedef SendPacketCallback = Future<void> Function(Uint8List packet);
typedef ProgressCallback = void Function(
  int bytesSent,
  double progressPercent,
  double speedBytesPerSec,
);

class ChunkStreamer {
  static const int wanChunkSize = 64 * 1024; // 64 KB
  static const int lanChunkSize = 256 * 1024; // 256 KB

  final CryptoService _cryptoService;

  ChunkStreamer({CryptoService? cryptoService})
      : _cryptoService = cryptoService ?? CryptoService();

  /// Stream a file stream in encrypted binary chunks with rolling speed and backpressure
  Future<String> streamFile({
    required Stream<List<int>> byteStream,
    required int totalBytes,
    required int fileIndex,
    required SecretKey sessionKey,
    required SendPacketCallback sendPacket,
    ProgressCallback? onProgress,
    bool Function()? isCancelled,
    bool Function()? isPaused,
    bool isLan = false,
  }) async {
    final chunkSize = isLan ? lanChunkSize : wanChunkSize;
    final sha256 = Sha256();
    final sink = sha256.newHashSink();

    int chunkIndex = 0;
    int bytesSent = 0;
    final stopwatch = Stopwatch()..start();
    int lastCheckTimeMs = 0;
    int bytesSinceLastCheck = 0;
    double currentSpeed = 0.0;

    List<int> currentBuffer = [];

    await for (final block in byteStream) {
      if (isCancelled != null && isCancelled()) {
        throw Exception('Transfer cancelled by user.');
      }

      while (isPaused != null && isPaused()) {
        await Future.delayed(const Duration(milliseconds: 100));
        if (isCancelled != null && isCancelled()) {
          throw Exception('Transfer cancelled while paused.');
        }
      }

      currentBuffer.addAll(block);

      while (currentBuffer.length >= chunkSize) {
        final chunkData = Uint8List.fromList(currentBuffer.sublist(0, chunkSize));
        currentBuffer = currentBuffer.sublist(chunkSize);

        // Update SHA-256 rolling digest
        sink.add(chunkData);

        // Encrypt chunk using ChaCha20-Poly1305
        final encrypted = await _cryptoService.encryptBytes(
          plaintext: chunkData,
          secretKey: sessionKey,
        );

        final nonce = encrypted.sublist(0, 12);
        final macTag = encrypted.sublist(encrypted.length - 16);
        final ciphertext = encrypted.sublist(12, encrypted.length - 16);

        final packet = AetherPacket.buildFileChunkFrame(
          fileIndex: fileIndex,
          chunkIndex: chunkIndex++,
          nonce: nonce,
          ciphertext: ciphertext,
          macTag: macTag,
        );

        await sendPacket(packet);

        bytesSent += chunkData.length;
        bytesSinceLastCheck += chunkData.length;

        // Calculate speed every 250ms
        final elapsedMs = stopwatch.elapsedMilliseconds;
        if (elapsedMs - lastCheckTimeMs >= 250) {
          final timeDiffSec = (elapsedMs - lastCheckTimeMs) / 1000.0;
          currentSpeed = timeDiffSec > 0 ? (bytesSinceLastCheck / timeDiffSec) : 0.0;
          lastCheckTimeMs = elapsedMs;
          bytesSinceLastCheck = 0;

          if (onProgress != null) {
            final percent = totalBytes > 0 ? (bytesSent / totalBytes).clamp(0.0, 1.0) : 1.0;
            onProgress(bytesSent, percent, currentSpeed);
          }
        }
      }
    }

    // Flush any remaining trailing bytes
    if (currentBuffer.isNotEmpty) {
      final chunkData = Uint8List.fromList(currentBuffer);
      sink.add(chunkData);

      final encrypted = await _cryptoService.encryptBytes(
        plaintext: chunkData,
        secretKey: sessionKey,
      );

      final nonce = encrypted.sublist(0, 12);
      final macTag = encrypted.sublist(encrypted.length - 16);
      final ciphertext = encrypted.sublist(12, encrypted.length - 16);

      final packet = AetherPacket.buildFileChunkFrame(
        fileIndex: fileIndex,
        chunkIndex: chunkIndex++,
        nonce: nonce,
        ciphertext: ciphertext,
        macTag: macTag,
      );

      await sendPacket(packet);
      bytesSent += chunkData.length;

      if (onProgress != null) {
        onProgress(bytesSent, 1.0, currentSpeed);
      }
    }

    stopwatch.stop();
    sink.close();
    final finalHash = await sink.hash();
    return finalHash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
