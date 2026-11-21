# AetherDrop Wire & Cryptographic Protocols

## 1. Cryptographic Handshake & Key Agreement

All communication channels (whether LAN HTTP/2 or WAN WebRTC DataChannels) enforce End-to-End Encryption (E2EE).

```
Sender (Device A)                                     Receiver (Device B)
  │                                                      │
  │─── 1. Handshake Request (A_pub, Nonce_A, SessionID) ─►│
  │                                                      │
  │◄── 2. Handshake Reply (B_pub, Nonce_B, SAS_Commit) ──│
  │                                                      │
[ Compute Shared Secret K via X25519(A_priv, B_pub) ]     [ Compute Shared Secret K via X25519(B_priv, A_pub) ]
[ Derive K_enc, K_mac via HKDF-SHA256(K, Nonce_A || Nonce_B) ]
  │                                                      │
  │─── 3. Session Ready (Encrypted with K_enc) ─────────►│
  │                                                      │
```

### 1.1 Key Primitives
* **Key Agreement**: X25519 (ECDH over Curve25519)
* **Identity & Signatures**: Ed25519
* **Symmetric Cipher**: ChaCha20-Poly1305 (256-bit key, 96-bit nonce, 128-bit MAC tag)
* **Key Derivation**: HKDF-SHA256
* **Short Authentication String (SAS)**: 4-digit verification code or emoji sequence derived from HKDF to protect against active Man-in-the-Middle (MITM) attacks during ad-hoc pairing.

---

## 2. Packet & Message Framing

All messages over the WebRTC DataChannel and Local HTTP WebSocket/Stream follow a binary/JSON framing protocol.

### 2.1 Control Frame (JSON)
Used for session negotiation, transfer invitations, and acknowledgment.
```json
{
  "type": "TRANSFER_OFFER",
  "sessionId": "a8f9c1e0-b32d-4819-a1fc-3d2b9981e823",
  "timestamp": 1732185600,
  "contentType": "FILES",
  "totalBytes": 104857600,
  "payload": {
    "files": [
      {
        "id": "f_1",
        "name": "project_report.pdf",
        "size": 10485760,
        "mime": "application/pdf",
        "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
      }
    ]
  }
}
```

### 2.2 Data Chunk Frame (Binary)
High-throughput transfers stream binary frames to minimize JSON serialization overhead:
```
+-------------------------------------------------------------------------+
|                              DATA CHUNK FRAME                           |
+-------------------+-------------------+----------------+----------------+
| Field             | Type              | Size           | Description    |
+-------------------+-------------------+----------------+----------------+
| magic             | uint8             | 1 byte (0xAD)  | Protocol Magic |
| chunkType         | uint8             | 1 byte         | 0x01 = File    |
| fileIndex         | uint16            | 2 bytes        | File ID index  |
| chunkIndex        | uint32            | 4 bytes        | Sequence num   |
| nonce             | byte array        | 12 bytes       | Per-chunk IV   |
| payloadLength     | uint32            | 4 bytes        | Length N       |
| encryptedPayload  | byte array        | N bytes        | Ciphertext     |
| macTag            | byte array        | 16 bytes       | Poly1305 MAC   |
+-------------------+-------------------+----------------+----------------+
```

### 2.3 Chunk Sizing & Backpressure Management
* **Chunk Size**: Dynamically tuned between **64 KB** (WAN WebRTC) and **512 KB** (LAN HTTP/2).
* **Backpressure**: WebRTC DataChannels buffer outgoing data in memory (`bufferedAmount`).
  * If `bufferedAmount > 8 MB`, the sender halts reading from disk.
  * Resumes when `bufferedAmountLow` event triggers (drops below 1 MB).
  * This guarantees constant memory usage (<50 MB RAM) even when transferring 50+ GB files.
