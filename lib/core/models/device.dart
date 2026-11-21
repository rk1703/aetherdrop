enum DevicePlatform {
  windows,
  macos,
  linux,
  android,
  ios,
  web,
  unknown,
}

class Device {
  final String id;
  final String alias;
  final DevicePlatform platform;
  final List<String> lanIps;
  final int? listenPort;
  final String? x25519PublicKey;
  final String? ed25519PublicKey;
  final String? fcmToken;
  final DateTime lastSeen;
  final bool isTrusted;

  const Device({
    required this.id,
    required this.alias,
    required this.platform,
    this.lanIps = const [],
    this.listenPort,
    this.x25519PublicKey,
    this.ed25519PublicKey,
    this.fcmToken,
    required this.lastSeen,
    this.isTrusted = false,
  });

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'alias': alias,
      'platform': platform.name,
      'lanIps': lanIps,
      'listenPort': listenPort,
      'x25519PublicKey': x25519PublicKey,
      'ed25519PublicKey': ed25519PublicKey,
      'fcmToken': fcmToken,
      'lastSeen': lastSeen.millisecondsSinceEpoch,
      'isTrusted': isTrusted,
    };
  }

  factory Device.fromJson(Map<String, dynamic> json) {
    return Device(
      id: json['id'] as String,
      alias: json['alias'] as String? ?? 'Unknown Device',
      platform: DevicePlatform.values.firstWhere(
        (e) => e.name == json['platform'],
        orElse: () => DevicePlatform.unknown,
      ),
      lanIps: (json['lanIps'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [],
      listenPort: json['listenPort'] as int?,
      x25519PublicKey: json['x25519PublicKey'] as String?,
      ed25519PublicKey: json['ed25519PublicKey'] as String?,
      fcmToken: json['fcmToken'] as String?,
      lastSeen: DateTime.fromMillisecondsSinceEpoch(
        json['lastSeen'] as int? ?? DateTime.now().millisecondsSinceEpoch,
      ),
      isTrusted: json['isTrusted'] as bool? ?? false,
    );
  }
}
