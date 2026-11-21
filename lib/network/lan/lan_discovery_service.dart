import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../../core/models/device.dart';

class LanDiscoveryService {
  static const int beaconPort = 53317;
  static const String beaconMagic = 'AETHER_DROP_BEACON';

  final Device localDevice;
  final int localPort;

  RawDatagramSocket? _socket;
  Timer? _broadcastTimer;
  Timer? _pruneTimer;

  final Map<String, Device> _discoveredPeers = {};
  final _peersController = StreamController<List<Device>>.broadcast();
  Stream<List<Device>> get peersStream => _peersController.stream;

  LanDiscoveryService({
    required this.localDevice,
    required this.localPort,
  });

  Future<void> start() async {
    if (kIsWeb) {
      debugPrint('[LanDiscovery] UDP broadcast is not supported in Web browsers.');
      return;
    }

    try {
      _socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        beaconPort,
        reuseAddress: true,
        reusePort: !Platform.isWindows,
      );
      _socket!.broadcastEnabled = true;

      _socket!.listen((RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          final datagram = _socket!.receive();
          if (datagram != null) {
            _handleIncomingBeacon(datagram);
          }
        }
      });

      // Send beacon every 3 seconds
      _broadcastTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        _broadcastPresence();
      });

      // Prune inactive peers every 5 seconds
      _pruneTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        _pruneStalePeers();
      });

      // Immediate first broadcast
      _broadcastPresence();
      debugPrint('[LanDiscovery] Started local beacon listener on port $beaconPort');
    } catch (e) {
      debugPrint('[LanDiscovery] Could not bind beacon socket: $e');
    }
  }

  void _broadcastPresence() {
    if (_socket == null) return;

    try {
      final payload = jsonEncode({
        'magic': beaconMagic,
        'id': localDevice.id,
        'alias': localDevice.alias,
        'platform': localDevice.platform.name,
        'port': localPort,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      });

      final bytes = utf8.encode(payload);
      _socket!.send(bytes, InternetAddress('255.255.255.255'), beaconPort);
    } catch (e) {
      debugPrint('[LanDiscovery] Error sending beacon: $e');
    }
  }

  void _handleIncomingBeacon(Datagram datagram) {
    try {
      final text = utf8.decode(datagram.data);
      final json = jsonDecode(text) as Map<String, dynamic>;

      if (json['magic'] != beaconMagic) return;
      final peerId = json['id'] as String;

      // Ignore our own broadcast
      if (peerId == localDevice.id) return;

      final senderIp = datagram.address.address;
      final peerPort = json['port'] as int? ?? beaconPort;
      final peerAlias = json['alias'] as String? ?? 'Aether Peer';
      final platformStr = json['platform'] as String? ?? 'unknown';

      final peerDevice = Device(
        id: peerId,
        alias: peerAlias,
        platform: DevicePlatform.values.firstWhere(
          (p) => p.name == platformStr,
          orElse: () => DevicePlatform.unknown,
        ),
        lanIps: [senderIp],
        listenPort: peerPort,
        lastSeen: DateTime.now(),
      );

      _discoveredPeers[peerId] = peerDevice;
      _peersController.add(_discoveredPeers.values.toList());
    } catch (_) {
      // Ignore malformed packets from other local software
    }
  }

  void _pruneStalePeers() {
    final now = DateTime.now();
    final initialCount = _discoveredPeers.length;

    _discoveredPeers.removeWhere(
      (_, peer) => now.difference(peer.lastSeen).inSeconds > 10,
    );

    if (_discoveredPeers.length != initialCount) {
      _peersController.add(_discoveredPeers.values.toList());
    }
  }

  Future<void> stop() async {
    _broadcastTimer?.cancel();
    _pruneTimer?.cancel();
    _socket?.close();
    _socket = null;
    await _peersController.close();
  }
}
