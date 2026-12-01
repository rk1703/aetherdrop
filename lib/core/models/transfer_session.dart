import 'file_metadata.dart';

enum TransferRoute {
  lanDirect,
  wanWebRTC,
  wanRelay,
}

enum TransferStatus {
  idle,
  discovering,
  connecting,
  awaitingApproval,
  transferring,
  paused,
  completed,
  failed,
  cancelled,
}

class TransferSession {
  final String sessionId;
  final String peerDeviceId;
  final String peerAlias;
  final bool isSender;
  final TransferRoute route;
  final List<SharedFileMetadata> files;
  final String? sharedText;
  final int totalBytes;
  final int transferredBytes;
  final double progressPercent;
  final double transferSpeedBytesPerSec;
  final TransferStatus status;
  final String? errorMessage;
  final DateTime createdAt;
  final int currentFileIndex;
  final int totalFilesCount;
  final String? currentFileName;

  const TransferSession({
    required this.sessionId,
    required this.peerDeviceId,
    required this.peerAlias,
    required this.isSender,
    required this.route,
    this.files = const [],
    this.sharedText,
    required this.totalBytes,
    this.transferredBytes = 0,
    this.progressPercent = 0.0,
    this.transferSpeedBytesPerSec = 0.0,
    this.status = TransferStatus.idle,
    this.errorMessage,
    required this.createdAt,
    this.currentFileIndex = 0,
    this.totalFilesCount = 1,
    this.currentFileName,
  });

  TransferSession copyWith({
    int? totalBytes,
    int? transferredBytes,
    double? progressPercent,
    double? transferSpeedBytesPerSec,
    TransferStatus? status,
    String? errorMessage,
    int? currentFileIndex,
    int? totalFilesCount,
    String? currentFileName,
  }) {
    return TransferSession(
      sessionId: sessionId,
      peerDeviceId: peerDeviceId,
      peerAlias: peerAlias,
      isSender: isSender,
      route: route,
      files: files,
      sharedText: sharedText,
      totalBytes: totalBytes ?? this.totalBytes,
      transferredBytes: transferredBytes ?? this.transferredBytes,
      progressPercent: progressPercent ?? this.progressPercent,
      transferSpeedBytesPerSec: transferSpeedBytesPerSec ?? this.transferSpeedBytesPerSec,
      status: status ?? this.status,
      errorMessage: errorMessage ?? this.errorMessage,
      createdAt: createdAt,
      currentFileIndex: currentFileIndex ?? this.currentFileIndex,
      totalFilesCount: totalFilesCount ?? this.totalFilesCount,
      currentFileName: currentFileName ?? this.currentFileName,
    );
  }
}
