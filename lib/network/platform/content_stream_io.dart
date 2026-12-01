import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _contentChannel = MethodChannel('app.aetherdrop/share_intent');

bool _isAndroidContentUri(String path) =>
    !kIsWeb && Platform.isAndroid && path.startsWith('content://');

Future<bool> canReadFileOrContent(String path) async {
  if (_isAndroidContentUri(path)) {
    return true;
  }
  try {
    return File(path).existsSync();
  } catch (_) {
    return false;
  }
}

Future<int> resolveFileOrContentSize(String path) async {
  if (_isAndroidContentUri(path)) {
    try {
      final size = await _contentChannel.invokeMethod<int>('getContentSize', {'uri': path});
      return size ?? 0;
    } catch (_) {
      return 0;
    }
  }
  try {
    return await File(path).length();
  } catch (_) {
    return 0;
  }
}

/// Streams either a local filesystem [File] or an Android `content://` URI
/// in 512 KB chunks without copying multi-GB files into app cache.
Stream<List<int>> openFileOrContentStream(String path) async* {
  if (!_isAndroidContentUri(path)) {
    yield* File(path).openRead();
    return;
  }

  int? streamId;
  try {
    streamId = await _contentChannel.invokeMethod<int>('openContentStream', {'uri': path});
    if (streamId == null || streamId < 0) {
      throw Exception('Cannot open Android content URI: $path');
    }

    while (true) {
      final chunk = await _contentChannel.invokeMethod<Uint8List>(
        'readContentChunk',
        {'streamId': streamId, 'chunkSize': 524288},
      );
      if (chunk == null || chunk.isEmpty) {
        break;
      }
      yield chunk;
    }
  } finally {
    if (streamId != null && streamId >= 0) {
      try {
        await _contentChannel.invokeMethod('closeContentStream', {'streamId': streamId});
      } catch (_) {}
    }
  }
}
