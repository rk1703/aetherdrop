# AetherDrop Architecture & System Design

## 1. Network Topology: The Dual-Engine Router

AetherDrop implements a dynamic route selection state machine that guarantees maximum transfer speeds and universal reachability without paying for cloud servers.

```
                    ┌────────────────────────────┐
                    │      Sender Prepares       │
                    │      Files / Text / Link   │
                    └─────────────┬──────────────┘
                                  │
                                  ▼
                    ┌────────────────────────────┐
                    │     Route Selection        │
                    └─────────────┬──────────────┘
                                  │
          ┌───────────────────────┴───────────────────────┐
          │                                               │
          ▼ [Same Subnet Check]                           ▼ [Remote / Cross-Network]
┌───────────────────────────────────┐           ┌───────────────────────────────────┐
│           LAN Engine              │           │           WAN Engine              │
│  1. Probe mDNS / Bonjour          │           │  1. Connect to Firebase Signaling │
│  2. Verify Subnet IP Reachability │           │  2. Exchange SDP via WebSockets   │
│  3. Spin up Shelf HTTP/2 Server   │           │  3. Gather ICE via Google STUN    │
│  4. Stream chunks over Local TLS  │           │  4. Hole-punch & establish        │
│                                   │           │     WebRTC DataChannel            │
└─────────────────┬─────────────────┘           └─────────────────┬─────────────────┘
                  │                                               │
                  └───────────────────────┬───────────────────────┘
                                          │
                                          ▼
                        ┌───────────────────────────────────┐
                        │        Security & Transport       │
                        │  • X25519 Ephemeral Key Agreement │
                        │  • ChaCha20-Poly1305 Chunk Cipher │
                        │  • SHA-256 Rolling Digest         │
                        └─────────────────┬─────────────────┘
                                          │
                                          ▼
                        ┌───────────────────────────────────┐
                        │      Recipient File Stream        │
                        │  • Backpressure-aware write       │
                        │  • Native Disk / File System API  │
                        └───────────────────────────────────┘
```

---

## 2. Zero-Cost Infrastructure Specifications

### 2.1 STUN Server Configuration
AetherDrop uses Google's public, high-availability STUN servers:
```dart
final Map<String, dynamic> rtcConfiguration = {
  'iceServers': [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
    {'urls': 'stun:stun2.l.google.com:19302'},
    {'urls': 'stun:stun3.l.google.com:19302'},
    {'urls': 'stun:stun4.l.google.com:19302'},
  ],
  'sdpSemantics': 'unified-plan',
};
```

### 2.2 UPnP & NAT-PMP Port Mapping (Desktop)
For Windows, macOS, and Linux clients behind home routers with UPnP enabled, AetherDrop attempts automatic port mapping. When successful, WAN connections bypass STUN/ICE handshakes and connect with full direct TCP throughput.

---

## 3. Web Client Execution Environment
Browsers operate in a sandboxed security model. AetherDrop Web accommodates these constraints:
1. **Large File Streaming**: Utilizes the modern **File System Access API** (`showSaveFilePicker()` and `FileSystemWritableFileStream`) to write directly to disk as chunks arrive, preventing browser memory exhaustion.
2. **Fallback for Safari/Firefox**: Falls back to memory-efficient `Blob` chunks with sequential indexedDB caching or Service Worker stream piping.
3. **PWA Offline Shell**: Cached using Service Workers so the web client loads instantly even in low-connectivity conditions.
