import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:aetherdrop/core/crypto/crypto_service.dart';
import 'package:aetherdrop/core/models/device.dart';
import 'package:aetherdrop/features/identity/pairing_service.dart';

void main() {
  group('AetherDrop Cryptographic Identity & E2EE Tests', () {
    late CryptoService crypto;
    late PairingService pairing;

    setUp(() {
      crypto = CryptoService();
      pairing = PairingService(cryptoService: crypto);
    });

    test('generates valid X25519 and Ed25519 identity keypairs', () async {
      final keys = await crypto.generateIdentityKeys();
      expect(keys.x25519PublicKeyBase64.isNotEmpty, isTrue);
      expect(keys.ed25519PublicKeyBase64.isNotEmpty, isTrue);

      // Keys should be valid base64
      final x25519Bytes = base64Decode(keys.x25519PublicKeyBase64);
      final ed25519Bytes = base64Decode(keys.ed25519PublicKeyBase64);
      expect(x25519Bytes.length, 32);
      expect(ed25519Bytes.length, 32);
    });

    test('derives identical shared symmetric keys via X25519 ECDH', () async {
      final aliceKeys = await crypto.generateIdentityKeys();
      final bobKeys = await crypto.generateIdentityKeys();

      final aliceSharedSecret = await crypto.deriveSharedSessionKey(
        localKeyPair: aliceKeys.x25519KeyPair,
        remoteX25519PublicKeyBase64: bobKeys.x25519PublicKeyBase64,
      );

      final bobSharedSecret = await crypto.deriveSharedSessionKey(
        localKeyPair: bobKeys.x25519KeyPair,
        remoteX25519PublicKeyBase64: aliceKeys.x25519PublicKeyBase64,
      );

      final aliceSecretBytes = await aliceSharedSecret.extractBytes();
      final bobSecretBytes = await bobSharedSecret.extractBytes();

      expect(aliceSecretBytes, equals(bobSecretBytes));
    });

    test('encrypts and decrypts payloads via ChaCha20-Poly1305 AEAD', () async {
      final aliceKeys = await crypto.generateIdentityKeys();
      final bobKeys = await crypto.generateIdentityKeys();

      final sharedSecret = await crypto.deriveSharedSessionKey(
        localKeyPair: aliceKeys.x25519KeyPair,
        remoteX25519PublicKeyBase64: bobKeys.x25519PublicKeyBase64,
      );

      final plaintext = utf8.encode('Hello from AetherDrop E2EE mesh! 🌌');
      final ciphertext = await crypto.encryptBytes(
        plaintext: Uint8List.fromList(plaintext),
        secretKey: sharedSecret,
      );

      expect(ciphertext.length > plaintext.length, isTrue);

      final decrypted = await crypto.decryptBytes(
        encryptedData: ciphertext,
        secretKey: sharedSecret,
      );

      expect(utf8.decode(decrypted), equals('Hello from AetherDrop E2EE mesh! 🌌'));
    });

    test('signs and verifies device pairing payloads via Ed25519', () async {
      final device = Device(
        id: 'device_test_1',
        alias: 'Test Pixel',
        platform: DevicePlatform.android,
        lastSeen: DateTime.now(),
      );

      final keyBundle = await crypto.generateIdentityKeys();
      final payload = await pairing.createSignedPairingPayload(
        localDevice: device,
        keyBundle: keyBundle,
      );

      // Serialize to Base64 (as used in QR code)
      final qrString = payload.toBase64String();
      final parsedPayload = PairingPayload.fromBase64String(qrString);
      expect(parsedPayload, isNotNull);

      // Cryptographic verification
      final verifiedDevice = await pairing.verifyAndExtractDevice(parsedPayload!);
      expect(verifiedDevice, isNotNull);
      expect(verifiedDevice!.id, equals(device.id));
      expect(verifiedDevice.alias, equals(device.alias));
      expect(verifiedDevice.isTrusted, isTrue);
    });

    test('generates consistent safety number fingerprints', () async {
      const keyA = 'mcg/3z6f8aV0...';
      const keyB = 'vK2L/4a8dK3m...';

      final fp1 = await crypto.computeFingerprint(keyA, keyB);
      final fp2 = await crypto.computeFingerprint(keyB, keyA);

      expect(fp1, equals(fp2));
      expect(fp1.contains(' - '), isTrue);
    });
  });
}
