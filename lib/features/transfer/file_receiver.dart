import 'dart:async';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import '../../core/crypto/crypto_service.dart';
import '../../core/protocol/packet.dart';

class FileReceiverSession {
  final String fileName;
  final int totalBytes;
  final String? expectedSha256;
  final SecretKey sessionKey;
  final CryptoService _cryptoService;

  final Sha256 _sha256 = Sha256();
  late final HashSink _hashSink;
  final List<Uint8List> _receivedChunks = [];

  int _bytesReceived = 0;
  int get bytesReceived => _bytesReceived;
  double get progressPercent => totalBytes > 0 ? (_bytesReceived / totalBytes).clamp(0.0, 1.0) : 0.0;

  int _expectedChunkIndex = 0;
  bool _isCompleted = false;
  bool get isCompleted => _isCompleted;

  FileReceiverSession({
    required this.fileName,
    required this.totalBytes,
    this.expectedSha256,
    required this.sessionKey,
    CryptoService? cryptoService,
  }) : _cryptoService = cryptoService ?? CryptoService() {
    _hashSink = _sha256.newHashSink();
  }

  /// Process an incoming binary chunk packet
  Future<Uint8List> processChunk(ParsedFileChunk chunk) async {
    if (chunk.chunkIndex != _expectedChunkIndex) {
      throw StateError(
        'Out of sequence chunk! Expected $_expectedChunkIndex but got ${chunk.chunkIndex}',
      );
    }

    // Reconstruct encrypted payload: [12 bytes nonce] + [ciphertext] + [16 bytes mac]
    final encryptedData = Uint8List(12 + chunk.ciphertext.length + 16);
    encryptedData.setRange(0, 12, chunk.nonce);
    encryptedData.setRange(12, 12 + chunk.ciphertext.length, chunk.ciphertext);
    encryptedData.setRange(12 + chunk.ciphertext.length, encryptedData.length, chunk.macTag);

    // Decrypt chunk with ChaCha20-Poly1305
    final decrypted = await _cryptoService.decryptBytes(
      encryptedData: encryptedData,
      secretKey: sessionKey,
    );

    // Update rolling SHA-256
    _hashSink.add(decrypted);
    _receivedChunks.add(decrypted);
    _bytesReceived += decrypted.length;
    _expectedChunkIndex++;

    return decrypted;
  }

  /// Finalize transfer and verify SHA-256 integrity
  Future<bool> verifyAndFinalize() async {
    _hashSink.close();
    final hash = await _hashSink.hash();
    final computedHex = hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

    _isCompleted = true;

    if (expectedSha256 != null && expectedSha256!.isNotEmpty) {
      return computedHex.toLowerCase() == expectedSha256!.toLowerCase();
    }
    return true; // No hash provided to compare
  }

  /// Get complete in-memory reconstructed bytes
  Uint8List getReconstructedBytes() {
    final result = Uint8List(_bytesReceived);
    int offset = 0;
    for (final chunk in _receivedChunks) {
      result.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    return result;
  }
}
