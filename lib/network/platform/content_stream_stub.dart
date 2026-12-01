import 'dart:typed_data';

Stream<List<int>> openFileOrContentStream(String path) => const Stream.empty();

Future<int> resolveFileOrContentSize(String path) async => 0;

Future<bool> canReadFileOrContent(String path) async => false;

Stream<Uint8List> sliceBytes(Uint8List bytes, int chunkSize) => const Stream.empty();
