import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import '../../core/models/device.dart';
import '../../core/models/file_metadata.dart';

typedef TransferApprovalCallback = Future<bool> Function(
  Device sender,
  List<SharedFileMetadata> files,
  String? text,
);

typedef TextReceivedCallback = void Function(String senderAlias, String text);

class LocalHttpServer {
  static const int defaultPort = 53317;

  HttpServer? _server;
  int _port = defaultPort;
  int get port => _port;
  bool get isRunning => _server != null;

  final Device localDevice;
  final TransferApprovalCallback? onTransferRequest;
  final TextReceivedCallback? onTextReceived;

  final _incomingFilesController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get incomingFilesStream => _incomingFilesController.stream;

  LocalHttpServer({
    required this.localDevice,
    this.onTransferRequest,
    this.onTextReceived,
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

    // 4. Binary Upload Stream Endpoint
    appRouter.post('/api/aether/upload', (Request request) async {
      final sessionId = request.headers['x-session-id'] ?? 'unknown';
      final fileName = request.headers['x-file-name'] ?? 'received_file';
      final fileSize = int.tryParse(request.headers['x-file-size'] ?? '0') ?? 0;

      // Notify UI of incoming file stream
      _incomingFilesController.add({
        'sessionId': sessionId,
        'fileName': fileName,
        'fileSize': fileSize,
      });

      // Stream incoming bytes to disk or memory
      var receivedBytes = 0;
      await for (final chunk in request.read()) {
        receivedBytes += chunk.length;
        // In full production, chunks stream to IOSink to disk
      }

      return Response.ok(
        jsonEncode({
          'status': 'COMPLETED',
          'receivedBytes': receivedBytes,
        }),
        headers: {'content-type': 'application/json'},
      );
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
