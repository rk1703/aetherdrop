import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'core/models/device.dart';
import 'core/models/file_metadata.dart';
import 'core/models/transfer_session.dart';
import 'core/crypto/crypto_service.dart';
import 'core/storage/keychain_service.dart';
import 'features/identity/pairing_service.dart';
import 'features/identity/qr_scanner_screen.dart';
import 'features/transfer/transfer_manager.dart';
import 'network/lan/local_server.dart';
import 'network/smart_router.dart';
import 'network/webrtc_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AetherDropApp());
}

class AetherDropApp extends StatelessWidget {
  const AetherDropApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AetherDrop',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF6366F1), // Celestial Indigo
          brightness: Brightness.dark,
        ),
        scaffoldBackgroundColor: const Color(0xFF0F172A), // Deep Slate
        cardTheme: CardThemeData(
          color: const Color(0xFF1E293B),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Color(0xFF334155), width: 1),
          ),
        ),
      ),
      home: const AetherDropHomeScreen(),
    );
  }
}

class AetherDropHomeScreen extends StatefulWidget {
  const AetherDropHomeScreen({super.key});

  @override
  State<AetherDropHomeScreen> createState() => _AetherDropHomeScreenState();
}

class _AetherDropHomeScreenState extends State<AetherDropHomeScreen> {
  int _selectedIndex = 0;

  Device _localDevice = Device(
    id: 'node_init',
    alias: 'Aether Node',
    platform: DevicePlatform.unknown,
    lastSeen: DateTime.now(),
  );
  SmartRouter? _smartRouter;
  final WebRtcService _webRtcService = WebRtcService();
  final CryptoService _cryptoService = CryptoService();
  final KeychainService _keychainService = KeychainService();
  final TransferManager _transferManager = TransferManager();
  late final PairingService _pairingService;

  CryptoKeyPairBundle? _keyBundle;
  List<Device> _trustedDevices = [];
  String _adHocPin = '';
  String _currentDownloadDir = '';

  final List<SharedFileMetadata> _selectedFiles = [];
  final TextEditingController _textShareController = TextEditingController();
  final List<String> _receivedMessages = [];
  WebRtcConnectionState _rtcState = WebRtcConnectionState.disconnected;
  List<Device> _discoveredLanPeers = [];

  Future<List<String>> _getLocalIpAddresses() async {
    if (kIsWeb) return [];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      final ips = <String>[];
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && !addr.isLinkLocal) {
            ips.add(addr.address);
          }
        }
      }
      return ips;
    } catch (_) {
      return [];
    }
  }

  Future<String> _getDefaultDownloadPath() async {
    final saved = await _keychainService.getDownloadDirectory();
    if (saved != null && saved.isNotEmpty) return saved;

    if (kIsWeb) return '';
    try {
      if (Platform.isAndroid) {
        final dir = Directory('/storage/emulated/0/Download');
        if (await dir.exists()) return dir.path;
      }
      final downloadsDir = await getDownloadsDirectory();
      if (downloadsDir != null) return downloadsDir.path;
      final appDir = await getApplicationDocumentsDirectory();
      return appDir.path;
    } catch (_) {
      return '';
    }
  }

  @override
  void initState() {
    super.initState();
    _pairingService = PairingService(cryptoService: _cryptoService);
    _adHocPin = _pairingService.generateAdHocPin();
    _transferManager.sessionStream.listen((_) {
      if (mounted) setState(() {});
    });
    _initDeviceAndRouter();
  }

  Future<void> _initDeviceAndRouter() async {
    try {
      DevicePlatform platform = DevicePlatform.web;
      String alias = 'Web Node';

      if (!kIsWeb) {
        try {
          if (Platform.isWindows) {
            platform = DevicePlatform.windows;
            alias = 'Windows PC (${Platform.localHostname})';
          } else if (Platform.isMacOS) {
            platform = DevicePlatform.macos;
            alias = 'Mac (${Platform.localHostname})';
          } else if (Platform.isAndroid) {
            platform = DevicePlatform.android;
            alias = 'Android Phone';
          } else if (Platform.isIOS) {
            platform = DevicePlatform.ios;
            alias = 'iPhone';
          } else if (Platform.isLinux) {
            platform = DevicePlatform.linux;
            alias = 'Linux (${Platform.localHostname})';
          }
        } catch (_) {}
      }

      final savedAlias = await _keychainService.getSavedAlias();
      if (savedAlias != null && savedAlias.isNotEmpty) {
        alias = savedAlias;
      }

      final deviceId = await _keychainService.getOrCreateDeviceId();
      _keyBundle = await _keychainService.getOrGenerateIdentityKeys(_cryptoService);
      _trustedDevices = await _keychainService.getTrustedDevices();
      _currentDownloadDir = await _getDefaultDownloadPath();

      final localIps = await _getLocalIpAddresses();

      _localDevice = Device(
        id: deviceId,
        alias: alias,
        platform: platform,
        lanIps: localIps,
        listenPort: LocalHttpServer.defaultPort,
        x25519PublicKey: _keyBundle?.x25519PublicKeyBase64,
        ed25519PublicKey: _keyBundle?.ed25519PublicKeyBase64,
        lastSeen: DateTime.now(),
      );

      final router = SmartRouter(
        localDevice: _localDevice,
        getDownloadDirectory: () async {
          if (_currentDownloadDir.isNotEmpty) return _currentDownloadDir;
          return await _getDefaultDownloadPath();
        },
        onPairHandshake: (payload) async {
          final verified = await _pairingService.verifyAndExtractDevice(payload);
          if (verified != null) {
            await _keychainService.addTrustedDevice(verified);
            final updated = await _keychainService.getTrustedDevices();
            if (mounted) {
              setState(() => _trustedDevices = updated);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('Automatically paired reciprocally with ${verified.alias}!')),
              );
            }
            return true;
          }
          return false;
        },
        onFileProgress: (sessionId, fileName, receivedBytes, totalBytes) {
          if (_transferManager.activeSession == null || _transferManager.activeSession?.sessionId != sessionId) {
            _transferManager.startSession(
              peer: Device(id: 'incoming', alias: 'Peer', platform: DevicePlatform.unknown, lastSeen: DateTime.now()),
              isSender: false,
              route: TransferRoute.lanDirect,
              files: [SharedFileMetadata(id: sessionId, name: fileName, size: totalBytes, mimeType: 'file')],
            );
          }
          final pct = totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : 0.0;
          _transferManager.updateProgress(
            bytesTransferred: receivedBytes,
            progressPercent: pct,
            speedBytesPerSec: 0,
          );
        },
        onFileCompleted: (sessionId, fileName, savedPath, totalBytes) {
          _transferManager.updateProgress(
            bytesTransferred: totalBytes,
            progressPercent: 1.0,
            speedBytesPerSec: 0,
          );
          _transferManager.complete();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Saved: $fileName\nLocation: $savedPath'),
                duration: const Duration(seconds: 4),
              ),
            );
          }
        },
        onTextReceived: (senderAlias, text) {
          if (mounted) {
            setState(() => _receivedMessages.insert(0, '$senderAlias: $text'));
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('$senderAlias: $text'),
                action: SnackBarAction(
                  label: 'Copy',
                  onPressed: () => Clipboard.setData(ClipboardData(text: text)),
                ),
              ),
            );
          }
        },
      );
      await router.initialize();
      _smartRouter = router;

      router.nearbyDevicesStream.listen((peers) {
        if (mounted) setState(() => _discoveredLanPeers = peers);
      });

      router.activeSessionsStream.listen((_) {
        if (mounted) setState(() {});
      });

      _webRtcService.connectionStateStream.listen((state) {
        if (mounted) setState(() => _rtcState = state);
      });

      _webRtcService.receivedTextStream.listen((text) {
        if (mounted) {
          setState(() => _receivedMessages.insert(0, text));
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Received: $text'),
              action: SnackBarAction(
                label: 'Copy',
                onPressed: () => Clipboard.setData(ClipboardData(text: text)),
              ),
            ),
          );
        }
      });
    } catch (e, stack) {
      debugPrint('[InitDeviceError] $e\n$stack');
    }

    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _smartRouter?.dispose();
    _webRtcService.dispose();
    _transferManager.dispose();
    _textShareController.dispose();
    super.dispose();
  }

  Future<void> _pickFiles() async {
    final files = await FilePicker.pickFiles();
    if (files.isNotEmpty) {
      final List<SharedFileMetadata> newFiles = [];
      for (var f in files) {
        final size = f.lengthSync() ?? (await f.length()) ?? 0;
        newFiles.add(
          SharedFileMetadata(
            id: DateTime.now().microsecondsSinceEpoch.toString(),
            name: f.name,
            size: size,
            mimeType: f.extension ?? 'application/octet-stream',
            localPath: f.path,
          ),
        );
      }
      setState(() {
        _selectedFiles.addAll(newFiles);
      });
    }
  }

  Future<void> _sendToDevice(Device target) async {
    final messenger = ScaffoldMessenger.of(context);
    final textToSend = _textShareController.text.trim();

    if (_selectedFiles.isEmpty && textToSend.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Select files or enter text to send!')),
      );
      return;
    }

    if (_smartRouter == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Router initializing, please wait...')),
      );
      return;
    }

    final isLan = !kIsWeb && target.lanIps.isNotEmpty && target.listenPort != null;
    final route = isLan ? TransferRoute.lanDirect : TransferRoute.wanWebRTC;

    if (_selectedFiles.isNotEmpty) {
      final sessionId = 'tx_${DateTime.now().millisecondsSinceEpoch}';
      _transferManager.startSession(
        peer: target,
        isSender: true,
        route: route,
        files: List.from(_selectedFiles),
      );

      final totalBytes = _selectedFiles.fold<int>(0, (sum, f) => sum + f.size);
      int totalSentSoFar = 0;
      bool allSucceeded = true;

      for (final file in _selectedFiles) {
        if (_transferManager.isCancelled) break;
        int fileSent = 0;
        final success = await _smartRouter!.streamFileToDevice(
          targetDevice: target,
          file: file,
          sessionId: sessionId,
          onProgress: (sentBytes) {
            fileSent = sentBytes;
            final overallSent = totalSentSoFar + fileSent;
            final pct = totalBytes > 0 ? (overallSent / totalBytes).clamp(0.0, 1.0) : 1.0;
            _transferManager.updateProgress(
              bytesTransferred: overallSent,
              progressPercent: pct,
              speedBytesPerSec: 0,
            );
          },
        );
        if (!success) {
          allSucceeded = false;
          break;
        }
        totalSentSoFar += file.size;
      }

      if (allSucceeded && !_transferManager.isCancelled) {
        _transferManager.updateProgress(
          bytesTransferred: totalBytes,
          progressPercent: 1.0,
          speedBytesPerSec: 0,
        );
        _transferManager.complete();
        messenger.showSnackBar(
          SnackBar(content: Text('Transferred ${_selectedFiles.length} files to ${target.alias}!')),
        );
        setState(() => _selectedFiles.clear());
      } else if (_transferManager.isCancelled) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Transfer cancelled.')),
        );
      } else {
        _transferManager.fail('Transfer failed. Ensure ${target.alias} is reachable.');
        messenger.showSnackBar(
          SnackBar(content: Text('Failed to transfer files to ${target.alias}!')),
        );
      }
    } else {
      // Send quick text/link
      try {
        final usedRoute = await _smartRouter!.sendText(
          targetDevice: target,
          text: textToSend,
        );
        final routeLabel = usedRoute == TransferRoute.lanDirect ? 'Direct Wi-Fi' : 'WebRTC WAN';
        messenger.showSnackBar(
          SnackBar(content: Text('Sent to ${target.alias} via $routeLabel!')),
        );
        _textShareController.clear();
      } catch (e) {
        messenger.showSnackBar(
          SnackBar(content: Text('Transfer failed: $e')),
        );
      }
    }
  }

  Future<void> _handlePairingToken(String token) async {
    final parsed = PairingPayload.fromBase64String(token.trim());
    if (parsed == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Invalid pairing token!')),
        );
      }
      return;
    }

    final verifiedDevice = await _pairingService.verifyAndExtractDevice(parsed);
    if (verifiedDevice == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Token signature verification failed!')),
        );
      }
      return;
    }

    // 1. Add peer to local trusted devices
    await _keychainService.addTrustedDevice(verifiedDevice);
    final updated = await _keychainService.getTrustedDevices();
    if (mounted) {
      setState(() => _trustedDevices = updated);
    }

    // 2. Perform reciprocal handshake: send local pairing payload back to peer over LAN
    if (_keyBundle != null && _smartRouter != null && verifiedDevice.lanIps.isNotEmpty) {
      final myPayload = await _pairingService.createSignedPairingPayload(
        localDevice: _localDevice,
        keyBundle: _keyBundle!,
      );
      final handshakeOk = await _smartRouter!.sendPairHandshake(
        targetDevice: verifiedDevice,
        payload: myPayload,
      );
      if (handshakeOk) {
        debugPrint('[Pairing] Reciprocal handshake successful with ${verifiedDevice.alias}');
      }
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Paired with ${verifiedDevice.alias}!')),
      );
    }
  }

  void _showPairDeviceModal() async {
    if (_keyBundle == null) return;

    final payload = await _pairingService.createSignedPairingPayload(
      localDevice: _localDevice,
      keyBundle: _keyBundle!,
    );
    final qrData = payload.toBase64String();

    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1E293B),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) {
        final tokenInputController = TextEditingController();

        return Padding(
          padding: EdgeInsets.only(
            left: 24,
            right: 24,
            top: 24,
            bottom: MediaQuery.of(context).viewInsets.bottom + 24,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[700],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Pair a Trusted Device',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Scan this QR code from your phone or paste a pairing token',
                  style: TextStyle(color: Colors.grey, fontSize: 12),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: QrImageView(
                      data: qrData,
                      version: QrVersions.auto,
                      size: 180,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('Copy Pairing Token'),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: qrData));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Pairing token copied!')),
                        );
                      },
                    ),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Theme.of(context).colorScheme.primary,
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                      label: const Text('Scan QR Code with Camera'),
                      onPressed: () async {
                        Navigator.pop(context);
                        final scannedCode = await Navigator.of(context).push<String>(
                          MaterialPageRoute(
                            builder: (_) => const QrScannerScreen(),
                          ),
                        );
                        if (scannedCode != null && scannedCode.isNotEmpty) {
                          await _handlePairingToken(scannedCode);
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                const Divider(),
                const SizedBox(height: 10),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Or Enter Peer Pairing Token:',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: tokenInputController,
                        decoration: const InputDecoration(
                          hintText: 'Paste base64 pairing token...',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      child: const Text('Add'),
                      onPressed: () async {
                        final input = tokenInputController.text.trim();
                        if (input.isNotEmpty) {
                          Navigator.pop(context);
                          await _handlePairingToken(input);
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _verifyFingerprint(Device device) async {
    if (_keyBundle == null || device.x25519PublicKey == null) return;

    final fingerprint = await _cryptoService.computeFingerprint(
      _keyBundle!.x25519PublicKeyBase64,
      device.x25519PublicKey!,
    );

    if (!mounted) return;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: Text('Safety Number: ${device.alias}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Compare this cryptographic safety number with your peer to guarantee zero man-in-the-middle attacks:',
              style: TextStyle(color: Colors.grey, fontSize: 13),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Theme.of(context).colorScheme.primary),
              ),
              child: Text(
                fingerprint,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 2,
                  color: Colors.greenAccent,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Verified'),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveTransferBanner(TransferSession session) {
    final isPaused = session.status == TransferStatus.paused;
    final isCompleted = session.status == TransferStatus.completed;
    final isFailed = session.status == TransferStatus.failed;
    final routeLabel = session.route == TransferRoute.lanDirect ? 'Direct Wi-Fi (LAN)' : 'WebRTC WAN (Internet)';

    final sentMb = (session.transferredBytes / 1024 / 1024).toStringAsFixed(1);
    final totalMb = (session.totalBytes / 1024 / 1024).toStringAsFixed(1);
    final speedMb = (session.transferSpeedBytesPerSec / 1024 / 1024).toStringAsFixed(1);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isCompleted
              ? Colors.greenAccent
              : (isFailed ? Colors.redAccent : Theme.of(context).colorScheme.primary),
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isCompleted
                    ? Icons.check_circle_rounded
                    : (isFailed ? Icons.error_outline_rounded : Icons.sync_rounded),
                color: isCompleted
                    ? Colors.greenAccent
                    : (isFailed ? Colors.redAccent : Colors.amberAccent),
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isCompleted
                          ? 'Transfer Complete!'
                          : (session.isSender
                              ? 'Sending to ${session.peerAlias} ($routeLabel)'
                              : 'Receiving from ${session.peerAlias} ($routeLabel)'),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                    Text(
                      '$sentMb MB / $totalMb MB • $speedMb MB/s (${(session.progressPercent * 100).toStringAsFixed(0)}%)',
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ],
                ),
              ),
              if (!isCompleted && !isFailed) ...[
                IconButton(
                  icon: Icon(isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded, size: 20),
                  tooltip: isPaused ? 'Resume' : 'Pause',
                  onPressed: () {
                    if (isPaused) {
                      _transferManager.resume();
                    } else {
                      _transferManager.pause();
                    }
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded, size: 20, color: Colors.redAccent),
                  tooltip: 'Cancel',
                  onPressed: () => _transferManager.cancel(),
                ),
              ] else ...[
                TextButton(
                  onPressed: () => _transferManager.clearSession(),
                  child: const Text('Dismiss'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: session.progressPercent,
              minHeight: 6,
              backgroundColor: const Color(0xFF0F172A),
              valueColor: AlwaysStoppedAnimation<Color>(
                isCompleted ? Colors.greenAccent : Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = MediaQuery.of(context).size.width >= 768;
    _discoveredLanPeers = _smartRouter?.nearbyLanDevices ?? [];

    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172A),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                Icons.cyclone_rounded,
                color: Theme.of(context).colorScheme.primary,
                size: 24,
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'AetherDrop',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                ),
                Text(
                  _localDevice.alias,
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
          ],
        ),
        actions: [
          _buildConnectionBadge(),
          const SizedBox(width: 16),
        ],
      ),
      body: Column(
        children: [
          if (_transferManager.activeSession != null)
            _buildActiveTransferBanner(_transferManager.activeSession!),
          Expanded(
            child: Row(
              children: [
                if (isDesktop)
                  NavigationRail(
                    backgroundColor: const Color(0xFF0F172A),
                    selectedIndex: _selectedIndex,
                    onDestinationSelected: (index) => setState(() => _selectedIndex = index),
                    labelType: NavigationRailLabelType.all,
                    destinations: const [
                      NavigationRailDestination(
                        icon: Icon(Icons.send_rounded),
                        selectedIcon: Icon(Icons.send_rounded),
                        label: Text('Send'),
                      ),
                      NavigationRailDestination(
                        icon: Icon(Icons.download_rounded),
                        selectedIcon: Icon(Icons.download_rounded),
                        label: Text('Receive'),
                      ),
                      NavigationRailDestination(
                        icon: Icon(Icons.devices_rounded),
                        selectedIcon: Icon(Icons.devices_rounded),
                        label: Text('Devices'),
                      ),
                      NavigationRailDestination(
                        icon: Icon(Icons.settings_rounded),
                        selectedIcon: Icon(Icons.settings_rounded),
                        label: Text('Settings'),
                      ),
                    ],
                  ),
                Expanded(
                  child: IndexedStack(
                    index: _selectedIndex,
                    children: [
                      _buildSendView(),
                      _buildReceiveView(),
                      _buildDevicesView(),
                      _buildSettingsView(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: isDesktop
          ? null
          : NavigationBar(
              selectedIndex: _selectedIndex,
              onDestinationSelected: (index) => setState(() => _selectedIndex = index),
              destinations: const [
                NavigationDestination(icon: Icon(Icons.send_rounded), label: 'Send'),
                NavigationDestination(icon: Icon(Icons.download_rounded), label: 'Receive'),
                NavigationDestination(icon: Icon(Icons.devices_rounded), label: 'Devices'),
                NavigationDestination(icon: Icon(Icons.settings_rounded), label: 'Settings'),
              ],
            ),
    );
  }

  Widget _buildConnectionBadge() {
    Color color;
    String label;
    switch (_rtcState) {
      case WebRtcConnectionState.connected:
        color = Colors.greenAccent;
        label = 'P2P Active';
        break;
      case WebRtcConnectionState.connecting:
        color = Colors.amberAccent;
        label = 'Handshaking...';
        break;
      case WebRtcConnectionState.failed:
        color = Colors.redAccent;
        label = 'Offline';
        break;
      case WebRtcConnectionState.disconnected:
        color = Colors.blueAccent;
        label = 'Wi-Fi Radar Online';
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(radius: 4, backgroundColor: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  void _showDirectIpConnectDialog() {
    final ipController = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Connect by IP Address'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Enter the local IP address of your peer device (useful across Wi-Fi / Ethernet subnets):',
              style: TextStyle(color: Colors.grey, fontSize: 13),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: ipController,
              decoration: const InputDecoration(
                labelText: 'Peer IP Address',
                hintText: 'e.g. 10.5.44.173 or 10.5.26.17',
                border: OutlineInputBorder(),
              ),
              keyboardType: TextInputType.datetime,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              final ip = ipController.text.trim();
              if (ip.isNotEmpty) {
                Navigator.pop(context);
                final messenger = ScaffoldMessenger.of(context);
                messenger.showSnackBar(
                  SnackBar(content: Text('Connecting to $ip:53317...')),
                );
                final dev = await _smartRouter?.probeAndConnectIp(ip);
                if (dev != null) {
                  messenger.showSnackBar(
                    SnackBar(content: Text('Connected to ${dev.alias} at $ip!')),
                  );
                } else {
                  messenger.showSnackBar(
                    SnackBar(content: Text('Could not reach device at $ip:53317. Verify the IP and ensure AetherDrop is open.')),
                  );
                }
              }
            },
            child: const Text('Connect'),
          ),
        ],
      ),
    );
  }

  Widget _buildSendView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. Nearby Wi-Fi Radar
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.radar_rounded, color: Colors.blueAccent, size: 20),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Nearby Devices (LAN Direct)',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Chip(
                        label: Text(
                          '${_discoveredLanPeers.length} Found',
                          style: const TextStyle(fontSize: 11, color: Colors.greenAccent),
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                  if (_localDevice.lanIps.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 4),
                      child: Row(
                        children: [
                          Icon(Icons.wifi_rounded, size: 14, color: Colors.grey[400]),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Your IP: ${_localDevice.lanIps.join(", ")}',
                              style: TextStyle(color: Colors.grey[400], fontSize: 12),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                            ),
                            icon: const Icon(Icons.add_link_rounded, size: 16),
                            label: const Text('Connect by IP', style: TextStyle(fontSize: 12)),
                            onPressed: _showDirectIpConnectDialog,
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  if (_discoveredLanPeers.isEmpty)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 20),
                      child: const Column(
                        children: [
                          CircularProgressIndicator(strokeWidth: 2),
                          SizedBox(height: 12),
                          Text(
                            'Scanning local network via mDNS & UDP beacon...',
                            style: TextStyle(color: Colors.grey, fontSize: 12),
                          ),
                        ],
                      ),
                    )
                  else
                    ListView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: _discoveredLanPeers.length,
                      itemBuilder: (context, index) {
                        final peer = _discoveredLanPeers[index];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            backgroundColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.2),
                            child: Icon(_getPlatformIcon(peer.platform), size: 20),
                          ),
                          title: Text(peer.alias, style: const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text(
                            '${peer.lanIps.join(", ")} • 100+ MB/s Direct',
                            style: const TextStyle(color: Colors.greenAccent, fontSize: 11),
                          ),
                          trailing: ElevatedButton.icon(
                            icon: const Icon(Icons.send_rounded, size: 14),
                            label: const Text('Send'),
                            onPressed: () => _sendToDevice(peer),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),

          // 2. Drag and Drop Zone
          InkWell(
            onTap: _pickFiles,
            borderRadius: BorderRadius.circular(16),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.4),
                  width: 2,
                  style: BorderStyle.solid,
                ),
              ),
              child: Column(
                children: [
                  Icon(
                    Icons.cloud_upload_outlined,
                    size: 44,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Drop files here or tap to select',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Unlimited size • Fast LAN HTTP/2 or WebRTC WAN',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          // Selected Files List
          if (_selectedFiles.isNotEmpty) ...[
            Text(
              'Selected Files (${_selectedFiles.length})',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            const SizedBox(height: 8),
            ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _selectedFiles.length,
              itemBuilder: (context, index) {
                final file = _selectedFiles[index];
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: const Icon(Icons.insert_drive_file_outlined),
                    title: Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${(file.size / 1024 / 1024).toStringAsFixed(2)} MB'),
                    trailing: IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setState(() => _selectedFiles.removeAt(index)),
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: 16),
          ],

          // Quick Text & Link Sharing
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Share Text or Link',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _textShareController,
                          decoration: const InputDecoration(
                            hintText: 'Paste a link, note, or code snippet...',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      ElevatedButton.icon(
                        icon: const Icon(Icons.send_rounded, size: 16),
                        label: const Text('Beam'),
                        onPressed: () async {
                          final textToSend = _textShareController.text.trim();
                          if (textToSend.isNotEmpty) {
                            final messenger = ScaffoldMessenger.of(context);
                            try {
                              await _webRtcService.sendText(textToSend);
                              _textShareController.clear();
                              messenger.showSnackBar(
                                const SnackBar(content: Text('Beam dispatched!')),
                              );
                            } catch (e) {
                              messenger.showSnackBar(
                                SnackBar(content: Text('Not connected: $e')),
                              );
                            }
                          }
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReceiveView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Local Wi-Fi Receiver Banner
          const Card(
            child: ListTile(
              leading: Icon(Icons.wifi_tethering_rounded, color: Colors.greenAccent),
              title: Text('Local Wi-Fi Server Active'),
              subtitle: Text('Port 53317 • Ready to receive from any nearby device'),
              trailing: Chip(label: Text('LAN Ready', style: TextStyle(color: Colors.greenAccent, fontSize: 11))),
            ),
          ),
          const SizedBox(height: 20),

          // Ad-hoc 6-digit PIN Card (For Internet/WAN transfers)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text(
                        'Receive from Internet (WAN)',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                      ),
                      IconButton(
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        tooltip: 'Generate new PIN',
                        onPressed: () {
                          setState(() {
                            _adHocPin = _pairingService.generateAdHocPin();
                          });
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Share this 6-digit PIN with a remote sender on a different network',
                    style: TextStyle(color: Colors.grey, fontSize: 12),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Theme.of(context).colorScheme.primary),
                    ),
                    child: Text(
                      _adHocPin,
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),

          // Received Messages / Links / Files
          Text(
            'Received Items (${_receivedMessages.length})',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          const SizedBox(height: 12),
          if (_receivedMessages.isEmpty)
            const Center(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Text('Waiting for incoming transfers...', style: TextStyle(color: Colors.grey)),
              ),
            )
          else
            ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _receivedMessages.length,
              itemBuilder: (context, index) {
                final msg = _receivedMessages[index];
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: const Icon(Icons.link_rounded),
                    title: Text(msg),
                    trailing: IconButton(
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: msg));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Copied to clipboard!')),
                        );
                      },
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildDevicesView() {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Row(
          children: [
            const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Trusted Devices Mesh',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 4),
                Text(
                  'Paired with permanent E2EE keys. Send with 1 tap.',
                  style: TextStyle(color: Colors.grey, fontSize: 12),
                ),
              ],
            ),
            const Spacer(),
            ElevatedButton.icon(
              icon: const Icon(Icons.qr_code_scanner_rounded, size: 16),
              label: const Text('Pair Device'),
              onPressed: _showPairDeviceModal,
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (_trustedDevices.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                children: [
                  Icon(Icons.shield_outlined, size: 48, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 12),
                  const Text(
                    'No Trusted Devices Yet',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Pair your phone, laptop, or a friend’s computer to send files without entering codes every time.',
                    style: TextStyle(color: Colors.grey, fontSize: 12),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.add_link_rounded, size: 16),
                    label: const Text('Pair Device Now'),
                    onPressed: _showPairDeviceModal,
                  ),
                ],
              ),
            ),
          )
        else
          ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _trustedDevices.length,
            itemBuilder: (context, index) {
              final device = _trustedDevices[index];
              return Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.2),
                    child: Icon(_getPlatformIcon(device.platform), size: 20),
                  ),
                  title: Row(
                    children: [
                      Text(device.alias, style: const TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(width: 8),
                      const Icon(Icons.verified_user_rounded, color: Colors.greenAccent, size: 16),
                    ],
                  ),
                  subtitle: const Text('E2EE Trusted • Ready to receive'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.fingerprint_rounded, size: 20),
                        tooltip: 'Verify Safety Number',
                        onPressed: () => _verifyFingerprint(device),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline_rounded, size: 20, color: Colors.redAccent),
                        tooltip: 'Unpair',
                        onPressed: () async {
                          await _keychainService.removeTrustedDevice(device.id);
                          final updated = await _keychainService.getTrustedDevices();
                          setState(() => _trustedDevices = updated);
                        },
                      ),
                      const SizedBox(width: 4),
                      ElevatedButton(
                        onPressed: () => _sendToDevice(device),
                        child: const Text('Send'),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildSettingsView() {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text(
          'Settings & Network Profile',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 16),
        Card(
          child: Column(
            children: [
              ListTile(
                title: const Text('Device Alias'),
                subtitle: Text(_localDevice.alias),
                trailing: const Icon(Icons.edit, size: 18),
                onTap: () async {
                  final editController = TextEditingController(text: _localDevice.alias);
                  showDialog(
                    context: context,
                    builder: (context) => AlertDialog(
                      backgroundColor: const Color(0xFF1E293B),
                      title: const Text('Edit Device Alias'),
                      content: TextField(
                        controller: editController,
                        decoration: const InputDecoration(border: OutlineInputBorder()),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Cancel'),
                        ),
                        ElevatedButton(
                          onPressed: () async {
                            final newName = editController.text.trim();
                            if (newName.isNotEmpty) {
                              await _keychainService.saveAlias(newName);
                              if (context.mounted) {
                                Navigator.pop(context);
                                _initDeviceAndRouter();
                              }
                            }
                          },
                          child: const Text('Save'),
                        ),
                      ],
                    ),
                  );
                },
              ),
              const Divider(height: 1),
              SwitchListTile(
                title: const Text('Local Network Discovery (mDNS & Beacon)'),
                subtitle: const Text('Automatic zero-config discovery on same Wi-Fi'),
                value: true,
                onChanged: (val) {},
              ),
              const Divider(height: 1),
              ListTile(
                title: const Text('Local Device Identity Fingerprint'),
                subtitle: Text(
                  _keyBundle != null
                      ? 'X25519: ${_keyBundle!.x25519PublicKeyBase64.substring(0, 16)}...'
                      : 'Generating...',
                ),
                trailing: const Chip(
                  label: Text('E2EE Active', style: TextStyle(color: Colors.greenAccent, fontSize: 11)),
                ),
              ),
              const Divider(height: 1),
              const ListTile(
                title: Text('STUN Traversal Engine'),
                subtitle: Text('Google Public STUN (stun.l.google.com:19302)'),
                trailing: Chip(
                  label: Text('Free', style: TextStyle(color: Colors.greenAccent, fontSize: 11)),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const Text(
          'File Storage & Transfers',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 16),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.folder_open_rounded, color: Color(0xFF6366F1)),
                title: const Text('Save Received Files To'),
                subtitle: Text(
                  _currentDownloadDir.isNotEmpty ? _currentDownloadDir : 'Default Downloads Directory',
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: ElevatedButton.icon(
                  icon: const Icon(Icons.edit_location_alt_rounded, size: 16),
                  label: const Text('Change'),
                  onPressed: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    final selectedPath = await FilePicker.getDirectoryPath();
                    if (selectedPath != null && selectedPath.isNotEmpty) {
                      await _keychainService.saveDownloadDirectory(selectedPath);
                      if (mounted) {
                        setState(() => _currentDownloadDir = selectedPath);
                        messenger.showSnackBar(
                          SnackBar(content: Text('Download location updated: $selectedPath')),
                        );
                      }
                    }
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  IconData _getPlatformIcon(DevicePlatform platform) {
    switch (platform) {
      case DevicePlatform.windows:
        return Icons.desktop_windows_rounded;
      case DevicePlatform.macos:
        return Icons.laptop_mac_rounded;
      case DevicePlatform.linux:
        return Icons.terminal_rounded;
      case DevicePlatform.android:
        return Icons.phone_android_rounded;
      case DevicePlatform.ios:
        return Icons.phone_iphone_rounded;
      case DevicePlatform.web:
        return Icons.language_rounded;
      case DevicePlatform.unknown:
        return Icons.devices_other_rounded;
    }
  }
}
