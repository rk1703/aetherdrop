import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import '../core/models/file_metadata.dart';
import 'platform/web_download.dart';

enum WebRtcConnectionState {
  disconnected,
  connecting,
  connected,
  failed,
}

typedef WebRtcProgressCallback = void Function(
  String sessionId,
  String fileName,
  int receivedBytes,
  int totalBytes, {
  int fileIndex,
  int totalFiles,
  int batchOffsetBytes,
  int batchTotalBytes,
});
typedef WebRtcCompletedCallback = void Function(
  String sessionId,
  String fileName,
  String savedPath,
  int totalBytes, {
  int fileIndex,
  int totalFiles,
  int batchOffsetBytes,
  int batchTotalBytes,
});

class WebRtcService {
  RTCPeerConnection? _peerConnection;
  RTCDataChannel? _dataChannel;

  final _connectionStateController = StreamController<WebRtcConnectionState>.broadcast();
  Stream<WebRtcConnectionState> get connectionStateStream => _connectionStateController.stream;

  final _receivedTextController = StreamController<String>.broadcast();
  Stream<String> get receivedTextStream => _receivedTextController.stream;

  final _transferOfferController = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get transferOfferStream => _transferOfferController.stream;

  // Callbacks for incoming WebRTC file transfers
  WebRtcProgressCallback? onFileProgress;
  WebRtcCompletedCallback? onFileCompleted;
  Future<String> Function()? getDownloadDirectory;

  // Active receiving file state
  IOSink? _currentFileSink;
  BytesBuilder? _webReceivedBytes;
  String? _currentSessionId;
  String? _currentFileName;
  String? _currentSavedPath;
  int _currentFileSize = 0;
  int _currentReceivedBytes = 0;
  int _currentFileIndex = 0;
  int _currentTotalFiles = 1;
  int _currentBatchOffsetBytes = 0;
  int _currentBatchTotalBytes = 0;

  // ICE Candidate queue to prevent candidates dropping before remote description is set
  final List<RTCIceCandidate> _queuedCandidates = [];
  bool _hasRemoteDescription = false;
  bool _isSettingRemoteDescription = false;

  // Ultra-fast reliable public STUN servers (Google + Cloudflare)
  static final Map<String, dynamic> iceConfiguration = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
      {'urls': 'stun:stun2.l.google.com:19302'},
      {'urls': 'stun:stun.cloudflare.com:3478'},
    ],
    'sdpSemantics': 'unified-plan',
  };

  bool get isConnected =>
      _dataChannel != null && _dataChannel!.state == RTCDataChannelState.RTCDataChannelOpen;

  Future<void> initializePeerConnection({
    Function(RTCIceCandidate candidate)? onIceCandidate,
  }) async {
    _queuedCandidates.clear();
    _hasRemoteDescription = false;
    _isSettingRemoteDescription = false;
    await closeConnection();

    _peerConnection = await createPeerConnection(iceConfiguration);

    _peerConnection!.onIceCandidate = (candidate) {
      if (candidate.candidate != null && onIceCandidate != null) {
        onIceCandidate(candidate);
      }
    };

    _peerConnection!.onConnectionState = (state) {
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
          _connectionStateController.add(WebRtcConnectionState.connecting);
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _connectionStateController.add(WebRtcConnectionState.connected);
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          _connectionStateController.add(WebRtcConnectionState.failed);
          break;
        default:
          break;
      }
    };

    // If we are receiver, listen for incoming DataChannel
    _peerConnection!.onDataChannel = (channel) {
      _dataChannel = channel;
      _setupDataChannelListeners();
    };
  }

  /// Sender creates an SDP offer (data-channel only, no audio/video bloat)
  Future<RTCSessionDescription> createOffer() async {
    final dcInit = RTCDataChannelInit()
      ..ordered = true
      ..maxRetransmits = 30;

    _dataChannel = await _peerConnection!.createDataChannel('aetherdrop-data', dcInit);
    _setupDataChannelListeners();

    final offer = await _peerConnection!.createOffer({
      'offerToReceiveAudio': false,
      'offerToReceiveVideo': false,
    });
    await _peerConnection!.setLocalDescription(offer);
    return offer;
  }

  /// Receiver creates an SDP answer from sender's offer
  Future<RTCSessionDescription> createAnswer(RTCSessionDescription offer) async {
    await _peerConnection!.setRemoteDescription(offer);
    await _drainQueuedCandidates();
    final answer = await _peerConnection!.createAnswer({
      'offerToReceiveAudio': false,
      'offerToReceiveVideo': false,
    });
    await _peerConnection!.setLocalDescription(answer);
    return answer;
  }

  /// Set remote answer (for Sender)
  Future<void> setRemoteAnswer(RTCSessionDescription answer) async {
    if (_peerConnection == null || _hasRemoteDescription || _isSettingRemoteDescription) {
      return;
    }
    _isSettingRemoteDescription = true;
    try {
      await _peerConnection!.setRemoteDescription(answer);
      await _drainQueuedCandidates();
    } catch (e) {
      debugPrint('[WebRtcService] setRemoteAnswer error: $e');
    } finally {
      _isSettingRemoteDescription = false;
    }
  }

  /// Add incoming ICE candidate (queues until remote description is set)
  Future<void> addCandidate(RTCIceCandidate candidate) async {
    if (_peerConnection == null || !_hasRemoteDescription) {
      _queuedCandidates.add(candidate);
      return;
    }
    try {
      await _peerConnection?.addCandidate(candidate);
    } catch (e) {
      debugPrint('[WebRtcService] addCandidate error: $e');
    }
  }

  Future<void> _drainQueuedCandidates() async {
    _hasRemoteDescription = true;
    for (final c in _queuedCandidates) {
      try {
        await _peerConnection?.addCandidate(c);
      } catch (e) {
        debugPrint('[WebRtcService] Error draining candidate: $e');
      }
    }
    _queuedCandidates.clear();
  }

  void _setupDataChannelListeners() {
    if (_dataChannel == null) return;

    _dataChannel!.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelOpen) {
        _connectionStateController.add(WebRtcConnectionState.connected);
      } else if (state == RTCDataChannelState.RTCDataChannelClosed) {
        _connectionStateController.add(WebRtcConnectionState.disconnected);
        _abortCurrentFileSink();
      }
    };

    _dataChannel!.onMessage = (RTCDataChannelMessage message) async {
      if (message.isBinary) {
        // Incoming binary chunk of current file
        if (kIsWeb && _webReceivedBytes != null) {
          _webReceivedBytes!.add(message.binary);
          _currentReceivedBytes += message.binary.length;
          onFileProgress?.call(
            _currentSessionId ?? 'webrtc',
            _currentFileName ?? 'file',
            _currentBatchOffsetBytes + _currentReceivedBytes,
            _currentBatchTotalBytes > 0 ? _currentBatchTotalBytes : _currentFileSize,
            fileIndex: _currentFileIndex,
            totalFiles: _currentTotalFiles,
            batchOffsetBytes: _currentBatchOffsetBytes,
            batchTotalBytes: _currentBatchTotalBytes,
          );
        } else if (_currentFileSink != null) {
          _currentFileSink!.add(message.binary);
          _currentReceivedBytes += message.binary.length;
          onFileProgress?.call(
            _currentSessionId ?? 'webrtc',
            _currentFileName ?? 'file',
            _currentBatchOffsetBytes + _currentReceivedBytes,
            _currentBatchTotalBytes > 0 ? _currentBatchTotalBytes : _currentFileSize,
            fileIndex: _currentFileIndex,
            totalFiles: _currentTotalFiles,
            batchOffsetBytes: _currentBatchOffsetBytes,
            batchTotalBytes: _currentBatchTotalBytes,
          );
        }
      } else {
        try {
          final jsonMsg = jsonDecode(message.text) as Map<String, dynamic>;
          final type = jsonMsg['type'] as String?;

          if (type == 'FILE_START') {
            await _handleIncomingFileStart(jsonMsg);
          } else if (type == 'FILE_END') {
            await _handleIncomingFileEnd(jsonMsg);
          } else if (type == 'TRANSFER_OFFER') {
            _transferOfferController.add(jsonMsg);
          } else if (type == 'TEXT_SHARE') {
            _receivedTextController.add(jsonMsg['text'] as String? ?? '');
          }
        } catch (_) {
          _receivedTextController.add(message.text);
        }
      }
    };
  }

  Future<void> _handleIncomingFileStart(Map<String, dynamic> msg) async {
    await _abortCurrentFileSink();

    _currentSessionId = msg['sessionId'] as String? ?? 'webrtc';
    _currentFileName = msg['fileName'] as String? ?? 'received_file';
    _currentFileSize = msg['fileSize'] as int? ?? 0;
    _currentReceivedBytes = 0;
    _currentFileIndex = msg['fileIndex'] as int? ?? 0;
    _currentTotalFiles = msg['totalFiles'] as int? ?? 1;
    _currentBatchOffsetBytes = msg['batchOffsetBytes'] as int? ?? 0;
    final parsedBatchTotal = msg['batchTotalBytes'] as int? ?? 0;
    _currentBatchTotalBytes = parsedBatchTotal > 0 ? parsedBatchTotal : _currentFileSize;

    if (kIsWeb) {
      _webReceivedBytes = BytesBuilder(copy: false);
      _currentSavedPath = 'Browser Downloads';
      return;
    }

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

    var targetFile = File('${dir.path}${Platform.pathSeparator}$_currentFileName');
    if (targetFile.existsSync()) {
      final dotIndex = _currentFileName!.lastIndexOf('.');
      final nameWithoutExt = dotIndex != -1 ? _currentFileName!.substring(0, dotIndex) : _currentFileName!;
      final ext = dotIndex != -1 ? _currentFileName!.substring(dotIndex) : '';
      int counter = 1;
      while (targetFile.existsSync()) {
        targetFile = File('${dir.path}${Platform.pathSeparator}$nameWithoutExt ($counter)$ext');
        counter++;
      }
    }

    _currentSavedPath = targetFile.path;
    _currentFileSink = targetFile.openWrite();
  }

  Future<void> _handleIncomingFileEnd(Map<String, dynamic> msg) async {
    final fileIndex = msg['fileIndex'] as int? ?? _currentFileIndex;
    final totalFiles = msg['totalFiles'] as int? ?? _currentTotalFiles;
    final batchTotalBytes = _currentBatchTotalBytes > 0 ? _currentBatchTotalBytes : _currentFileSize;

    if (kIsWeb && _webReceivedBytes != null) {
      final bytes = _webReceivedBytes!.takeBytes();
      _webReceivedBytes = null;
      final fileName = _currentFileName ?? 'file';
      final savedLabel = await saveBytesToBrowserDownload(fileName, bytes);
      onFileCompleted?.call(
        _currentSessionId ?? 'webrtc',
        fileName,
        savedLabel.isNotEmpty ? savedLabel : 'Browser Downloads',
        _currentReceivedBytes,
        fileIndex: fileIndex,
        totalFiles: totalFiles,
        batchOffsetBytes: _currentBatchOffsetBytes + _currentReceivedBytes,
        batchTotalBytes: batchTotalBytes,
      );
      return;
    }

    if (_currentFileSink != null) {
      await _currentFileSink!.flush();
      await _currentFileSink!.close();
      _currentFileSink = null;

      final savedPath = _currentSavedPath ?? '';
      final total = _currentReceivedBytes;
      onFileCompleted?.call(
        _currentSessionId ?? 'webrtc',
        _currentFileName ?? 'file',
        savedPath,
        total,
        fileIndex: fileIndex,
        totalFiles: totalFiles,
        batchOffsetBytes: _currentBatchOffsetBytes + total,
        batchTotalBytes: batchTotalBytes,
      );
    }
  }

  Future<void> _abortCurrentFileSink() async {
    _webReceivedBytes = null;
    if (_currentFileSink != null) {
      try {
        await _currentFileSink!.close();
      } catch (_) {}
      _currentFileSink = null;
    }
  }

  /// Stream raw bytes over WebRTC DataChannel (used by Web/PWA and small buffers)
  Future<bool> streamBytes({
    required Uint8List bytes,
    required String sessionId,
    required SharedFileMetadata metadata,
    int fileIndex = 0,
    int totalFiles = 1,
    int batchOffsetBytes = 0,
    int batchTotalBytes = 0,
    required Function(int sentBytes) onProgress,
  }) async {
    if (_dataChannel == null || _dataChannel!.state != RTCDataChannelState.RTCDataChannelOpen) {
      return false;
    }

    final fileSize = bytes.length;
    final startHeader = jsonEncode({
      'type': 'FILE_START',
      'sessionId': sessionId,
      'fileName': metadata.name,
      'fileSize': fileSize,
      'fileIndex': fileIndex,
      'totalFiles': totalFiles,
      'batchOffsetBytes': batchOffsetBytes,
      'batchTotalBytes': batchTotalBytes > 0 ? batchTotalBytes : fileSize,
    });
    await _dataChannel!.send(RTCDataChannelMessage(startHeader));

    const chunkSize = 16384; // 16 KB safe cross-browser SCTP chunk size
    int sentBytes = 0;
    int chunkCount = 0;

    while (sentBytes < fileSize) {
      if (_dataChannel == null || _dataChannel!.state != RTCDataChannelState.RTCDataChannelOpen) {
        return false;
      }
      while ((_dataChannel?.bufferedAmount ?? 0) > 1024 * 1024) {
        await Future.delayed(const Duration(milliseconds: 20));
      }

      final end = (sentBytes + chunkSize < fileSize) ? sentBytes + chunkSize : fileSize;
      final slice = Uint8List.sublistView(bytes, sentBytes, end);
      await _dataChannel!.send(RTCDataChannelMessage.fromBinary(slice));
      sentBytes = end;
      onProgress(sentBytes);

      chunkCount++;
      if (chunkCount % 16 == 0) {
        await Future.delayed(Duration.zero);
      }
    }

    final endHeader = jsonEncode({
      'type': 'FILE_END',
      'sessionId': sessionId,
      'fileName': metadata.name,
      'totalBytes': sentBytes,
      'fileIndex': fileIndex,
      'totalFiles': totalFiles,
    });
    await _dataChannel!.send(RTCDataChannelMessage(endHeader));
    return true;
  }

  /// Stream a byte stream (Filesystem File or Android content:// URI) over WebRTC DataChannel
  Future<bool> streamStream({
    required Stream<List<int>> byteStream,
    required int fileSize,
    required String sessionId,
    required SharedFileMetadata metadata,
    int fileIndex = 0,
    int totalFiles = 1,
    int batchOffsetBytes = 0,
    int batchTotalBytes = 0,
    required Function(int sentBytes) onProgress,
  }) async {
    if (_dataChannel == null || _dataChannel!.state != RTCDataChannelState.RTCDataChannelOpen) {
      return false;
    }

    final startHeader = jsonEncode({
      'type': 'FILE_START',
      'sessionId': sessionId,
      'fileName': metadata.name,
      'fileSize': fileSize,
      'fileIndex': fileIndex,
      'totalFiles': totalFiles,
      'batchOffsetBytes': batchOffsetBytes,
      'batchTotalBytes': batchTotalBytes > 0 ? batchTotalBytes : fileSize,
    });
    await _dataChannel!.send(RTCDataChannelMessage(startHeader));

    const chunkSize = 16384;
    int sentBytes = 0;

    await for (final chunk in byteStream) {
      int offset = 0;
      while (offset < chunk.length) {
        if (_dataChannel == null || _dataChannel!.state != RTCDataChannelState.RTCDataChannelOpen) {
          return false;
        }
        while ((_dataChannel?.bufferedAmount ?? 0) > 1024 * 1024) {
          await Future.delayed(const Duration(milliseconds: 20));
        }
        final end = (offset + chunkSize < chunk.length) ? offset + chunkSize : chunk.length;
        final slice = Uint8List.fromList(chunk.sublist(offset, end));
        await _dataChannel!.send(RTCDataChannelMessage.fromBinary(slice));
        sentBytes += slice.length;
        offset = end;
        onProgress(sentBytes);
      }
    }

    final endHeader = jsonEncode({
      'type': 'FILE_END',
      'sessionId': sessionId,
      'fileName': metadata.name,
      'totalBytes': sentBytes,
      'fileIndex': fileIndex,
      'totalFiles': totalFiles,
    });
    await _dataChannel!.send(RTCDataChannelMessage(endHeader));
    return true;
  }

  /// Stream a file over WebRTC DataChannel with backpressure
  Future<bool> streamFile({
    required File file,
    required String sessionId,
    required SharedFileMetadata metadata,
    int fileIndex = 0,
    int totalFiles = 1,
    int batchOffsetBytes = 0,
    int batchTotalBytes = 0,
    required Function(int sentBytes) onProgress,
  }) async {
    final fileSize = await file.length();
    return streamStream(
      byteStream: file.openRead(),
      fileSize: fileSize,
      sessionId: sessionId,
      metadata: metadata,
      fileIndex: fileIndex,
      totalFiles: totalFiles,
      batchOffsetBytes: batchOffsetBytes,
      batchTotalBytes: batchTotalBytes,
      onProgress: onProgress,
    );
  }

  /// Send text or link instantly
  Future<void> sendText(String text) async {
    if (_dataChannel == null || _dataChannel!.state != RTCDataChannelState.RTCDataChannelOpen) {
      throw Exception('DataChannel is not open');
    }
    final payload = jsonEncode({
      'type': 'TEXT_SHARE',
      'text': text,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
    await _dataChannel!.send(RTCDataChannelMessage(payload));
  }

  Future<void> closeConnection() async {
    await _abortCurrentFileSink();
    try {
      await _dataChannel?.close();
      await _peerConnection?.close();
    } catch (_) {}
    _dataChannel = null;
    _peerConnection = null;
  }

  void dispose() {
    closeConnection();
    _connectionStateController.close();
    _receivedTextController.close();
    _transferOfferController.close();
  }
}
