import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:android_file_picker/android_file_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'core/models/device.dart';
import 'core/models/file_metadata.dart';
import 'core/models/received_item.dart';
import 'core/models/transfer_session.dart';
import 'core/crypto/crypto_service.dart';
import 'core/storage/keychain_service.dart';
import 'features/identity/pairing_service.dart';
import 'features/identity/qr_scanner_screen.dart';
import 'features/transfer/transfer_manager.dart';
import 'network/lan/local_server.dart';
import 'network/smart_router.dart';
import 'network/webrtc_service.dart';

final ValueNotifier<ThemeMode> themeModeNotifier = ValueNotifier<ThemeMode>(ThemeMode.dark);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final keychain = KeychainService();
  final savedTheme = await keychain.getThemeMode();
  themeModeNotifier.value = savedTheme;
  runApp(const AetherDropApp());
}

class AetherDropApp extends StatelessWidget {
  const AetherDropApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (context, currentMode, _) {
        return MaterialApp(
          title: 'AetherDrop',
          debugShowCheckedModeBanner: false,
          themeMode: currentMode,
          theme: _buildLightTheme(),
          darkTheme: _buildDarkTheme(),
          home: const AetherDropHomeScreen(),
        );
      },
    );
  }

  static ThemeData _buildLightTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF4F46E5), // Rich Indigo
        brightness: Brightness.light,
        surface: Colors.white,
      ),
      scaffoldBackgroundColor: const Color(0xFFF8FAFC), // Slate 50
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFFF8FAFC),
        foregroundColor: Color(0xFF0F172A),
        elevation: 0,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        showCloseIcon: true,
        closeIconColor: Colors.white,
        dismissDirection: DismissDirection.horizontal,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Color(0xFF4F46E5), width: 1.5),
        ),
        backgroundColor: const Color(0xFF0F172A),
        contentTextStyle: const TextStyle(
          color: Colors.white,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
        actionTextColor: const Color(0xFF818CF8),
      ),
      cardTheme: CardThemeData(
        color: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFFE2E8F0), width: 1.2),
        ),
      ),
      navigationBarTheme: const NavigationBarThemeData(
        backgroundColor: Colors.white,
        indicatorColor: Color(0xFFE0E7FF),
        elevation: 2,
      ),
    );
  }

  static ThemeData _buildDarkTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF6366F1), // Celestial Indigo
        brightness: Brightness.dark,
      ),
      scaffoldBackgroundColor: const Color(0xFF0F172A), // Deep Slate
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFF0F172A),
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        showCloseIcon: true,
        closeIconColor: Colors.white,
        dismissDirection: DismissDirection.horizontal,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Color(0xFF6366F1), width: 1.5),
        ),
        backgroundColor: const Color(0xFF1E293B),
        contentTextStyle: const TextStyle(
          color: Colors.white,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
        actionTextColor: const Color(0xFF818CF8),
      ),
      cardTheme: CardThemeData(
        color: const Color(0xFF1E293B),
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFF334155), width: 1),
        ),
      ),
      navigationBarTheme: const NavigationBarThemeData(
        backgroundColor: Color(0xFF0F172A),
        indicatorColor: Color(0xFF312E81),
      ),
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
  final List<ReceivedItem> _receivedItems = [];
  WebRtcConnectionState _rtcState = WebRtcConnectionState.disconnected;
  List<Device> _discoveredLanPeers = [];

  static const _shareChannel = MethodChannel('app.aetherdrop/share_intent');

  void _initShareIntentReceiver() {
    if (kIsWeb || !Platform.isAndroid) return;

    _shareChannel.setMethodCallHandler((call) async {
      if (call.method == 'onSharedData') {
        final data = call.arguments;
        if (data is Map) {
          _handleIncomingSharedData(Map<String, dynamic>.from(data));
        }
      }
    });

    _checkInitialShareIntent();
  }

  Future<void> _checkInitialShareIntent() async {
    try {
      final dynamic data = await _shareChannel.invokeMethod('getInitialSharedData');
      if (data != null && data is Map) {
        _handleIncomingSharedData(Map<String, dynamic>.from(data));
      }
    } catch (e) {
      debugPrint('[ShareIntent] Error getting initial share data: $e');
    }
  }

  void _handleIncomingSharedData(Map<String, dynamic> data) {
    final rawFiles = data['files'] as List<dynamic>?;
    final text = data['text'] as String?;

    bool hasChanges = false;
    int filesAdded = 0;

    if (rawFiles != null && rawFiles.isNotEmpty) {
      final List<SharedFileMetadata> staged = [];
      for (final raw in rawFiles) {
        if (raw is Map) {
          final path = raw['path'] as String?;
          final name = raw['name'] as String? ?? 'shared_file';
          final size = (raw['size'] as num?)?.toInt() ?? 0;
          final mimeType = raw['mimeType'] as String? ?? 'application/octet-stream';

          if (path != null && path.isNotEmpty) {
            if (!_selectedFiles.any((f) => f.localPath == path)) {
              staged.add(
                SharedFileMetadata(
                  id: '${DateTime.now().microsecondsSinceEpoch}_$filesAdded',
                  name: name,
                  size: size,
                  mimeType: mimeType,
                  localPath: path,
                ),
              );
              filesAdded++;
            }
          }
        }
      }

      if (staged.isNotEmpty) {
        setState(() {
          _selectedFiles.addAll(staged);
          _selectedIndex = 0;
        });
        hasChanges = true;
      }
    }

    if (text != null && text.trim().isNotEmpty) {
      setState(() {
        if (_textShareController.text.trim().isNotEmpty) {
          if (!_textShareController.text.contains(text.trim())) {
            _textShareController.text = '${_textShareController.text.trim()}\n${text.trim()}';
          }
        } else {
          _textShareController.text = text.trim();
        }
        _selectedIndex = 0;
      });
      hasChanges = true;
    }

    if (hasChanges && mounted) {
      if (filesAdded > 0 && text != null && text.trim().isNotEmpty) {
        _showNotification('$filesAdded file(s) and text staged for sending');
      } else if (filesAdded > 0) {
        _showNotification('$filesAdded file(s) staged from external app');
      } else if (text != null && text.trim().isNotEmpty) {
        _showNotification('Text staged from external app');
      }
    }
  }

  void _showNotification(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryColor = Theme.of(context).colorScheme.primary;

    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          message,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        duration: const Duration(seconds: 3),
        showCloseIcon: true,
        closeIconColor: Colors.white,
        backgroundColor: isDark ? const Color(0xFF1E293B) : const Color(0xFF0F172A),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: primaryColor, width: 1.5),
        ),
        action: action,
      ),
    );
  }

  Future<void> _openUrl(String urlString) async {
    final uri = Uri.tryParse(urlString);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      try {
        final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!launched && mounted) {
          _showNotification('Could not open link: $urlString');
        }
      } catch (e) {
        if (mounted) {
          _showNotification('Error opening link: $e');
        }
      }
    }
  }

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
      if (Platform.isIOS) {
        // Exposed directly in the Apple Files app when UIFileSharingEnabled is true.
        final appDir = await getApplicationDocumentsDirectory();
        return appDir.path;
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
    _initShareIntentReceiver();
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
        reciprocalPayloadProvider: () async {
          return await _pairingService.createSignedPairingPayload(
            localDevice: _localDevice,
            keyBundle: _keyBundle!,
          );
        },
        onPairHandshake: (payload) async {
          final verified = await _pairingService.verifyAndExtractDevice(payload);
          if (verified != null) {
            final alreadyTrusted = _trustedDevices.any((d) => d.id == verified.id);
            await _keychainService.addTrustedDevice(verified);
            final updated = await _keychainService.getTrustedDevices();
            if (mounted) {
              setState(() => _trustedDevices = updated);
              if (!alreadyTrusted) {
                _showNotification('Paired with ${verified.alias}!');
              }
            }
            return !alreadyTrusted;
          }
          return false;
        },
        onFileProgress: (
          sessionId,
          fileName,
          receivedBytes,
          totalBytes, {
          int fileIndex = 0,
          int totalFiles = 1,
          int batchOffsetBytes = 0,
          int batchTotalBytes = 0,
        }) {
          final effectiveTotal = batchTotalBytes > 0 ? batchTotalBytes : totalBytes;
          if (_transferManager.activeSession == null ||
              _transferManager.activeSession?.sessionId != sessionId) {
            _transferManager.startSession(
              sessionId: sessionId,
              peer: Device(id: 'incoming', alias: 'Peer', platform: DevicePlatform.unknown, lastSeen: DateTime.now()),
              isSender: false,
              route: TransferRoute.lanDirect,
              overrideTotalBytes: effectiveTotal,
              overrideTotalFiles: totalFiles,
              currentFileName: fileName,
              files: [SharedFileMetadata(id: sessionId, name: fileName, size: effectiveTotal, mimeType: 'file')],
            );
          }
          final pct = effectiveTotal > 0 ? (receivedBytes / effectiveTotal).clamp(0.0, 1.0) : 0.0;
          _transferManager.updateProgress(
            bytesTransferred: receivedBytes,
            progressPercent: pct,
            totalBytes: effectiveTotal,
            currentFileIndex: fileIndex,
            totalFilesCount: totalFiles,
            currentFileName: fileName,
          );
        },
        onFileCompleted: (
          sessionId,
          fileName,
          savedPath,
          totalBytes, {
          int fileIndex = 0,
          int totalFiles = 1,
          int batchOffsetBytes = 0,
          int batchTotalBytes = 0,
        }) {
          final isBatchDone = (fileIndex + 1) >= totalFiles;
          final effectiveTotal = batchTotalBytes > 0 ? batchTotalBytes : totalBytes;
          final cumulativeCompleted = batchOffsetBytes > 0 ? batchOffsetBytes : totalBytes;
          final pct = effectiveTotal > 0 ? (cumulativeCompleted / effectiveTotal).clamp(0.0, 1.0) : 1.0;

          _transferManager.updateProgress(
            bytesTransferred: cumulativeCompleted,
            progressPercent: isBatchDone ? 1.0 : pct,
            totalBytes: effectiveTotal,
            currentFileIndex: fileIndex,
            totalFilesCount: totalFiles,
            currentFileName: fileName,
            forceNotify: true,
          );
          if (isBatchDone) {
            _transferManager.complete();
          }
          if (mounted) {
            final item = ReceivedItem(
              id: 'file_${DateTime.now().microsecondsSinceEpoch}',
              senderAlias: 'Peer',
              content: savedPath,
              fileName: fileName,
              fileSize: totalBytes,
              type: ReceivedItemType.file,
            );
            setState(() => _receivedItems.insert(0, item));
            if (isBatchDone) {
              _showNotification(
                totalFiles > 1
                    ? 'Received all $totalFiles files!'
                    : 'Saved: $fileName\nLocation: $savedPath',
              );
            }
          }
        },
        onTextReceived: (senderAlias, text) {
          if (mounted) {
            final hasUrl = ReceivedItem.extractUrl(text) != null;
            final item = ReceivedItem(
              id: 'msg_${DateTime.now().millisecondsSinceEpoch}',
              senderAlias: senderAlias,
              content: text,
              type: hasUrl ? ReceivedItemType.link : ReceivedItemType.text,
            );
            setState(() => _receivedItems.insert(0, item));
            _showNotification(
              '$senderAlias: $text',
              action: SnackBarAction(
                label: 'Copy',
                onPressed: () => Clipboard.setData(ClipboardData(text: text)),
              ),
            );
          }
        },
      );
      await router.initialize();
      _smartRouter = router;
      router.listenToPin(_adHocPin);

      router.nearbyDevicesStream.listen((peers) {
        if (mounted) setState(() => _discoveredLanPeers = peers);
      });

      router.activeSessionsStream.listen((_) {
        if (mounted) setState(() {});
      });

      router.webRtcService.connectionStateStream.listen((state) {
        if (mounted) setState(() => _rtcState = state);
      });
    } catch (e, stack) {
      debugPrint('[InitDeviceError] $e\n$stack');
    }

    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _smartRouter?.dispose();
    _transferManager.dispose();
    _textShareController.dispose();
    super.dispose();
  }

  Future<void> _pickFiles() async {
    final files = await FilePicker.pickFiles(
      androidOptions: const FilePickerAndroidOptions(
        safOptions: AndroidSAFOptions(
          grant: AndroidSAFGrant.transient,
          accessMode: AndroidSAFAccessMode.readOnly,
          persistGrant: false,
          copyToCache: false,
        ),
      ),
    );
    if (files.isNotEmpty) {
      final List<SharedFileMetadata> newFiles = [];
      int addedBytes = 0;
      for (var f in files) {
        final Uint8List? bytes = kIsWeb ? await f.readAsBytes() : null;
        final int size = kIsWeb
            ? (bytes?.length ?? (await f.length()) ?? 0)
            : (f.lengthSync() ?? (await f.length()) ?? 0);
        addedBytes += size;
        newFiles.add(
          SharedFileMetadata(
            id: '${DateTime.now().microsecondsSinceEpoch}_${newFiles.length}',
            name: f.name,
            size: size,
            mimeType: f.extension ?? 'application/octet-stream',
            localPath: kIsWeb ? null : f.path,
            bytes: bytes,
          ),
        );
      }
      setState(() {
        _selectedFiles.addAll(newFiles);
      });
      _showNotification('Staged ${newFiles.length} file(s) (${_formatBytes(addedBytes)})');
    }
  }

  Future<void> _sendToDevice(Device target) async {
    final messenger = ScaffoldMessenger.of(context);
    final textToSend = _textShareController.text.trim();

    if (_selectedFiles.isEmpty && textToSend.isEmpty) {
      _showNotification('Select files or enter text to send!');
      return;
    }

    if (_smartRouter == null) {
      _showNotification('Router initializing, please wait...');
      return;
    }

    final isLan = !kIsWeb && target.lanIps.isNotEmpty && target.listenPort != null;
    final route = isLan ? TransferRoute.lanDirect : TransferRoute.wanWebRTC;

    if (_selectedFiles.isNotEmpty) {
      final sessionId = 'tx_${DateTime.now().millisecondsSinceEpoch}';
      final totalFiles = _selectedFiles.length;
      final totalBytes = _selectedFiles.fold<int>(0, (sum, f) => sum + f.size);
      _transferManager.startSession(
        sessionId: sessionId,
        peer: target,
        isSender: true,
        route: route,
        files: List.from(_selectedFiles),
        overrideTotalBytes: totalBytes,
        overrideTotalFiles: totalFiles,
      );

      int totalSentSoFar = 0;
      bool allSucceeded = true;

      for (int i = 0; i < totalFiles; i++) {
        final file = _selectedFiles[i];
        if (_transferManager.isCancelled) break;
        int fileSent = 0;
        final success = await _smartRouter!.streamFileToDevice(
          targetDevice: target,
          file: file,
          sessionId: sessionId,
          fileIndex: i,
          totalFiles: totalFiles,
          batchOffsetBytes: totalSentSoFar,
          batchTotalBytes: totalBytes,
          onProgress: (sentBytes) {
            fileSent = sentBytes;
            final overallSent = totalSentSoFar + fileSent;
            final pct = totalBytes > 0 ? (overallSent / totalBytes).clamp(0.0, 1.0) : 1.0;
            _transferManager.updateProgress(
              bytesTransferred: overallSent,
              progressPercent: pct,
              currentFileIndex: i,
              totalFilesCount: totalFiles,
              currentFileName: file.name,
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
          currentFileIndex: totalFiles - 1,
          totalFilesCount: totalFiles,
          forceNotify: true,
        );
        _transferManager.complete();
        _showNotification('Transferred $totalFiles files to ${target.alias}!');
        setState(() => _selectedFiles.clear());
      } else if (_transferManager.isCancelled) {
        _showNotification('Transfer cancelled.');
      } else {
        _transferManager.fail('Transfer failed. Ensure ${target.alias} is reachable.');
        _showNotification('Failed to transfer files to ${target.alias}!');
      }
    } else {
      // Send quick text/link
      try {
        final usedRoute = await _smartRouter!.sendText(
          targetDevice: target,
          text: textToSend,
        );
        final routeLabel = usedRoute == TransferRoute.lanDirect ? 'Direct Wi-Fi' : 'WebRTC WAN';
        _showNotification('Sent to ${target.alias} via $routeLabel!');
        _textShareController.clear();
      } catch (e) {
        _showNotification('Transfer failed: $e');
      }
    }
  }

  Future<void> _beamText() async {
    HapticFeedback.lightImpact();
    final textToSend = _textShareController.text.trim();
    if (textToSend.isEmpty) {
      _showNotification('Please enter or paste text to beam!');
      return;
    }

    // 1. If WebRTC is already connected on SmartRouter, beam immediately over WebRTC
    final activeRtc = _smartRouter?.webRtcService;
    if (activeRtc != null && activeRtc.isConnected) {
      try {
        await activeRtc.sendText(textToSend);
        _textShareController.clear();
        _showNotification('Beam dispatched via WebRTC!');
        return;
      } catch (_) {}
    }

    if (_smartRouter == null) {
      _showNotification('Router initializing, please wait...');
      return;
    }

    // 2. Gather available devices (nearby LAN peers + trusted mesh devices)
    final deviceMap = <String, Device>{};
    for (final dev in _discoveredLanPeers) {
      deviceMap[dev.id] = dev;
    }
    for (final dev in _trustedDevices) {
      deviceMap[dev.id] = dev;
    }
    final allDevices = deviceMap.values.toList();

    // Case A: Exactly 1 device available -> Beam directly to it!
    if (allDevices.length == 1) {
      final target = allDevices.first;
      try {
        final usedRoute = await _smartRouter!.sendText(
          targetDevice: target,
          text: textToSend,
        );
        _textShareController.clear();
        final routeLabel = usedRoute == TransferRoute.lanDirect ? 'Direct Wi-Fi' : 'WebRTC WAN';
        _showNotification('Beamed to ${target.alias} via $routeLabel!');
      } catch (e) {
        _showNotification('Beam failed: $e');
      }
      return;
    }

    // Case B: Multiple devices available -> Show quick selector modal
    if (allDevices.length > 1) {
      showModalBottomSheet(
        context: context,
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (sheetContext) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Select Destination Device',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
              const SizedBox(height: 8),
              const Text(
                'Choose which device to beam this text or link to:',
                style: TextStyle(color: Colors.grey, fontSize: 12),
              ),
              const SizedBox(height: 16),
              ...allDevices.map(
                (dev) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.2),
                    child: Icon(_getPlatformIcon(dev.platform), size: 20),
                  ),
                  title: Text(dev.alias, style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(
                    dev.lanIps.isNotEmpty ? 'LAN: ${dev.lanIps.first}' : 'Trusted Peer',
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                  trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 14),
                  onTap: () async {
                    Navigator.pop(sheetContext);
                    try {
                      final usedRoute = await _smartRouter!.sendText(
                        targetDevice: dev,
                        text: textToSend,
                      );
                      _textShareController.clear();
                      final routeLabel = usedRoute == TransferRoute.lanDirect ? 'Direct Wi-Fi' : 'WebRTC WAN';
                      _showNotification('Beamed to ${dev.alias} via $routeLabel!');
                    } catch (e) {
                      _showNotification('Beam failed: $e');
                    }
                  },
                ),
              ),
            ],
          ),
        ),
      );
      return;
    }

    // Case C: No devices detected yet -> Prompt to send via 6-Digit PIN or connect
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        title: const Text('Beam to Peer'),
        content: Text(
          kIsWeb
              ? 'No paired device is active yet.\n\nEnter the receiver’s 6-digit PIN to beam this text/link directly via WebRTC, or pair a device in the Devices tab.'
              : 'No nearby or trusted device is connected yet.\n\nBeam directly using a 6-digit PIN, or connect to your peer using "Connect by IP" or "Pair Device".',
          style: const TextStyle(fontSize: 13, color: Colors.grey),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          if (!kIsWeb)
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _showDirectIpConnectDialog();
              },
              child: const Text('Connect by IP'),
            ),
          ElevatedButton.icon(
            icon: const Icon(Icons.pin_rounded, size: 16),
            label: const Text('Beam via PIN'),
            onPressed: () {
              Navigator.pop(dialogContext);
              _showBeamTextByPinDialog(textToSend);
            },
          ),
        ],
      ),
    );
  }

  void _showBeamTextByPinDialog(String textToSend) {
    final pinController = TextEditingController();
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        title: const Text('Beam Text / Link via PIN'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Enter the 6-digit PIN displayed on the receiver’s Receive tab:',
              style: TextStyle(color: Colors.grey, fontSize: 13),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: pinController,
              decoration: const InputDecoration(
                labelText: '6-Digit Receiver PIN',
                hintText: 'e.g. 117977',
                border: OutlineInputBorder(),
              ),
              keyboardType: TextInputType.number,
              style: const TextStyle(fontSize: 20, letterSpacing: 2, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.send_rounded, size: 16),
            label: const Text('Beam Now'),
            onPressed: () async {
              final pin = pinController.text.trim();
              if (pin.isEmpty || _smartRouter == null) return;
              Navigator.pop(dialogContext);
              _showNotification('Beaming to PIN $pin...');
              final ok = await _smartRouter!.sendTextToPin(pin: pin, text: textToSend);
              if (ok) {
                _textShareController.clear();
                _showNotification('Beamed to PIN $pin!');
              } else {
                _showNotification('Failed to reach PIN $pin. Check PIN and try again.');
              }
            },
          ),
        ],
      ),
    );
  }

  Future<void> _sendToPin(String pin) async {
    final cleanPin = pin.replaceAll(RegExp(r'\s+|-'), '');

    if (_selectedFiles.isEmpty) {
      _showNotification('Please select files to send first!');
      return;
    }

    if (_smartRouter == null) {
      _showNotification('Router initializing, please wait...');
      return;
    }

    final dummyPeer = Device(
      id: 'pin_$cleanPin',
      alias: 'Remote Receiver (PIN $pin)',
      platform: DevicePlatform.unknown,
      lastSeen: DateTime.now(),
    );

    final sessionId = 'pin_tx_${DateTime.now().millisecondsSinceEpoch}';
    final totalFiles = _selectedFiles.length;
    final totalBytes = _selectedFiles.fold<int>(0, (sum, f) => sum + f.size);
    _transferManager.startSession(
      sessionId: sessionId,
      peer: dummyPeer,
      isSender: true,
      route: TransferRoute.wanWebRTC,
      files: List.from(_selectedFiles),
      overrideTotalBytes: totalBytes,
      overrideTotalFiles: totalFiles,
    );

    _showNotification('Connecting to PIN $pin via WebRTC Signaling Relay...');

    int totalSentSoFar = 0;
    bool allSucceeded = true;

    for (int i = 0; i < totalFiles; i++) {
      final file = _selectedFiles[i];
      if (_transferManager.isCancelled) break;
      int fileSent = 0;
      final success = await _smartRouter!.streamFileToPin(
        pin: cleanPin,
        file: file,
        sessionId: sessionId,
        fileIndex: i,
        totalFiles: totalFiles,
        batchOffsetBytes: totalSentSoFar,
        batchTotalBytes: totalBytes,
        onProgress: (sentBytes) {
          fileSent = sentBytes;
          final overallSent = totalSentSoFar + fileSent;
          final pct = totalBytes > 0 ? (overallSent / totalBytes).clamp(0.0, 1.0) : 1.0;
          _transferManager.updateProgress(
            bytesTransferred: overallSent,
            progressPercent: pct,
            currentFileIndex: i,
            totalFilesCount: totalFiles,
            currentFileName: file.name,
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
        currentFileIndex: totalFiles - 1,
        totalFilesCount: totalFiles,
        forceNotify: true,
      );
      _transferManager.complete();
      _showNotification('Transferred $totalFiles files to Receiver via Internet!');
      setState(() => _selectedFiles.clear());
    } else if (_transferManager.isCancelled) {
      _showNotification('Transfer cancelled.');
    } else {
      _transferManager.fail('Could not connect to PIN $pin. Ensure receiver is ready.');
      _showNotification('Transfer to PIN $pin failed. Verify PIN and ensure receiver is open.');
    }
  }

  void _showSendByPinDialog() async {
    if (_selectedFiles.isEmpty) {
      _showNotification('Please select files to send first!');
      await _pickFiles();
      if (_selectedFiles.isEmpty) return;
    }

    if (!mounted) return;
    final pinController = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Theme.of(context).colorScheme.surface,
        title: const Text('Send via 6-Digit PIN'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Enter the 6-digit PIN displayed on the receiver device (e.g. 117 - 977 or 117977 - spaces/hyphens are ignored):',
              style: TextStyle(color: Colors.grey, fontSize: 13),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: pinController,
              decoration: const InputDecoration(
                labelText: '6-Digit Receiver PIN',
                hintText: 'e.g. 117 - 977 or 117977',
                border: OutlineInputBorder(),
              ),
              keyboardType: TextInputType.number,
              style: const TextStyle(fontSize: 20, letterSpacing: 2, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.send_rounded, size: 16),
            label: const Text('Connect & Send'),
            onPressed: () {
              final pin = pinController.text.trim();
              if (pin.isNotEmpty) {
                Navigator.pop(context);
                _sendToPin(pin);
              }
            },
          ),
        ],
      ),
    );
  }

  Future<void> _handlePairingToken(String token) async {
    final cleanInput = token.replaceAll(RegExp(r'\s+|-'), '');

    // Allow instant pairing via the 6-digit PIN over the internet
    if (RegExp(r'^\d{6}$').hasMatch(cleanInput)) {
      if (mounted) {
        _showNotification('Connecting to PIN $token via Internet signaling...');
      }
      if (_keyBundle != null && _smartRouter != null) {
        final myPayload = await _pairingService.createSignedPairingPayload(
          localDevice: _localDevice,
          keyBundle: _keyBundle!,
        );
        _smartRouter!.listenToPin(cleanInput);
        final sent = await _smartRouter!.sendPairingPayloadToPin(
          pin: cleanInput,
          payload: myPayload,
        );
        if (sent && mounted) {
          _showNotification('Pairing request sent to remote device via PIN!');
        }
      }
      return;
    }

    final parsed = PairingPayload.fromBase64String(token.trim());
    if (parsed == null) {
      if (mounted) {
        _showNotification('Invalid pairing token or PIN! Enter 6 digits or full token.');
      }
      return;
    }

    final verifiedDevice = await _pairingService.verifyAndExtractDevice(parsed);
    if (verifiedDevice == null) {
      if (mounted) {
        _showNotification('Token signature verification failed!');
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
      _showNotification('Paired with ${verifiedDevice.alias}!');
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
      backgroundColor: Theme.of(context).colorScheme.surface,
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
                        _showNotification('Pairing token copied!');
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
                    'Or Enter Peer 6-Digit PIN or Token:',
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
                          hintText: 'Enter 6-digit PIN (e.g. 117977)',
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
        backgroundColor: Theme.of(context).colorScheme.surface,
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
                color: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF0F172A)
                    : const Color(0xFFF1F5F9),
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

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Widget _buildActiveTransferBanner(TransferSession session) {
    final isPaused = session.status == TransferStatus.paused;
    final isCompleted = session.status == TransferStatus.completed;
    final isFailed = session.status == TransferStatus.failed;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryColor = Theme.of(context).colorScheme.primary;
    final routeLabel = session.route == TransferRoute.lanDirect ? 'Direct Wi-Fi (LAN)' : 'WebRTC WAN (Internet)';

    final sentText = _formatBytes(session.transferredBytes);
    final totalText = _formatBytes(session.totalBytes);
    final speedMb = (session.transferSpeedBytesPerSec / (1024 * 1024)).toStringAsFixed(1);
    final fileCounter = session.totalFilesCount > 1
        ? ' • File ${session.currentFileIndex + 1}/${session.totalFilesCount}'
        : '';

    String etaText = '';
    if (!isCompleted && !isFailed && session.transferSpeedBytesPerSec > 0 && session.totalBytes > session.transferredBytes) {
      final remainingBytes = session.totalBytes - session.transferredBytes;
      final seconds = (remainingBytes / session.transferSpeedBytesPerSec).ceil();
      if (seconds < 60) {
        etaText = ' • ETA: ${seconds}s';
      } else if (seconds < 3600) {
        final mins = (seconds / 60).floor();
        etaText = ' • ETA: ${mins}m ${seconds % 60}s';
      } else {
        final hrs = (seconds / 3600).floor();
        final mins = ((seconds % 3600) / 60).floor();
        etaText = ' • ETA: ${hrs}h ${mins}m';
      }
    }

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color ?? Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isCompleted
              ? Colors.greenAccent
              : (isFailed ? Colors.redAccent : primaryColor),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: (isCompleted ? Colors.greenAccent : primaryColor).withValues(alpha: isDark ? 0.15 : 0.08),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: (isCompleted
                          ? Colors.greenAccent
                          : (isFailed ? Colors.redAccent : Colors.amberAccent))
                      .withValues(alpha: 0.15),
                ),
                child: Icon(
                  isCompleted
                      ? Icons.check_circle_rounded
                      : (isFailed ? Icons.error_outline_rounded : Icons.sync_rounded),
                  color: isCompleted
                      ? Colors.greenAccent
                      : (isFailed ? Colors.redAccent : Colors.amberAccent),
                  size: 20,
                ),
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
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: isCompleted
                                ? Colors.green.withValues(alpha: 0.15)
                                : primaryColor.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.bolt_rounded,
                                size: 12,
                                color: isCompleted ? Colors.greenAccent : primaryColor,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                isCompleted ? 'Complete' : '$speedMb MB/s',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: isCompleted ? Colors.greenAccent : primaryColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '$sentText / $totalText$fileCounter$etaText',
                            style: const TextStyle(fontSize: 11, color: Colors.grey),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (!isCompleted && !isFailed) ...[
                IconButton(
                  icon: Icon(isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded, size: 20),
                  tooltip: isPaused ? 'Resume' : 'Pause',
                  onPressed: () {
                    HapticFeedback.lightImpact();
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
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    _transferManager.cancel();
                  },
                ),
              ] else ...[
                TextButton(
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    _transferManager.clearSession();
                  },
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
              backgroundColor: isDark
                  ? const Color(0xFF0F172A)
                  : const Color(0xFFE2E8F0),
              valueColor: AlwaysStoppedAnimation<Color>(
                isCompleted ? Colors.greenAccent : primaryColor,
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    _discoveredLanPeers = _smartRouter?.nearbyLanDevices ?? [];

    return Scaffold(
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Container(
              decoration: BoxDecoration(
                color: Theme.of(context).scaffoldBackgroundColor.withValues(alpha: isDark ? 0.82 : 0.88),
                border: Border(
                  bottom: BorderSide(
                    color: (isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0)).withValues(alpha: 0.6),
                    width: 1,
                  ),
                ),
              ),
              child: AppBar(
                backgroundColor: Colors.transparent,
                elevation: 0,
                scrolledUnderElevation: 0,
                title: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [
                            Color(0xFF6366F1),
                            Color(0xFF38BDF8),
                          ],
                        ),
                        borderRadius: BorderRadius.circular(10),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFF6366F1).withValues(alpha: 0.35),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.cyclone_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'AetherDrop',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
                          ),
                          Text(
                            _localDevice.alias,
                            style: const TextStyle(fontSize: 11, color: Colors.grey),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                actions: [
                  _buildConnectionBadge(),
                  const SizedBox(width: 16),
                ],
              ),
            ),
          ),
        ),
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
                    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                    selectedIndex: _selectedIndex,
                    onDestinationSelected: (index) {
                      HapticFeedback.selectionClick();
                      setState(() => _selectedIndex = index);
                    },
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
          : ClipRect(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: Container(
                  decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor.withValues(alpha: isDark ? 0.85 : 0.9),
                    border: Border(
                      top: BorderSide(
                        color: (isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0)).withValues(alpha: 0.6),
                        width: 1,
                      ),
                    ),
                  ),
                  child: NavigationBar(
                    backgroundColor: Colors.transparent,
                    elevation: 0,
                    selectedIndex: _selectedIndex,
                    onDestinationSelected: (index) {
                      HapticFeedback.selectionClick();
                      setState(() => _selectedIndex = index);
                    },
                    destinations: const [
                      NavigationDestination(icon: Icon(Icons.send_rounded), label: 'Send'),
                      NavigationDestination(icon: Icon(Icons.download_rounded), label: 'Receive'),
                      NavigationDestination(icon: Icon(Icons.devices_rounded), label: 'Devices'),
                      NavigationDestination(icon: Icon(Icons.settings_rounded), label: 'Settings'),
                    ],
                  ),
                ),
              ),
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
        label = kIsWeb ? 'WebRTC P2P Ready' : 'Wi-Fi Radar Online';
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
        backgroundColor: Theme.of(context).colorScheme.surface,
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
                _showNotification('Connecting to $ip:53317...');
                final dev = await _smartRouter?.probeAndConnectIp(ip);
                if (dev != null) {
                  _showNotification('Connected to ${dev.alias} at $ip!');
                } else {
                  _showNotification('Could not reach device at $ip:53317. Verify IP and ensure AetherDrop is open.');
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
    final isDesktop = MediaQuery.of(context).size.width >= 768;
    final hPad = isDesktop ? 24.0 : 16.0;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 80),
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
                      Icon(
                        kIsWeb ? Icons.public_rounded : Icons.radar_rounded,
                        color: Colors.blueAccent,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          kIsWeb ? 'Web / PWA P2P Mode' : 'Nearby Devices (LAN Direct)',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Chip(
                        label: Text(
                          kIsWeb ? 'WebRTC Ready' : '${_discoveredLanPeers.length} Found',
                          style: const TextStyle(fontSize: 11, color: Colors.greenAccent),
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                  if (kIsWeb) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Browser security restricts raw UDP LAN scans. Select files below and use "Send via PIN" for instant P2P transfers to Android, PC Software, or another Browser—or pair a device in the Devices tab.',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).brightness == Brightness.dark
                            ? const Color(0xFF94A3B8)
                            : const Color(0xFF64748B),
                      ),
                    ),
                  ] else ...[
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
                              label: const Text('Connect IP', style: TextStyle(fontSize: 12)),
                              onPressed: _showDirectIpConnectDialog,
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 12),
                    if (_discoveredLanPeers.isEmpty)
                      const RadarPulseWidget()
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
                              onPressed: () {
                                HapticFeedback.lightImpact();
                                _sendToDevice(peer);
                              },
                            ),
                          );
                        },
                      ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),

          // 2. Drag and Drop Zone with Gradient Aura
          InkWell(
            onTap: () {
              HapticFeedback.lightImpact();
              _pickFiles();
            },
            borderRadius: BorderRadius.circular(20),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: Theme.of(context).brightness == Brightness.dark
                      ? [
                          const Color(0xFF1E293B),
                          const Color(0xFF151F30),
                        ]
                      : [
                          Colors.white,
                          const Color(0xFFF1F5F9),
                        ],
                ),
                border: Border.all(
                  color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.5),
                  width: 1.8,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Theme.of(context).colorScheme.primary.withValues(
                          alpha: Theme.of(context).brightness == Brightness.dark ? 0.12 : 0.08,
                        ),
                    blurRadius: 20,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        colors: [
                          Theme.of(context).colorScheme.primary.withValues(alpha: 0.2),
                          const Color(0xFF38BDF8).withValues(alpha: 0.15),
                        ],
                      ),
                    ),
                    child: Icon(
                      Icons.cloud_upload_outlined,
                      size: 34,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Drop files here or tap to select',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).brightness == Brightness.dark
                          ? Colors.white
                          : const Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '⚡ Ultra-Fast P2P • No File Size Limit',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Quick Action Buttons: Add Files & Send via 6-Digit PIN
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                  label: const Text('Add Files'),
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    _pickFiles();
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF6366F1),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    elevation: 2,
                  ),
                  icon: const Icon(Icons.pin_rounded, size: 18),
                  label: const Text('Send via PIN'),
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    _showSendByPinDialog();
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),

          // Selected Files List with File Badges
          if (_selectedFiles.isNotEmpty) ...[
            Row(
              children: [
                Text(
                  'Selected Files (${_selectedFiles.length} • ${_formatBytes(_selectedFiles.fold<int>(0, (s, f) => s + f.size))})',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
                const Spacer(),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: Colors.grey,
                  ),
                  icon: const Icon(Icons.clear_all_rounded, size: 16),
                  label: const Text('Clear All', style: TextStyle(fontSize: 12)),
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    setState(() => _selectedFiles.clear());
                  },
                ),
              ],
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
                    leading: _buildFileTypeBadge(file.name),
                    title: Text(file.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${(file.size / 1024 / 1024).toStringAsFixed(2)} MB'),
                    trailing: IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () {
                        HapticFeedback.lightImpact();
                        setState(() => _selectedFiles.removeAt(index));
                      },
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
                          decoration: InputDecoration(
                            hintText: 'Paste a link, note, or code snippet...',
                            border: const OutlineInputBorder(),
                            isDense: true,
                            suffixIcon: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_textShareController.text.isNotEmpty)
                                  IconButton(
                                    icon: const Icon(Icons.clear_rounded, size: 18),
                                    tooltip: 'Clear',
                                    onPressed: () => setState(() => _textShareController.clear()),
                                  ),
                                IconButton(
                                  icon: const Icon(Icons.content_paste_rounded, size: 18),
                                  tooltip: 'Paste from clipboard',
                                  onPressed: () async {
                                    final data = await Clipboard.getData(Clipboard.kTextPlain);
                                    if (data?.text != null && data!.text!.isNotEmpty) {
                                      setState(() {
                                        _textShareController.text = data.text!;
                                      });
                                      _showNotification('Pasted from clipboard');
                                    }
                                  },
                                ),
                              ],
                            ),
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      const SizedBox(width: 12),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        ),
                        icon: const Icon(Icons.send_rounded, size: 16),
                        label: const Text('Beam'),
                        onPressed: _beamText,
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
    final isDesktop = MediaQuery.of(context).size.width >= 768;
    final hPad = isDesktop ? 24.0 : 16.0;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 80),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Local Wi-Fi / WebRTC Receiver Banner
          Card(
            child: ListTile(
              leading: const Icon(Icons.wifi_tethering_rounded, color: Colors.greenAccent),
              title: Text(kIsWeb ? 'WebRTC P2P Receiver Active' : 'Local Wi-Fi Server Active'),
              subtitle: Text(
                kIsWeb
                    ? 'Listening on Signaling Relay • Share PIN below to receive from PC, Android, or Web'
                    : 'Port 53317 • Ready to receive from any nearby device',
              ),
              trailing: Chip(
                label: Text(
                  kIsWeb ? 'P2P Ready' : 'LAN Ready',
                  style: const TextStyle(color: Colors.greenAccent, fontSize: 11),
                ),
              ),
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
                          final newPin = _pairingService.generateAdHocPin();
                          setState(() {
                            _adHocPin = newPin;
                          });
                          _smartRouter?.stopListeningToPin();
                          _smartRouter?.listenToPin(newPin);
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
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFF0F172A)
                          : const Color(0xFFF1F5F9),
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
          Row(
            children: [
              Text(
                'Received Items (${_receivedItems.length})',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
              const Spacer(),
              if (_receivedItems.isNotEmpty)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: Colors.grey,
                  ),
                  icon: const Icon(Icons.clear_all_rounded, size: 16),
                  label: const Text('Clear All', style: TextStyle(fontSize: 12)),
                  onPressed: () {
                    setState(() => _receivedItems.clear());
                    _showNotification('Received items cleared');
                  },
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (_receivedItems.isEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 40),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.12),
                      ),
                      child: Icon(Icons.wifi_tethering_rounded, size: 32, color: Theme.of(context).colorScheme.primary),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Ready to Receive Transfers',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: Theme.of(context).brightness == Brightness.dark ? Colors.white : const Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Discoverable on local Wi-Fi as "${_localDevice.alias}"\nor share the PIN above for Internet transfer',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            ListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _receivedItems.length,
              itemBuilder: (context, index) {
                final item = _receivedItems[index];
                return Card(
                  margin: const EdgeInsets.only(bottom: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Header line: Sender Badge + Type Icon + Timestamp
                        Row(
                          children: [
                            Icon(
                              item.isLink
                                  ? Icons.link_rounded
                                  : (item.type == ReceivedItemType.file
                                      ? Icons.insert_drive_file_outlined
                                      : Icons.chat_bubble_outline_rounded),
                              size: 16,
                              color: item.isLink
                                  ? Colors.blueAccent
                                  : (item.type == ReceivedItemType.file
                                      ? Colors.greenAccent
                                      : Colors.amberAccent),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'From ${item.senderAlias}',
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.grey),
                            ),
                            const Spacer(),
                            Text(
                              DateFormat('h:mm a').format(item.timestamp),
                              style: const TextStyle(fontSize: 11, color: Colors.grey),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),

                        // Body Content
                        if (item.type == ReceivedItemType.file) ...[
                          Text(
                            item.fileName ?? 'Received File',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${((item.fileSize ?? 0) / 1024 / 1024).toStringAsFixed(2)} MB • Saved to: ${item.content}',
                            style: const TextStyle(fontSize: 11, color: Colors.grey),
                          ),
                        ] else ...[
                          if (item.isLink && item.url != null) ...[
                            InkWell(
                              onTap: () => _openUrl(item.url!),
                              borderRadius: BorderRadius.circular(6),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2),
                                child: Text(
                                  item.content,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: Color(0xFF60A5FA),
                                    decoration: TextDecoration.underline,
                                    decorationColor: Color(0xFF60A5FA),
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                          ] else ...[
                            SelectableText(
                              item.content,
                              style: const TextStyle(fontSize: 13),
                            ),
                          ],
                        ],

                        const SizedBox(height: 8),
                        const Divider(height: 1),
                        const SizedBox(height: 6),

                        // Action Buttons: Open Link & Pure Content Copy
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            if (item.isLink && item.url != null) ...[
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  foregroundColor: Colors.blueAccent,
                                ),
                                icon: const Icon(Icons.open_in_browser_rounded, size: 16),
                                label: const Text('Open Link', style: TextStyle(fontSize: 12)),
                                onPressed: () => _openUrl(item.url!),
                              ),
                              const SizedBox(width: 8),
                            ],
                            TextButton.icon(
                              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                              icon: const Icon(Icons.copy_rounded, size: 16),
                              label: const Text('Copy', style: TextStyle(fontSize: 12)),
                              onPressed: () {
                                HapticFeedback.lightImpact();
                                Clipboard.setData(ClipboardData(text: item.content));
                                _showNotification(
                                  item.isLink
                                      ? 'Link copied to clipboard!'
                                      : 'Content copied to clipboard!',
                                );
                              },
                            ),
                            const SizedBox(width: 4),
                            IconButton(
                              icon: const Icon(Icons.close_rounded, size: 16, color: Colors.grey),
                              tooltip: 'Remove',
                              onPressed: () {
                                setState(() => _receivedItems.removeAt(index));
                              },
                            ),
                          ],
                        ),
                      ],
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
    final isDesktop = MediaQuery.of(context).size.width >= 768;
    final hPad = isDesktop ? 24.0 : 16.0;

    return ListView(
      padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 80),
      children: [
        Row(
          children: [
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Trusted Devices Mesh',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Paired with permanent E2EE keys.',
                    style: TextStyle(color: Colors.grey, fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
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
                margin: const EdgeInsets.only(bottom: 12),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.2),
                            child: Icon(_getPlatformIcon(device.platform), size: 20),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        device.alias,
                                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    const Icon(Icons.verified_user_rounded, color: Colors.greenAccent, size: 16),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                const Text(
                                  'E2EE Trusted • Ready to receive',
                                  style: TextStyle(color: Colors.greenAccent, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const Divider(height: 1),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          TextButton.icon(
                            icon: const Icon(Icons.fingerprint_rounded, size: 18),
                            label: const Text('Safety Key', style: TextStyle(fontSize: 12)),
                            onPressed: () => _verifyFingerprint(device),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            icon: const Icon(Icons.delete_outline_rounded, size: 20, color: Colors.redAccent),
                            tooltip: 'Unpair',
                            onPressed: () async {
                              await _keychainService.removeTrustedDevice(device.id);
                              final updated = await _keychainService.getTrustedDevices();
                              setState(() => _trustedDevices = updated);
                            },
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                            ),
                            icon: const Icon(Icons.send_rounded, size: 14),
                            label: const Text('Send'),
                            onPressed: () => _sendToDevice(device),
                          ),
                        ],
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
    final isDesktop = MediaQuery.of(context).size.width >= 768;
    final hPad = isDesktop ? 24.0 : 16.0;

    return ListView(
      padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 80),
      children: [
        // 1. Appearance & Theme Settings
        const Text(
          'Appearance & Theme',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      themeModeNotifier.value == ThemeMode.light
                          ? Icons.light_mode_rounded
                          : (themeModeNotifier.value == ThemeMode.dark
                              ? Icons.dark_mode_rounded
                              : Icons.brightness_auto_rounded),
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Interface Theme',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                          ),
                          Text(
                            'Choose Dark, Light, or follow your Device System theme',
                            style: TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                        value: ThemeMode.dark,
                        icon: Icon(Icons.dark_mode_rounded, size: 16),
                        label: Text('Dark'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        icon: Icon(Icons.light_mode_rounded, size: 16),
                        label: Text('Light'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.system,
                        icon: Icon(Icons.brightness_auto_rounded, size: 16),
                        label: Text('System'),
                      ),
                    ],
                    selected: {themeModeNotifier.value},
                    onSelectionChanged: (newSelection) async {
                      final selected = newSelection.first;
                      setState(() {
                        themeModeNotifier.value = selected;
                      });
                      await _keychainService.saveThemeMode(selected);
                      _showNotification(
                        selected == ThemeMode.light
                            ? 'Light mode activated'
                            : (selected == ThemeMode.dark
                                ? 'Dark mode activated'
                                : 'System theme mode activated'),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),

        // 2. Network & Device Profile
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
                      backgroundColor: Theme.of(context).colorScheme.surface,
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
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.folder_open_rounded, color: Color(0xFF6366F1)),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'Save Received Files To',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                      ),
                    ),
                    if (!kIsWeb)
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        ),
                        icon: const Icon(Icons.edit_location_alt_rounded, size: 16),
                        label: const Text('Change'),
                        onPressed: () async {
                          final selectedPath = await FilePicker.getDirectoryPath();
                          if (selectedPath != null && selectedPath.isNotEmpty) {
                            await _keychainService.saveDownloadDirectory(selectedPath);
                            if (mounted) {
                              setState(() => _currentDownloadDir = selectedPath);
                              _showNotification('Download location updated: $selectedPath');
                            }
                          }
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).brightness == Brightness.dark
                        ? const Color(0xFF0F172A)
                        : const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    kIsWeb
                        ? 'Managed automatically by your Browser (Downloads folder)'
                        : (_currentDownloadDir.isNotEmpty ? _currentDownloadDir : 'Default Downloads Directory'),
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                    overflow: TextOverflow.ellipsis,
                    maxLines: 2,
                  ),
                ),
              ],
            ),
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

  Widget _buildFileTypeBadge(String fileName) {
    final ext = fileName.contains('.') ? fileName.split('.').last.toLowerCase() : '';
    Color color;
    IconData icon;

    switch (ext) {
      case 'pdf':
        color = const Color(0xFFEF4444);
        icon = Icons.picture_as_pdf_rounded;
        break;
      case 'jpg':
      case 'jpeg':
      case 'png':
      case 'webp':
      case 'gif':
      case 'svg':
        color = const Color(0xFF10B981);
        icon = Icons.image_rounded;
        break;
      case 'mp4':
      case 'mkv':
      case 'mov':
      case 'avi':
        color = const Color(0xFF8B5CF6);
        icon = Icons.videocam_rounded;
        break;
      case 'mp3':
      case 'wav':
      case 'flac':
      case 'm4a':
        color = const Color(0xFFF59E0B);
        icon = Icons.music_note_rounded;
        break;
      case 'zip':
      case 'rar':
      case '7z':
      case 'tar':
      case 'gz':
        color = const Color(0xFFF97316);
        icon = Icons.folder_zip_rounded;
        break;
      case 'dart':
      case 'json':
      case 'js':
      case 'ts':
      case 'py':
      case 'html':
      case 'css':
      case 'txt':
      case 'md':
        color = const Color(0xFF3B82F6);
        icon = Icons.code_rounded;
        break;
      case 'apk':
      case 'exe':
      case 'msi':
      case 'dmg':
        color = const Color(0xFF06B6D4);
        icon = Icons.android_rounded;
        break;
      default:
        color = const Color(0xFF6B7280);
        icon = Icons.insert_drive_file_rounded;
        break;
    }

    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Center(
        child: Icon(icon, color: color, size: 22),
      ),
    );
  }
}

class RadarPulseWidget extends StatefulWidget {
  const RadarPulseWidget({super.key});

  @override
  State<RadarPulseWidget> createState() => _RadarPulseWidgetState();
}

class _RadarPulseWidgetState extends State<RadarPulseWidget> with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryColor = Theme.of(context).colorScheme.primary;

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Column(
            children: [
              SizedBox(
                width: 140,
                height: 140,
                child: CustomPaint(
                  painter: _RadarRipplePainter(
                    progress: _controller.value,
                    color: primaryColor,
                    isDark: isDark,
                  ),
                  child: Center(
                    child: Container(
                      width: 54,
                      height: 54,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          colors: [
                            primaryColor,
                            const Color(0xFF38BDF8),
                          ],
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: primaryColor.withValues(alpha: 0.4),
                            blurRadius: 16,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.radar_rounded,
                        color: Colors.white,
                        size: 28,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.greenAccent,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.greenAccent.withValues(alpha: 0.6),
                          blurRadius: 6,
                          spreadRadius: 1,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Scanning Wi-Fi for nearby peers...',
                    style: TextStyle(
                      color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _RadarRipplePainter extends CustomPainter {
  final double progress;
  final Color color;
  final bool isDark;

  _RadarRipplePainter({
    required this.progress,
    required this.color,
    required this.isDark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxRadius = size.width / 2;

    for (int i = 0; i < 3; i++) {
      final ringProgress = (progress + (i * 0.33)) % 1.0;
      final radius = 28.0 + (maxRadius - 28.0) * ringProgress;
      final opacity = (1.0 - ringProgress).clamp(0.0, 1.0) * (isDark ? 0.45 : 0.35);

      final paint = Paint()
        ..color = color.withValues(alpha: opacity)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;

      canvas.drawCircle(center, radius, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _RadarRipplePainter oldDelegate) =>
      oldDelegate.progress != progress;
}
