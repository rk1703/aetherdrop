# AetherDrop Free-Tier Firebase Realtime Database Schema

AetherDrop utilizes the free Spark plan of Firebase Realtime Database strictly as an **ephemeral signaling broker and presence registry**. 

> **Important**: File contents, file names, and sensitive plaintext metadata are **NEVER** stored in Firebase. Only cryptographic public keys, encrypted signaling blobs (SDP/ICE), and presence timestamps are stored.

```json
{
  "presence": {
    "$deviceId": {
      "alias": "MacBook Air M2",
      "platform": "macos",
      "lastSeen": 1732185600123,
      "lanIps": ["192.168.1.45"],
      "listenPort": 53317
    }
  },
  "rooms": {
    "$roomPin6Digit": {
      "createdAt": 1732185600,
      "expiresAt": 1732185900,
      "initiatorId": "device_xyz",
      "initiatorPublicKey": "base64_x25519_key",
      "targetId": null,
      "sdpOffer": {
        "type": "offer",
        "sdp": "v=0\r\no=...",
        "from": "device_xyz"
      },
      "sdpAnswer": {
        "type": "answer",
        "sdp": "v=0\r\no=...",
        "from": "device_abc"
      },
      "candidates": {
        "$candidateId": {
          "candidate": "candidate:...",
          "sdpMid": "0",
          "sdpMLineIndex": 0,
          "from": "device_xyz"
        }
      }
    }
  },
  "users": {
    "$uid": {
      "profile": {
        "email": "user@example.com",
        "createdAt": 1732180000
      },
      "devices": {
        "$deviceId": {
          "alias": "Pixel 8 Pro",
          "platform": "android",
          "ed25519PublicKey": "base64_ed25519_pubkey",
          "x25519PublicKey": "base64_x25519_pubkey",
          "fcmToken": "fcm_device_token_for_silent_push",
          "lastSeen": 1732185600
        }
      },
      "inbox": {
        "$transferRequestId": {
          "fromDeviceId": "device_work_pc",
          "senderPublicKey": "base64_x25519_pubkey",
          "encryptedSessionKey": "base64_ciphertext",
          "timestamp": 1732185600,
          "status": "PENDING"
        }
      }
    }
  }
}
```

### Security Rules (Firebase Realtime DB)
```json
{
  "rules": {
    "presence": {
      ".read": "true",
      "$deviceId": {
        ".write": "newData.child('lastSeen').val() > (now - 30000)"
      }
    },
    "rooms": {
      "$roomPin6Digit": {
        ".read": "true",
        ".write": "true",
        ".indexOn": ["expiresAt"]
      }
    },
    "users": {
      "$uid": {
        ".read": "auth != null && auth.uid == $uid",
        ".write": "auth != null && auth.uid == $uid"
      }
    }
  }
}
```
* **Auto-Expiration**: A Cloudflare Worker (or lightweight GitHub Action cron) triggers every 15 minutes to purge expired rooms older than 10 minutes, keeping the database within the 1 GB free allocation indefinitely.
