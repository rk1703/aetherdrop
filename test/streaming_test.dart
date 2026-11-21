import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:cryptography/cryptography.dart';
import 'package:aetherdrop/core/crypto/crypto_service.dart';
import 'package:aetherdrop/core/protocol/packet.dart';
import 'package:aetherdrop/features/transfer/chunk_streamer.dart';
import 'package:aetherdrop/features/transfer/file_receiver.dart';
import 'package:aetherdrop/features/transfer/transfer_manager.dart';
import 'package:aetherdrop/core/models/device.dart';
import 'package:aetherdrop/core/models/transfer_session.dart';

void main() {
  group('AetherDrop Chunk Streaming & Integrity Tests', () {
    late CryptoService crypto;
    late ChunkStreamer streamer;
    late SecretKey sessionKey;

    setUp(() async {
      crypto = CryptoService();
      streamer = ChunkStreamer(cryptoService: crypto);

      final aliceKeys = await crypto.generateIdentityKeys();
      final bobKeys = await crypto.generateIdentityKeys();

      sessionKey = await crypto.deriveSharedSessionKey(
        localKeyPair: aliceKeys.x25519KeyPair,
        remoteX25519PublicKeyBase64: bobKeys.x25519PublicKeyBase64,
      );
    });

    test('streams, decrypts, and reassembles 500KB file with exact SHA-256 match', () async {
      // 1. Generate 500 KB test data
      final rng = Random(42);
      final originalBytes = Uint8List(500 * 1024);
      for (int i = 0; i < originalBytes.length; i++) {
        originalBytes[i] = rng.nextInt(256);
      }

      // Compute expected SHA-256
      final sha256 = Sha256();
      final expectedHash = await sha256.hash(originalBytes);
      final expectedHex = expectedHash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

      final receiver = FileReceiverSession(
        fileName: 'test_bundle.bin',
        totalBytes: originalBytes.length,
        expectedSha256: expectedHex,
        sessionKey: sessionKey,
        cryptoService: crypto,
      );

      // Create streaming source
      final controller = StreamController<List<int>>();
      final byteStream = controller.stream;

      // Pump data in 32 KB blocks
      Timer.run(() async {
        const blockSize = 32 * 1024;
        for (int offset = 0; offset < originalBytes.length; offset += blockSize) {
          final end = (offset + blockSize < originalBytes.length) ? offset + blockSize : originalBytes.length;
          controller.add(originalBytes.sublist(offset, end));
        }
        await controller.close();
      });

      int chunksSent = 0;
      double lastProgress = 0.0;

      // Run streamer
      final senderHash = await streamer.streamFile(
        byteStream: byteStream,
        totalBytes: originalBytes.length,
        fileIndex: 0,
        sessionKey: sessionKey,
        sendPacket: (packet) async {
          chunksSent++;
          final parsed = AetherPacket.parseFileChunkFrame(packet);
          expect(parsed, isNotNull);
          await receiver.processChunk(parsed!);
        },
        onProgress: (sent, percent, speed) {
          lastProgress = percent;
        },
      );

      expect(senderHash.toLowerCase(), equals(expectedHex.toLowerCase()));
      expect(chunksSent > 0, isTrue);
      expect(lastProgress, equals(1.0));

      // Finalize and verify integrity
      final verified = await receiver.verifyAndFinalize();
      expect(verified, isTrue);

      // Verify reconstructed bytes are bit-for-bit identical
      final reconstructed = receiver.getReconstructedBytes();
      expect(reconstructed.length, equals(originalBytes.length));
      expect(reconstructed, equals(originalBytes));
    });

    test('detects out-of-order chunks and aborts corrupted stream', () async {
      final receiver = FileReceiverSession(
        fileName: 'corrupted.bin',
        totalBytes: 1024,
        sessionKey: sessionKey,
        cryptoService: crypto,
      );

      // Create chunk with index 1 instead of expected index 0
      final fakePacket = AetherPacket.buildFileChunkFrame(
        fileIndex: 0,
        chunkIndex: 1, // Wrong sequence
        nonce: Uint8List(12),
        ciphertext: Uint8List(64),
        macTag: Uint8List(16),
      );

      final parsed = AetherPacket.parseFileChunkFrame(fakePacket);
      expect(parsed, isNotNull);

      expect(
        () => receiver.processChunk(parsed!),
        throwsA(isA<StateError>()),
      );
    });

    test('TransferManager tracks progress, speed, pause, resume, and cancellation', () {
      final manager = TransferManager();
      final peer = Device(
        id: 'peer_1',
        alias: 'Test Receiver',
        platform: DevicePlatform.macos,
        lastSeen: DateTime.now(),
      );

      final session = manager.startSession(
        peer: peer,
        isSender: true,
        route: TransferRoute.lanDirect,
      );

      expect(session.status, equals(TransferStatus.transferring));
      expect(manager.isPaused, isFalse);

      manager.updateProgress(
        bytesTransferred: 50000,
        progressPercent: 0.5,
        speedBytesPerSec: 10485760.0, // 10 MB/s
      );

      expect(manager.activeSession?.transferredBytes, 50000);
      expect(manager.activeSession?.progressPercent, 0.5);
      expect(manager.activeSession?.transferSpeedBytesPerSec, 10485760.0);

      // Test Pause & Resume
      manager.pause();
      expect(manager.isPaused, isTrue);
      expect(manager.activeSession?.status, equals(TransferStatus.paused));

      manager.resume();
      expect(manager.isPaused, isFalse);
      expect(manager.activeSession?.status, equals(TransferStatus.transferring));

      // Test Cancel
      manager.cancel();
      expect(manager.isCancelled, isTrue);
      expect(manager.activeSession?.status, equals(TransferStatus.cancelled));

      manager.dispose();
    });
  });
}
