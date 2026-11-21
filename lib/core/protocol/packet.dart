import 'dart:typed_data';

class AetherPacket {
  static const int magicByte = 0xAD; // AetherDrop magic byte
  static const int typeFileChunk = 0x01;
  static const int typeTextChunk = 0x02;
  static const int typeControlAck = 0x03;

  /// Header Layout:
  /// [0]      Magic (0xAD)
  /// [1]      Chunk Type (0x01 = File)
  /// [2..3]   File Index (uint16)
  /// [4..7]   Chunk Index (uint32)
  /// [8..19]  Nonce / IV (12 bytes)
  /// [20..23] Payload Length N (uint32)
  /// [24..24+N-1] Encrypted Payload
  /// [24+N..24+N+15] MAC Tag (16 bytes)
  static Uint8List buildFileChunkFrame({
    required int fileIndex,
    required int chunkIndex,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List macTag,
  }) {
    final headerLength = 24;
    final totalLength = headerLength + ciphertext.length + macTag.length;
    final buffer = Uint8List(totalLength);
    final byteData = ByteData.sublistView(buffer);

    buffer[0] = magicByte;
    buffer[1] = typeFileChunk;
    byteData.setUint16(2, fileIndex, Endian.big);
    byteData.setUint32(4, chunkIndex, Endian.big);
    buffer.setRange(8, 20, nonce);
    byteData.setUint32(20, ciphertext.length, Endian.big);
    buffer.setRange(24, 24 + ciphertext.length, ciphertext);
    buffer.setRange(24 + ciphertext.length, totalLength, macTag);

    return buffer;
  }

  static ParsedFileChunk? parseFileChunkFrame(Uint8List data) {
    if (data.length < 40) return null; // Minimum header (24) + MAC (16)
    if (data[0] != magicByte || data[1] != typeFileChunk) return null;

    final byteData = ByteData.sublistView(data);
    final fileIndex = byteData.getUint16(2, Endian.big);
    final chunkIndex = byteData.getUint32(4, Endian.big);
    final nonce = data.sublist(8, 20);
    final payloadLength = byteData.getUint32(20, Endian.big);

    if (data.length < 24 + payloadLength + 16) return null;

    final ciphertext = data.sublist(24, 24 + payloadLength);
    final macTag = data.sublist(24 + payloadLength, 24 + payloadLength + 16);

    return ParsedFileChunk(
      fileIndex: fileIndex,
      chunkIndex: chunkIndex,
      nonce: nonce,
      ciphertext: ciphertext,
      macTag: macTag,
    );
  }
}

class ParsedFileChunk {
  final int fileIndex;
  final int chunkIndex;
  final Uint8List nonce;
  final Uint8List ciphertext;
  final Uint8List macTag;

  const ParsedFileChunk({
    required this.fileIndex,
    required this.chunkIndex,
    required this.nonce,
    required this.ciphertext,
    required this.macTag,
  });
}
