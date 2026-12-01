import 'package:flutter/foundation.dart';

class SharedFileMetadata {
  final String id;
  final String name;
  final int size;
  final String mimeType;
  final String? sha256;
  final String? localPath;
  final Uint8List? bytes;

  const SharedFileMetadata({
    required this.id,
    required this.name,
    required this.size,
    required this.mimeType,
    this.sha256,
    this.localPath,
    this.bytes,
  });

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'size': size,
      'mimeType': mimeType,
      'sha256': sha256,
    };
  }

  factory SharedFileMetadata.fromJson(Map<String, dynamic> json) {
    return SharedFileMetadata(
      id: json['id'] as String,
      name: json['name'] as String,
      size: json['size'] as int,
      mimeType: json['mimeType'] as String? ?? 'application/octet-stream',
      sha256: json['sha256'] as String?,
    );
  }
}
