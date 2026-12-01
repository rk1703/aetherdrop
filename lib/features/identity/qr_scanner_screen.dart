import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

class QrScannerScreen extends StatefulWidget {
  final Function(String rawValue)? onCodeScanned;

  const QrScannerScreen({super.key, this.onCodeScanned});

  @override
  State<QrScannerScreen> createState() => _QrScannerScreenState();
}

class _QrScannerScreenState extends State<QrScannerScreen> {
  final MobileScannerController _controller = MobileScannerController(
    autoStart: false,
    detectionSpeed: DetectionSpeed.normal,
    facing: CameraFacing.back,
    torchEnabled: false,
    useNewCameraSelector: false,
  );

  bool _hasScanned = false;

  @override
  void initState() {
    super.initState();
    _startScanner();
  }

  Future<void> _startScanner() async {
    bool canStart = true;
    // On Android we explicitly request camera permission first.
    // On iOS/macOS, mobile_scanner handles native AVCaptureDevice permission prompts directly
    // (avoiding permission_handler's PERMISSION_CAMERA=0 compile-time default on iOS and missing plugin on macOS).
    if (!kIsWeb && Platform.isAndroid) {
      final status = await Permission.camera.request();
      canStart = status.isGranted;
    }
    if (canStart && mounted) {
      try {
        await _controller.start();
      } catch (e) {
        debugPrint('[QrScannerScreen] Camera start error: $e');
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleBarcode(BarcodeCapture capture) {
    if (_hasScanned) return;

    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value != null && value.isNotEmpty) {
        _hasScanned = true;
        widget.onCodeScanned?.call(value);
        if (mounted) {
          Navigator.of(context).pop(value);
        }
        break;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Scan QR Code'),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.flash_on_rounded),
            tooltip: 'Toggle Flashlight',
            onPressed: () => _controller.toggleTorch(),
          ),
          IconButton(
            icon: const Icon(Icons.cameraswitch_rounded),
            tooltip: 'Switch Camera',
            onPressed: () => _controller.switchCamera(),
          ),
        ],
      ),
      body: Stack(
        alignment: Alignment.center,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _handleBarcode,
            errorBuilder: (context, error, child) {
              final isPermission = error.errorCode == MobileScannerErrorCode.permissionDenied;
              final errorMsg = error.errorDetails?.message ?? error.errorCode.name;

              return Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isPermission ? Icons.no_photography_outlined : Icons.error_outline_rounded,
                        color: isPermission ? Colors.amberAccent : Colors.redAccent,
                        size: 52,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        isPermission ? 'Camera Permission Required' : 'Camera Initialization Error',
                        style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        isPermission
                            ? 'Please enable camera access for AetherDrop in your phone settings.'
                            : errorMsg,
                        style: const TextStyle(color: Colors.grey, fontSize: 13),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 20),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Theme.of(context).colorScheme.primary,
                          foregroundColor: Colors.white,
                        ),
                        icon: const Icon(Icons.settings_rounded, size: 18),
                        label: const Text('Open Settings'),
                        onPressed: () async {
                          try {
                            await openAppSettings();
                          } catch (_) {}
                        },
                      ),
                      const SizedBox(height: 10),
                      TextButton.icon(
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Retry Starting Camera'),
                        onPressed: () async {
                          await _controller.stop();
                          await _controller.start();
                        },
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          // Viewfinder overlay
          Container(
            width: 260,
            height: 260,
            decoration: BoxDecoration(
              border: Border.all(color: Theme.of(context).colorScheme.primary, width: 3),
              borderRadius: BorderRadius.circular(20),
            ),
          ),
          Positioned(
            bottom: 40,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: const Text(
                    'Point camera at the QR code on PC screen',
                    style: TextStyle(color: Colors.white, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
