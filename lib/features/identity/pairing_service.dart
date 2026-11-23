import 'dart:convert';
import 'dart:math';
import '../../core/models/device.dart';
import '../../core/crypto/crypto_service.dart';

class PairingPayload {
  final String deviceId;
  final String alias;
  final DevicePlatform platform;
  final String x25519PublicKey;
  final String ed25519PublicKey;
  final List<String> lanIps;
  final int? listenPort;
  final int timestamp;
  final String signature;

  const PairingPayload({
    required this.deviceId,
    required this.alias,
    required this.platform,
    required this.x25519PublicKey,
    required this.ed25519PublicKey,
    this.lanIps = const [],
    this.listenPort,
    required this.timestamp,
    required this.signature,
  });

  Map<String, dynamic> toJson() {
    return {
      'v': 1,
      'id': deviceId,
      'alias': alias,
      'platform': platform.name,
      'x25519': x25519PublicKey,
      'ed25519': ed25519PublicKey,
      'ips': lanIps,
      'port': listenPort,
      'ts': timestamp,
      'sig': signature,
    };
  }

  factory PairingPayload.fromJson(Map<String, dynamic> json) {
    return PairingPayload(
      deviceId: json['id'] as String,
      alias: json['alias'] as String? ?? 'Aether Node',
      platform: DevicePlatform.values.firstWhere(
        (p) => p.name == json['platform'],
        orElse: () => DevicePlatform.unknown,
      ),
      x25519PublicKey: json['x25519'] as String,
      ed25519PublicKey: json['ed25519'] as String,
      lanIps: (json['ips'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [],
      listenPort: json['port'] as int?,
      timestamp: json['ts'] as int,
      signature: json['sig'] as String,
    );
  }

  String toBase64String() {
    final jsonStr = jsonEncode(toJson());
    return base64UrlEncode(utf8.encode(jsonStr));
  }

  static PairingPayload? fromBase64String(String base64Str) {
    try {
      final jsonStr = utf8.decode(base64Url.decode(base64Str));
      final map = jsonDecode(jsonStr) as Map<String, dynamic>;
      return PairingPayload.fromJson(map);
    } catch (_) {
      return null;
    }
  }
}

class PairingService {
  final CryptoService _cryptoService;

  PairingService({CryptoService? cryptoService})
      : _cryptoService = cryptoService ?? CryptoService();

  /// Create a cryptographically signed QR pairing payload
  Future<PairingPayload> createSignedPairingPayload({
    required Device localDevice,
    required CryptoKeyPairBundle keyBundle,
  }) async {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final unsignedData = utf8.encode(
      '${localDevice.id}:${localDevice.alias}:${localDevice.platform.name}:${keyBundle.x25519PublicKeyBase64}:${keyBundle.ed25519PublicKeyBase64}:${localDevice.lanIps.join(",")}:${localDevice.listenPort ?? 53317}:$timestamp',
    );

    final signature = await _cryptoService.signData(
      data: unsignedData,
      ed25519KeyPair: keyBundle.ed25519KeyPair,
    );

    return PairingPayload(
      deviceId: localDevice.id,
      alias: localDevice.alias,
      platform: localDevice.platform,
      x25519PublicKey: keyBundle.x25519PublicKeyBase64,
      ed25519PublicKey: keyBundle.ed25519PublicKeyBase64,
      lanIps: localDevice.lanIps,
      listenPort: localDevice.listenPort ?? 53317,
      timestamp: timestamp,
      signature: signature,
    );
  }

  /// Verify and extract Device from scanned QR pairing payload
  Future<Device?> verifyAndExtractDevice(PairingPayload payload) async {
    final unsignedDataWithIps = utf8.encode(
      '${payload.deviceId}:${payload.alias}:${payload.platform.name}:${payload.x25519PublicKey}:${payload.ed25519PublicKey}:${payload.lanIps.join(",")}:${payload.listenPort ?? 53317}:${payload.timestamp}',
    );

    var isValid = await _cryptoService.verifySignature(
      data: unsignedDataWithIps,
      signatureBase64: payload.signature,
      ed25519PublicKeyBase64: payload.ed25519PublicKey,
    );

    if (!isValid) {
      final legacyData = utf8.encode(
        '${payload.deviceId}:${payload.alias}:${payload.platform.name}:${payload.x25519PublicKey}:${payload.ed25519PublicKey}:${payload.timestamp}',
      );
      isValid = await _cryptoService.verifySignature(
        data: legacyData,
        signatureBase64: payload.signature,
        ed25519PublicKeyBase64: payload.ed25519PublicKey,
      );
    }

    if (!isValid) return null;

    return Device(
      id: payload.deviceId,
      alias: payload.alias,
      platform: payload.platform,
      lanIps: payload.lanIps,
      listenPort: payload.listenPort ?? 53317,
      x25519PublicKey: payload.x25519PublicKey,
      ed25519PublicKey: payload.ed25519PublicKey,
      lastSeen: DateTime.now(),
      isTrusted: true,
    );
  }

  /// Generate a random 6-digit PIN code for instant ad-hoc room pairing
  String generateAdHocPin() {
    final rng = Random.secure();
    final pin = 100000 + rng.nextInt(900000);
    return '${pin ~/ 1000} - ${pin % 1000}';
  }
}
