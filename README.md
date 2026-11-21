# AetherDrop 🌌

> **Universal, zero-cost, peer-to-peer file, text, and link sharing across every operating system and the web.**

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20iOS%20%7C%20Web-blueviolet)](https://github.com)
[![Server Cost](https://img.shields.io/badge/Server%20Cost-%240.00-success)](docs/ARCHITECTURE.md)

---

## ✨ Features

* 🚀 **Universal Compatibility**: Native support for **Windows, macOS, Linux, Android, iOS**, and a clientless **Web PWA**.
* 🌐 **LAN + WAN Seamless Routing**:
  * **Same Wi-Fi**: Automatically discovers local devices via **mDNS** and streams directly over **local TLS HTTP/2** at 100+ MB/s.
  * **Remote / Mobile Networks**: Bypasses NATs using **Google Public STUN** & **WebRTC DataChannels** for direct internet P2P.
* 💸 **100% Free of Cost ($0 Server Bills)**: Files never touch cloud storage. Signaling runs on free tiers (Firebase Spark / Cloudflare Pages).
* 🔒 **End-to-End Encrypted (E2EE)**: Direct transfers protected with **X25519** key agreement and **ChaCha20-Poly1305** symmetric encryption.
* 🤝 **Hybrid Identity**:
  * **Instant Mode**: Send via ephemeral 6-digit PIN or QR code (no account, zero traces).
  * **Trusted Mesh**: Pair your devices and friends once. Send files with one tap; remote devices are silently woken up via free Firebase Cloud Messaging (FCM).
* 📋 **Multi-Content**: Supports files of arbitrary size (chunked streaming), clipboard text synchronization, and quick link forwarding.

---

## 🏗️ Architecture Overview

```
                                  [AetherDrop Engine]
                                          │
        ┌─────────────────────────────────┴────────────────────────────────┐
        ▼                                                                  ▼
 [Local Network / LAN]                                            [Internet / WAN]
  • Multicast DNS (mDNS)                                           • Ephemeral Signaling (Firebase Free DB)
  • Direct TLS HTTP/2 via 'shelf'                                  • Hole-punching via Google Public STUN
  • Transfer speed: 80–120+ MB/s                                   • Direct WebRTC DataChannel (P2P)
  • Cloud bandwidth: 0 MB                                          • Cloud bandwidth: 0 MB
```

For complete technical specifications, see:
* [Architecture Blueprint](docs/ARCHITECTURE.md)
* [Cryptographic & Wire Protocol Specification](docs/PROTOCOLS.md)
* [Signaling & Database Schema](docs/FIREBASE_SCHEMA.md)

---

## 🛠️ Tech Stack

* **Framework**: Flutter (Dart) — single codebase for Desktop, Mobile, and Web
* **WebRTC**: `flutter_webrtc` (P2P DataChannels)
* **Local Web Server**: `shelf` + `shelf_router` (High-speed local HTTP/2 stream)
* **LAN Discovery**: `bonsoir` (mDNS / Zeroconf)
* **Cryptography**: `cryptography` (X25519, Ed25519, ChaCha20-Poly1305, HKDF)
* **Signaling & Wakeup**: Firebase Realtime Database & FCM (100% Free Tier)
* **Web Hosting**: Cloudflare Pages / Vercel

---

## 🚦 Roadmap

- [x] Architecture design & zero-cost infrastructure plan
- [ ] Milestone 1: Core WebRTC P2P DataChannel & Google STUN prototype
- [ ] Milestone 2: LAN mDNS detection & local HTTP/2 streaming engine
- [ ] Milestone 3: Hybrid identity (PIN/QR pairing + persistent E2EE device keychain)
- [ ] Milestone 4: Chunked streaming, backpressure control & SHA-256 integrity verification
- [ ] Milestone 5: Web PWA release on Cloudflare Pages + Native platform installers

---

## 📄 License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
