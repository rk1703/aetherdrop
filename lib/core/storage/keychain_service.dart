import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/models/device.dart';
import '../crypto/crypto_service.dart';

class KeychainService {
  static const String _keyDeviceId = 'aether_device_id';
  static const String _keyDeviceAlias = 'aether_device_alias';
  static const String _keyX25519Private = 'aether_x25519_private';
  static const String _keyX25519Public = 'aether_x25519_public';
  static const String _keyEd25519Private = 'aether_ed25519_private';
  static const String _keyEd25519Public = 'aether_ed25519_public';
  static const String _keyTrustedDevices = 'aether_trusted_devices';
  static const String _keyDownloadDirectory = 'aether_download_dir';
  static const String _keyThemeMode = 'aether_theme_mode';

  Future<ThemeMode> getThemeMode() async {
    final val = await _readSecure(_keyThemeMode);
    if (val == 'light') return ThemeMode.light;
    if (val == 'system') return ThemeMode.system;
    return ThemeMode.dark; // default to dark
  }

  Future<void> saveThemeMode(ThemeMode mode) async {
    final val = mode == ThemeMode.light
        ? 'light'
        : (mode == ThemeMode.system ? 'system' : 'dark');
    await _writeSecure(_keyThemeMode, val);
  }

  Future<String?> getDownloadDirectory() async {
    return _readSecure(_keyDownloadDirectory);
  }

  Future<void> saveDownloadDirectory(String path) async {
    await _writeSecure(_keyDownloadDirectory, path);
  }

  Future<String?> _readSecure(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(key);
    } catch (e) {
      debugPrint('KeychainService read error: $e');
      return null;
    }
  }

  Future<void> _writeSecure(String key, String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, value);
    } catch (e) {
      debugPrint('KeychainService write error: $e');
    }
  }

  /// Load or initialize local persistent cryptographic identity
  Future<CryptoKeyPairBundle> getOrGenerateIdentityKeys(CryptoService cryptoService) async {
    final storedX25519Priv = await _readSecure(_keyX25519Private);
    final storedEd25519Priv = await _readSecure(_keyEd25519Private);
    final storedX25519Pub = await _readSecure(_keyX25519Public);
    final storedEd25519Pub = await _readSecure(_keyEd25519Public);

    if (storedX25519Priv != null &&
        storedEd25519Priv != null &&
        storedX25519Pub != null &&
        storedEd25519Pub != null) {
      try {
        final x25519Key = await cryptoService.restoreX25519KeyPair(
          Uint8List.fromList(base64Decode(storedX25519Priv)),
        );
        final ed25519Key = await cryptoService.restoreEd25519KeyPair(
          Uint8List.fromList(base64Decode(storedEd25519Priv)),
        );

        return CryptoKeyPairBundle(
          x25519KeyPair: x25519Key,
          ed25519KeyPair: ed25519Key,
          x25519PublicKeyBase64: storedX25519Pub,
          ed25519PublicKeyBase64: storedEd25519Pub,
        );
      } catch (_) {
        // Corrupted keys, regenerate below
      }
    }

    // Generate new keypairs
    final newBundle = await cryptoService.generateIdentityKeys();
    final x25519Seed = await newBundle.x25519KeyPair.extractPrivateKeyBytes();
    final ed25519Seed = await newBundle.ed25519KeyPair.extractPrivateKeyBytes();

    await _writeSecure(_keyX25519Private, base64Encode(x25519Seed));
    await _writeSecure(_keyX25519Public, newBundle.x25519PublicKeyBase64);
    await _writeSecure(_keyEd25519Private, base64Encode(ed25519Seed));
    await _writeSecure(_keyEd25519Public, newBundle.ed25519PublicKeyBase64);

    return newBundle;
  }

  /// Get or create persistent device ID
  Future<String> getOrCreateDeviceId() async {
    var deviceId = await _readSecure(_keyDeviceId);
    if (deviceId == null) {
      deviceId = 'aether_${DateTime.now().millisecondsSinceEpoch}';
      await _writeSecure(_keyDeviceId, deviceId);
    }
    return deviceId;
  }

  /// Get or set custom device alias
  Future<String?> getSavedAlias() async {
    return _readSecure(_keyDeviceAlias);
  }

  Future<void> saveAlias(String alias) async {
    await _writeSecure(_keyDeviceAlias, alias);
  }

  /// Retrieve list of trusted devices
  Future<List<Device>> getTrustedDevices() async {
    final jsonStr = await _readSecure(_keyTrustedDevices);
    if (jsonStr == null || jsonStr.isEmpty) return [];

    try {
      final list = jsonDecode(jsonStr) as List<dynamic>;
      return list.map((item) => Device.fromJson(item as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Add a newly paired device to the trusted keychain
  Future<void> addTrustedDevice(Device device) async {
    final devices = await getTrustedDevices();
    devices.removeWhere((d) => d.id == device.id);
    devices.add(device);

    final encoded = jsonEncode(devices.map((d) => d.toJson()).toList());
    await _writeSecure(_keyTrustedDevices, encoded);
  }

  /// Remove device from trusted keychain
  Future<void> removeTrustedDevice(String deviceId) async {
    final devices = await getTrustedDevices();
    devices.removeWhere((d) => d.id == deviceId);

    final encoded = jsonEncode(devices.map((d) => d.toJson()).toList());
    await _writeSecure(_keyTrustedDevices, encoded);
  }

  /// Check if a device ID is in the trusted keychain
  Future<bool> isDeviceTrusted(String deviceId) async {
    final devices = await getTrustedDevices();
    return devices.any((d) => d.id == deviceId);
  }
}
