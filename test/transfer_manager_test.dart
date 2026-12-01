import 'package:flutter_test/flutter_test.dart';
import 'package:aetherdrop/core/models/device.dart';
import 'package:aetherdrop/core/models/file_metadata.dart';
import 'package:aetherdrop/core/models/transfer_session.dart';
import 'package:aetherdrop/features/transfer/transfer_manager.dart';

void main() {
  test('TransferManager tracks cumulative batch progress, sessionId reuse, and positive transfer speed', () async {
    final manager = TransferManager();
    final peer = Device(
      id: 'peer_1',
      alias: 'Laptop',
      platform: DevicePlatform.windows,
      lastSeen: DateTime.now(),
    );

    const totalBatchBytes = 100 * 1024 * 1024;
    final session = manager.startSession(
      sessionId: 'batch_tx_1',
      peer: peer,
      isSender: false,
      route: TransferRoute.lanDirect,
      overrideTotalBytes: totalBatchBytes,
      overrideTotalFiles: 49,
      files: const [
        SharedFileMetadata(id: 'f1', name: 'video1.mp4', size: 10 * 1024 * 1024, mimeType: 'mp4'),
      ],
    );

    expect(session.sessionId, 'batch_tx_1');
    expect(session.totalBytes, totalBatchBytes);
    expect(session.totalFilesCount, 49);

    await Future.delayed(const Duration(milliseconds: 350));

    manager.updateProgress(
      bytesTransferred: 25 * 1024 * 1024,
      progressPercent: 0.25,
      currentFileIndex: 12,
      totalFilesCount: 49,
      currentFileName: 'video13.mp4',
      forceNotify: true,
    );

    expect(manager.activeSession!.transferredBytes, 25 * 1024 * 1024);
    expect(manager.activeSession!.progressPercent, 0.25);
    expect(manager.activeSession!.currentFileIndex, 12);
    expect(manager.activeSession!.totalFilesCount, 49);
    expect(manager.activeSession!.transferSpeedBytesPerSec, greaterThan(0));

    manager.dispose();
  });
}
