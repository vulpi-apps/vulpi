# Native Remote Push Notifications (`vulpi.plugins.push`)

`vulpi.plugins.push` provides capability-gated remote push notifications across Android, iOS, macOS, and desktop hosts without forcing proprietary push relays.

## Transports

- **Android**: First-class **UnifiedPush** distributor discovery and registration (`org.unifiedpush.android.distributor.REGISTER` / `UNREGISTER`), keeping FOSS and F-Droid builds free of Google Play Services. An optional reflection-based **FCM** adapter hook is available when explicitly selected (`transport: "fcm"`).
- **iOS / macOS**: Native **APNs** via `UNUserNotificationCenter` and `UIApplicationDelegate` remote notification token and payload callbacks.
- **Linux / Windows**: Optional UnifiedPush / Web Push endpoint bridge (`VULPI_UNIFIEDPUSH_ENDPOINT` on Linux), failing closed with `UnsupportedError` when no bridge is configured.

## Deny-by-Default Capabilities

Remote push commands are denied by default. Apps must opt in via `vulpi.capabilities.json`:

```json
{
  "capabilities": {
    "allow": [
      {
        "window": "main",
        "commands": ["push:register", "push:receive"],
        "origins": ["vulpi://app"]
      }
    ]
  }
}
```

- `push:register`: gates `push.register`, `push.unregister`, `push.get_permission_state`, `push.request_permission`, and `push.get_endpoint`.
- `push:receive`: gates `push.deliver_incoming` and incoming `push:received` / `push:opened` IPC events.

## Commands and Events

| Command | Capability | Description |
| --- | --- | --- |
| `push.register` | `push:register` | Register with UnifiedPush, APNs, FCM, or Web Push and return endpoint/token |
| `push.unregister` | `push:register` | Revoke local push registration |
| `push.get_permission_state` | `push:register` | Query OS notification permission state without prompting |
| `push.request_permission` | `push:register` | Prompt for OS notification authorization |
| `push.get_endpoint` | `push:register` | Return the active cached registration |
| `push.deliver_incoming` | `push:receive` | Validate and deliver an incoming/opened push payload |

Origin-gated IPC events:

- `push:received`: emitted when a remote push notification arrives.
- `push:opened`: emitted when a user taps a notification.
- `push:token_refreshed`: emitted when the push endpoint or APNs/FCM device token rotates.

## End-to-End Encrypted Payloads (RFC 8291)

`push.deliver_incoming` and native push callbacks validate RFC 8291 (`aes128gcm`) and legacy `aesgcm` encrypted envelopes (`EncryptedEnvelope`) so application servers can send ciphertext through untrusted push relays without exposing plaintext message bodies.
