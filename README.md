# AetherDrop 🌌

> **Universal, zero-cost, peer-to-peer file, text, and link sharing across every operating system and the web.**

[![Latest Release](https://img.shields.io/github/v/release/rk1703/aetherdrop?color=6366F1&label=Release)](https://github.com/rk1703/aetherdrop/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-Windows%20%7C%20Android%20%7C%20Web%20%7C%20macOS%20%7C%20Linux-blueviolet)](https://github.com/rk1703/aetherdrop)
[![Server Cost](https://img.shields.io/badge/Server%20Cost-%240.00-success)](docs/ARCHITECTURE.md)

---

## 📥 Downloads & Quick Start

Get the latest stable release for your device from [GitHub Releases](https://github.com/rk1703/aetherdrop/releases/latest):

| Platform | Download | Instructions |
| :--- | :--- | :--- |
| **Android** | [📱 **AetherDrop-Android.apk**](https://github.com/rk1703/aetherdrop/releases/latest/download/AetherDrop-Android.apk) | Enable *"Install from unknown sources"*, tap install & run. |
| **Windows** | [💻 **AetherDrop-Windows-x64.zip**](https://github.com/rk1703/aetherdrop/releases/latest/download/AetherDrop-Windows-x64.zip) | Extract `.zip` and double-click `aetherdrop.exe`. |
| **macOS** | [🍎 **AetherDrop-macOS.zip**](https://github.com/rk1703/aetherdrop/releases/latest/download/AetherDrop-macOS.zip) | Unzip and right-click `aetherdrop.app` → **Open**. |
| **iOS** | [📲 **AetherDrop-iOS-Unsigned.ipa**](https://github.com/rk1703/aetherdrop/releases/latest/download/AetherDrop-iOS-Unsigned.ipa) | Sideload with AltStore / SideStore / Sideloadly. |
| **Web PWA** | [🌐 **AetherDrop-Web-PWA.zip**](https://github.com/rk1703/aetherdrop/releases/latest/download/AetherDrop-Web-PWA.zip) | Deploy folder to GitHub Pages, Cloudflare Pages, or Vercel. |

---

## ✨ Features

* 🚀 **Universal Compatibility**: Native high-performance support for **Android, Windows Desktop, Web PWA, macOS**, and **Linux**.
* 🌐 **LAN + WAN Seamless Routing**:
  * **Same Wi-Fi**: Automatically discovers local devices via **mDNS** and streams directly over **local TLS HTTP/2** at 100+ MB/s.
  * **Remote / Mobile Networks**: Bypasses NATs using **Google Public STUN** & **WebRTC DataChannels** for direct internet P2P.
* 💸 **100% Free of Cost ($0 Server Bills)**: Files never touch cloud storage. Signaling runs on free tiers (Firebase Realtime DB / WebRTC).
* 🔒 **End-to-End Encrypted (E2EE)**: Direct transfers protected with **X25519** key agreement and **ChaCha20-Poly1305** symmetric encryption.
* 🎨 **Adaptive Themes & Polished UX**:
  * Full **Dark Mode**, **Light Mode**, and **System** mode switching with persistence.
  * AirDrop-style animated radar ripples and dynamic transfer velocity gauge (`MB/s` & dynamic ETA).
  * Frosted glassmorphism app bar and navigation bar.
* 📲 **Android System Share Target**: Share photos, videos, and documents to AetherDrop directly from your phone's Gallery, Files, or any app's "Share" menu.
* 🤝 **Hybrid Identity**:
  * **Instant Mode**: Send via ephemeral 6-digit PIN or QR code (no account, zero traces).
  * **Trusted Mesh**: Pair your devices and friends once. Send files with one tap without re-entering codes.
* 📋 **Multi-Content**: Supports files of arbitrary size (chunked streaming), clipboard text synchronization, and quick link forwarding with 1-tap copy and in-app browser opening.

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

* **Framework**: Flutter (Dart) — unified codebase for Desktop, Mobile, and Web
* **WebRTC**: `flutter_webrtc` (P2P DataChannels)
* **Local Web Server**: `shelf` + `shelf_router` (High-speed local HTTP/2 stream)
* **LAN Discovery**: `bonsoir` (mDNS / Zeroconf)
* **Cryptography**: `cryptography` (X25519, Ed25519, ChaCha20-Poly1305, HKDF)
* **Signaling**: Google Public STUN + Firebase Realtime Database
* **Web Hosting**: Cloudflare Pages / Vercel

---

## 🚦 Roadmap

- [x] Architecture design & zero-cost infrastructure plan
- [x] Milestone 1: Core WebRTC P2P DataChannel & Google STUN prototype
- [x] Milestone 2: LAN mDNS detection & local HTTP/2 streaming engine
- [x] Milestone 3: Hybrid identity (PIN/QR pairing + persistent E2EE device keychain)
- [x] Milestone 4: Chunked streaming, backpressure control & SHA-256 integrity verification
- [x] Milestone 5: Web PWA release + Native platform installers (Android APK & Windows Desktop)
- [x] Milestone 6: Dark/Light theme toggle, AirDrop radar UI animations, and Android intent sharing

---

## 📄 License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
