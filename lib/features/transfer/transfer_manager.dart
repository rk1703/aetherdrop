import 'dart:async';
import '../../core/models/transfer_session.dart';
import '../../core/models/device.dart';
import '../../core/models/file_metadata.dart';

class TransferManager {
  TransferSession? _activeSession;
  TransferSession? get activeSession => _activeSession;

  final _sessionController = StreamController<TransferSession?>.broadcast();
  Stream<TransferSession?> get sessionStream => _sessionController.stream;

  bool _isPaused = false;
  bool _isCancelled = false;

  bool get isPaused => _isPaused;
  bool get isCancelled => _isCancelled;

  final Stopwatch _stopwatch = Stopwatch();
  int _lastSampleMs = 0;
  int _lastSampleBytes = 0;
  double _smoothedSpeedBytesPerSec = 0.0;
  int _lastNotifyMs = 0;

  TransferSession startSession({
    String? sessionId,
    required Device peer,
    required bool isSender,
    required TransferRoute route,
    List<SharedFileMetadata> files = const [],
    int? overrideTotalBytes,
    int? overrideTotalFiles,
    String? currentFileName,
    String? sharedText,
  }) {
    final computedTotal = files.fold<int>(0, (sum, f) => sum + f.size);
    final totalBytes = (overrideTotalBytes != null && overrideTotalBytes > 0)
        ? overrideTotalBytes
        : computedTotal;
    final totalFiles = overrideTotalFiles ?? (files.isNotEmpty ? files.length : 1);

    _isPaused = false;
    _isCancelled = false;
    _stopwatch
      ..reset()
      ..start();
    _lastSampleMs = 0;
    _lastSampleBytes = 0;
    _smoothedSpeedBytesPerSec = 0.0;
    _lastNotifyMs = 0;

    _activeSession = TransferSession(
      sessionId: sessionId ?? 'sess_${DateTime.now().millisecondsSinceEpoch}',
      peerDeviceId: peer.id,
      peerAlias: peer.alias,
      isSender: isSender,
      route: route,
      files: files,
      sharedText: sharedText,
      totalBytes: totalBytes,
      status: TransferStatus.transferring,
      createdAt: DateTime.now(),
      currentFileIndex: 0,
      totalFilesCount: totalFiles,
      currentFileName: currentFileName ?? (files.isNotEmpty ? files.first.name : null),
    );

    _sessionController.add(_activeSession);
    return _activeSession!;
  }

  void updateProgress({
    required int bytesTransferred,
    required double progressPercent,
    double? speedBytesPerSec,
    int? totalBytes,
    int? currentFileIndex,
    int? totalFilesCount,
    String? currentFileName,
    bool forceNotify = false,
  }) {
    if (_activeSession == null) return;

    final nowMs = _stopwatch.elapsedMilliseconds;
    double calculatedSpeed = _smoothedSpeedBytesPerSec;

    if (speedBytesPerSec != null && speedBytesPerSec > 0) {
      calculatedSpeed = speedBytesPerSec;
    } else {
      final dtMs = nowMs - _lastSampleMs;
      if (dtMs >= 300) {
        final deltaBytes = bytesTransferred - _lastSampleBytes;
        if (deltaBytes >= 0 && dtMs > 0) {
          final instantSpeed = (deltaBytes * 1000.0) / dtMs;
          _smoothedSpeedBytesPerSec = _smoothedSpeedBytesPerSec <= 0
              ? instantSpeed
              : (0.35 * instantSpeed + 0.65 * _smoothedSpeedBytesPerSec);
          calculatedSpeed = _smoothedSpeedBytesPerSec;
        }
        _lastSampleMs = nowMs;
        _lastSampleBytes = bytesTransferred;
      } else if (_smoothedSpeedBytesPerSec <= 0 && nowMs > 20 && bytesTransferred > 0) {
        calculatedSpeed = (bytesTransferred * 1000.0) / nowMs;
      }
    }

    _activeSession = _activeSession!.copyWith(
      totalBytes: totalBytes,
      transferredBytes: bytesTransferred,
      progressPercent: progressPercent.clamp(0.0, 1.0),
      transferSpeedBytesPerSec: calculatedSpeed,
      status: TransferStatus.transferring,
      currentFileIndex: currentFileIndex,
      totalFilesCount: totalFilesCount,
      currentFileName: currentFileName,
    );

    if (forceNotify || progressPercent >= 1.0 || (nowMs - _lastNotifyMs) >= 120) {
      _lastNotifyMs = nowMs;
      _sessionController.add(_activeSession);
    }
  }

  void pause() {
    _isPaused = true;
    if (_activeSession != null) {
      _activeSession = _activeSession!.copyWith(status: TransferStatus.paused);
      _sessionController.add(_activeSession);
    }
  }

  void resume() {
    _isPaused = false;
    if (_activeSession != null) {
      _activeSession = _activeSession!.copyWith(status: TransferStatus.transferring);
      _sessionController.add(_activeSession);
    }
  }

  void cancel() {
    _isCancelled = true;
    _isPaused = false;
    _stopwatch.stop();
    if (_activeSession != null) {
      _activeSession = _activeSession!.copyWith(
        status: TransferStatus.cancelled,
        errorMessage: 'Transfer cancelled by user.',
      );
      _sessionController.add(_activeSession);
    }
  }

  void complete() {
    _stopwatch.stop();
    if (_activeSession != null) {
      _activeSession = _activeSession!.copyWith(
        status: TransferStatus.completed,
        progressPercent: 1.0,
        transferSpeedBytesPerSec: 0.0,
      );
      _sessionController.add(_activeSession);
    }
  }

  void fail(String errorMessage) {
    _stopwatch.stop();
    if (_activeSession != null) {
      _activeSession = _activeSession!.copyWith(
        status: TransferStatus.failed,
        errorMessage: errorMessage,
      );
      _sessionController.add(_activeSession);
    }
  }

  void clearSession() {
    _stopwatch.stop();
    _activeSession = null;
    _sessionController.add(null);
  }

  void dispose() {
    _stopwatch.stop();
    _sessionController.close();
  }
}
