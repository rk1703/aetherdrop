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

  TransferSession startSession({
    required Device peer,
    required bool isSender,
    required TransferRoute route,
    List<SharedFileMetadata> files = const [],
    String? sharedText,
  }) {
    final totalBytes = files.fold<int>(0, (sum, f) => sum + f.size);

    _isPaused = false;
    _isCancelled = false;

    _activeSession = TransferSession(
      sessionId: 'sess_${DateTime.now().millisecondsSinceEpoch}',
      peerDeviceId: peer.id,
      peerAlias: peer.alias,
      isSender: isSender,
      route: route,
      files: files,
      sharedText: sharedText,
      totalBytes: totalBytes,
      status: TransferStatus.transferring,
      createdAt: DateTime.now(),
    );

    _sessionController.add(_activeSession);
    return _activeSession!;
  }

  void updateProgress({
    required int bytesTransferred,
    required double progressPercent,
    required double speedBytesPerSec,
  }) {
    if (_activeSession == null) return;

    _activeSession = _activeSession!.copyWith(
      transferredBytes: bytesTransferred,
      progressPercent: progressPercent,
      transferSpeedBytesPerSec: speedBytesPerSec,
      status: TransferStatus.transferring,
    );

    _sessionController.add(_activeSession);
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
    if (_activeSession != null) {
      _activeSession = _activeSession!.copyWith(
        status: TransferStatus.cancelled,
        errorMessage: 'Transfer cancelled by user.',
      );
      _sessionController.add(_activeSession);
    }
  }

  void complete() {
    if (_activeSession != null) {
      _activeSession = _activeSession!.copyWith(
        status: TransferStatus.completed,
        progressPercent: 1.0,
      );
      _sessionController.add(_activeSession);
    }
  }

  void fail(String errorMessage) {
    if (_activeSession != null) {
      _activeSession = _activeSession!.copyWith(
        status: TransferStatus.failed,
        errorMessage: errorMessage,
      );
      _sessionController.add(_activeSession);
    }
  }

  void clearSession() {
    _activeSession = null;
    _sessionController.add(null);
  }

  void dispose() {
    _sessionController.close();
  }
}
