import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';

class CryptoKeyPairBundle {
  final SimpleKeyPair x25519KeyPair;
  final SimpleKeyPair ed25519KeyPair;
  final String x25519PublicKeyBase64;
  final String ed25519PublicKeyBase64;

  const CryptoKeyPairBundle({
    required this.x25519KeyPair,
    required this.ed25519KeyPair,
    required this.x25519PublicKeyBase64,
    required this.ed25519PublicKeyBase64,
  });
}

class CryptoService {
  final X25519 _x25519 = X25519();
  final Ed25519 _ed25519 = Ed25519();
  final Cipher _cipher = Chacha20.poly1305Aead();
  final Sha256 _sha256 = Sha256();

  /// Generate fresh local cryptographic identity keypairs (X25519 + Ed25519)
  Future<CryptoKeyPairBundle> generateIdentityKeys() async {
    final x25519KeyPair = await _x25519.newKeyPair();
    final ed25519KeyPair = await _ed25519.newKeyPair();

    final x25519Pub = await x25519KeyPair.extractPublicKey();
    final ed25519Pub = await ed25519KeyPair.extractPublicKey();

    return CryptoKeyPairBundle(
      x25519KeyPair: x25519KeyPair,
      ed25519KeyPair: ed25519KeyPair,
      x25519PublicKeyBase64: base64Encode(x25519Pub.bytes),
      ed25519PublicKeyBase64: base64Encode(ed25519Pub.bytes),
    );
  }

  /// Restore keypairs from raw private key bytes
  Future<SimpleKeyPair> restoreX25519KeyPair(Uint8List privateKeyBytes) async {
    return _x25519.newKeyPairFromSeed(privateKeyBytes);
  }

  Future<SimpleKeyPair> restoreEd25519KeyPair(Uint8List privateKeyBytes) async {
    return _ed25519.newKeyPairFromSeed(privateKeyBytes);
  }

  /// Derive shared symmetric key via X25519 ECDH + HKDF-SHA256
  Future<SecretKey> deriveSharedSessionKey({
    required SimpleKeyPair localKeyPair,
    required String remoteX25519PublicKeyBase64,
  }) async {
    final remoteBytes = base64Decode(remoteX25519PublicKeyBase64);
    final remotePublicKey = SimplePublicKey(remoteBytes, type: KeyPairType.x25519);

    return _x25519.sharedSecretKey(
      keyPair: localKeyPair,
      remotePublicKey: remotePublicKey,
    );
  }

  /// Encrypt arbitrary data using ChaCha20-Poly1305 with random 12-byte nonce
  Future<Uint8List> encryptBytes({
    required Uint8List plaintext,
    required SecretKey secretKey,
  }) async {
    final secretBox = await _cipher.encrypt(
      plaintext,
      secretKey: secretKey,
    );
    final int cipherLen = secretBox.cipherText.length;
    final int totalLength = 12 + cipherLen + 16;
    final result = Uint8List(totalLength);

    result.setRange(0, 12, secretBox.nonce);
    result.setRange(12, 12 + cipherLen, secretBox.cipherText);
    result.setRange(12 + cipherLen, totalLength, secretBox.mac.bytes);
    return result;
  }

  /// Decrypt ChaCha20-Poly1305 payload
  Future<Uint8List> decryptBytes({
    required Uint8List encryptedData,
    required SecretKey secretKey,
  }) async {
    if (encryptedData.length < 28) {
      throw ArgumentError('Ciphertext too short (minimum 28 bytes required).');
    }

    final nonce = encryptedData.sublist(0, 12);
    final macBytes = encryptedData.sublist(encryptedData.length - 16);
    final cipherText = encryptedData.sublist(12, encryptedData.length - 16);

    final secretBox = SecretBox(
      cipherText,
      nonce: nonce,
      mac: Mac(macBytes),
    );

    final decrypted = await _cipher.decrypt(
      secretBox,
      secretKey: secretKey,
    );
    return Uint8List.fromList(decrypted);
  }

  /// Sign data using Ed25519 private key
  Future<String> signData({
    required Uint8List data,
    required SimpleKeyPair ed25519KeyPair,
  }) async {
    final signature = await _ed25519.sign(data, keyPair: ed25519KeyPair);
    return base64Encode(signature.bytes);
  }

  /// Verify Ed25519 digital signature
  Future<bool> verifySignature({
    required Uint8List data,
    required String signatureBase64,
    required String ed25519PublicKeyBase64,
  }) async {
    try {
      final sigBytes = base64Decode(signatureBase64);
      final pubBytes = base64Decode(ed25519PublicKeyBase64);
      final publicKey = SimplePublicKey(pubBytes, type: KeyPairType.ed25519);

      final signature = Signature(sigBytes, publicKey: publicKey);
      return await _ed25519.verify(data, signature: signature);
    } catch (_) {
      return false;
    }
  }

  /// Compute human-readable Short Authentication String (SAS) fingerprint
  Future<String> computeFingerprint(String keyA, String keyB) async {
    final combined = keyA.compareTo(keyB) < 0 ? '$keyA:$keyB' : '$keyB:$keyA';
    final hash = await _sha256.hash(utf8.encode(combined));
    final hex = hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 4)} - ${hex.substring(4, 8)}'.toUpperCase();
  }
}
