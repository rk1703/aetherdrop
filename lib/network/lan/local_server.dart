import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import '../../core/models/device.dart';
import '../../core/models/file_metadata.dart';
import '../../features/identity/pairing_service.dart';

typedef TransferApprovalCallback = Future<bool> Function(
  Device sender,
  List<SharedFileMetadata> files,
  String? text,
);

typedef TextReceivedCallback = void Function(String senderAlias, String text);
typedef PairHandshakeCallback = Future<bool> Function(PairingPayload payload);
typedef FileProgressCallback = void Function(
  String sessionId,
  String fileName,
  int receivedBytes,
  int totalBytes, {
  int fileIndex,
  int totalFiles,
  int batchOffsetBytes,
  int batchTotalBytes,
});
typedef FileCompletedCallback = void Function(
  String sessionId,
  String fileName,
  String savedPath,
  int totalBytes, {
  int fileIndex,
  int totalFiles,
  int batchOffsetBytes,
  int batchTotalBytes,
});
typedef DownloadDirectoryProvider = Future<String> Function();

class LocalHttpServer {
  static const int defaultPort = 53317;

  HttpServer? _server;
  int _port = defaultPort;
  int get port => _port;
  bool get isRunning => _server != null;

  final Device localDevice;
  final TransferApprovalCallback? onTransferRequest;
  final TextReceivedCallback? onTextReceived;
  final PairHandshakeCallback? onPairHandshake;
  final FileProgressCallback? onFileProgress;
  final FileCompletedCallback? onFileCompleted;
  final DownloadDirectoryProvider? getDownloadDirectory;

  final _incomingFilesController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get incomingFilesStream => _incomingFilesController.stream;

  LocalHttpServer({
    required this.localDevice,
    this.onTransferRequest,
    this.onTextReceived,
    this.onPairHandshake,
    this.onFileProgress,
    this.onFileCompleted,
    this.getDownloadDirectory,
  });

  Future<int?> start({int initialPort = defaultPort}) async {
    if (kIsWeb) {
      debugPrint('[LocalHttpServer] Browser runtime cannot bind TCP server socket.');
      return null;
    }

    final appRouter = Router();

    // 1. Handshake / Node Discovery Endpoint
    appRouter.get('/api/aether/info', (Request request) {
      return Response.ok(
        jsonEncode(localDevice.toJson()),
        headers: {'content-type': 'application/json'},
      );
    });

    // 2. Transfer Offer Endpoint
    appRouter.post('/api/aether/transfer-request', (Request request) async {
      try {
        final bodyStr = await request.readAsString();
        final data = jsonDecode(bodyStr) as Map<String, dynamic>;
        final sender = Device.fromJson(data['sender'] as Map<String, dynamic>);
        
        final files = (data['files'] as List<dynamic>?)
                ?.map((f) => SharedFileMetadata.fromJson(f as Map<String, dynamic>))
                .toList() ??
            [];
        final text = data['text'] as String?;

        bool approved = true;
        if (onTransferRequest != null) {
          approved = await onTransferRequest!(sender, files, text);
        }

        return Response.ok(
          jsonEncode({
            'status': approved ? 'ACCEPTED' : 'REJECTED',
            'sessionId': data['sessionId'],
          }),
          headers: {'content-type': 'application/json'},
        );
      } catch (e) {
        return Response.badRequest(body: 'Malformed transfer request: $e');
      }
    });

    // 3. Quick Text / Link Receiver Endpoint
    appRouter.post('/api/aether/text', (Request request) async {
      try {
        final bodyStr = await request.readAsString();
        final data = jsonDecode(bodyStr) as Map<String, dynamic>;
        final text = data['text'] as String;
        final senderAlias = data['senderAlias'] as String? ?? 'Peer';

        if (onTextReceived != null) {
          onTextReceived!(senderAlias, text);
        }

        return Response.ok(
          jsonEncode({'status': 'OK'}),
          headers: {'content-type': 'application/json'},
        );
      } catch (e) {
        return Response.badRequest(body: 'Failed to process text share: $e');
      }
    });

    // 4. Reciprocal Pairing Handshake Endpoint (Bidirectional Pairing)
    appRouter.post('/api/aether/pair-handshake', (Request request) async {
      try {
        final bodyStr = await request.readAsString();
        final json = jsonDecode(bodyStr) as Map<String, dynamic>;
        final payload = PairingPayload.fromJson(json);

        bool success = true;
        if (onPairHandshake != null) {
          success = await onPairHandshake!(payload);
        }

        return Response.ok(
          jsonEncode({
            'status': success ? 'PAIRED' : 'REJECTED',
            'alias': localDevice.alias,
          }),
          headers: {'content-type': 'application/json'},
        );
      } catch (e) {
        return Response.badRequest(body: 'Malformed pair handshake: $e');
      }
    });

    // 5. Binary Upload Stream Endpoint (Writes real file to receiver disk)
    appRouter.post('/api/aether/upload', (Request request) async {
      final sessionId = request.headers['x-session-id'] ?? 'unknown';
      final rawFileName = request.headers['x-file-name'] ?? 'received_file';
      final fileName = Uri.decodeComponent(rawFileName);
      final fileSize = int.tryParse(request.headers['x-file-size'] ?? '0') ?? 0;
      final fileIndex = int.tryParse(request.headers['x-file-index'] ?? '0') ?? 0;
      final totalFiles = int.tryParse(request.headers['x-total-files'] ?? '1') ?? 1;
      final batchOffsetBytes = int.tryParse(request.headers['x-batch-bytes-offset'] ?? '0') ?? 0;
      final parsedBatchTotal = int.tryParse(request.headers['x-batch-total-bytes'] ?? '0') ?? 0;
      final batchTotalBytes = parsedBatchTotal > 0 ? parsedBatchTotal : fileSize;

      // Notify UI of incoming file stream
      _incomingFilesController.add({
        'sessionId': sessionId,
        'fileName': fileName,
        'fileSize': fileSize,
      });

      try {
        String targetDir = '';
        if (getDownloadDirectory != null) {
          targetDir = await getDownloadDirectory!();
        }
        if (targetDir.isEmpty) {
          targetDir = Directory.current.path;
        }

        final dir = Directory(targetDir);
        if (!dir.existsSync()) {
          dir.createSync(recursive: true);
        }

        // Avoid overwriting existing files
        var targetFile = File('${dir.path}${Platform.pathSeparator}$fileName');
        if (targetFile.existsSync()) {
          final dotIndex = fileName.lastIndexOf('.');
          final nameWithoutExt = dotIndex != -1 ? fileName.substring(0, dotIndex) : fileName;
          final ext = dotIndex != -1 ? fileName.substring(dotIndex) : '';
          int counter = 1;
          while (targetFile.existsSync()) {
            targetFile = File('${dir.path}${Platform.pathSeparator}$nameWithoutExt ($counter)$ext');
            counter++;
          }
        }

        final sink = targetFile.openWrite();
        var receivedBytes = 0;

        await for (final chunk in request.read()) {
          sink.add(chunk);
          receivedBytes += chunk.length;
          onFileProgress?.call(
            sessionId,
            fileName,
            batchOffsetBytes + receivedBytes,
            batchTotalBytes,
            fileIndex: fileIndex,
            totalFiles: totalFiles,
            batchOffsetBytes: batchOffsetBytes,
            batchTotalBytes: batchTotalBytes,
          );
        }

        await sink.flush();
        await sink.close();

        onFileCompleted?.call(
          sessionId,
          fileName,
          targetFile.path,
          receivedBytes,
          fileIndex: fileIndex,
          totalFiles: totalFiles,
          batchOffsetBytes: batchOffsetBytes + receivedBytes,
          batchTotalBytes: batchTotalBytes,
        );

        return Response.ok(
          jsonEncode({
            'status': 'COMPLETED',
            'savedPath': targetFile.path,
            'receivedBytes': receivedBytes,
          }),
          headers: {'content-type': 'application/json'},
        );
      } catch (e) {
        debugPrint('[LocalHttpServer] Error writing uploaded file: $e');
        return Response.internalServerError(body: 'Failed to write file: $e');
      }
    });

    final handler = const Pipeline()
        .addMiddleware(logRequests())
        .addHandler(appRouter.call);

    // Bind to available port
    for (var testPort = initialPort; testPort < initialPort + 10; testPort++) {
      try {
        _server = await shelf_io.serve(handler, InternetAddress.anyIPv4, testPort);
        _port = testPort;
        debugPrint('[LocalHttpServer] Serving high-speed LAN on port $_port');
        return _port;
      } catch (_) {
        // Port taken, try next
      }
    }

    throw Exception('Failed to bind local server on ports $initialPort-${initialPort + 9}');
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    await _incomingFilesController.close();
  }
}
