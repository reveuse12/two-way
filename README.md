# TwoWay

Native **Android ↔ macOS** continuity ecosystem — notification mirroring with inline replies, universal clipboard, high-speed local file drop, media controls, battery status, and incoming call HUD.

Built with **Swift / SwiftUI** on macOS and **Kotlin / Jetpack Compose** on Android, using a **local-first P2P** architecture (zero cloud required on Wi-Fi) with an optional encrypted **WebRTC + TURN** relay for off-LAN connectivity.

---

## Download

| Platform | Requirement | Download |
| :--- | :--- | :--- |
| **macOS** (`TwoWay-v1.0.dmg`) | macOS 13.0+ (Ventura) | [Download from GitHub Releases](https://github.com/reveuse12/two-way/releases) |
| **Android** (`app-release.apk` / Play Store) | Android 12+ (API 31+) | [Download APK from GitHub Releases](https://github.com/reveuse12/two-way/releases) *(Google Play link pending 14-day closed testing)* |

> **Note:** Build the macOS DMG locally anytime with `./macos/scripts/package_dmg.sh` (outputs to `macos/dist/TwoWay-v1.0.dmg`), and build the Android APK from `android/` in Android Studio.

---

## Architecture

```mermaid
flowchart LR
    Phone["Android (Kotlin + OkHttp)"] <== "LAN: Pinned TLS 1.3 (/ws/control & /ws/bulk)" ==> Mac["macOS (Swift + NWListener)"]
    Phone <-. "Off-LAN Pro: WebRTC DataChannels + Signed SDP" .-> Relay["Signaling + coturn + FCM Wake"] <-.-> Mac
```

- **Discovery & Security:** Bonjour (`_twoway._tcp`) + `NsdManager`, QR pairing (`twoway://pair?...`) with 120s nonce and pinned self-signed ECDSA P-256 certificates over TLS 1.3.
- **Dual-Lane Transport:** Persistent `/ws/control` for pings, notifications, clipboard (`<= 256 KB`), media, and call events; dedicated `/ws/bulk` for large file transfers and screenshots (`> 256 KB`) with SHA-256 verification.
- **Platform-Compliant Design:** No restricted Android `SMS`, `CALL_LOG`, `AccessibilityService`, or `MANAGE_EXTERNAL_STORAGE` permissions. Uses `NotificationListenerService` + `RemoteInput`, `FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING`, and a translucent `ClipboardTrampolineActivity`.

---

## Features

- **Notification Mirroring & Quick Reply:** Native macOS banners with source app icons, `RemoteInput` inline replies, `NotificationRemoved` sync, and multi-Mac dismissal propagation.
- **Universal Clipboard:** Automatic Mac → Android sync (`NSPasteboard` `changeCount` polling) and 1-tap Android → Mac via Quick Settings tile trampoline, with 2s echo suppression and sensitive/concealed-type filtering.
- **Bidirectional File Drop:** Full-speed local Wi-Fi streaming into `~/Downloads/TwoWay` (with `com.apple.quarantine` + executable confirmation guard) and Android `Downloads/TwoWay` via `MediaStore` + Share Sheet (`ACTION_SEND`).
- **Media Controls & Battery:** Live phone battery %, charging state, network type, and playback controls (`MediaSessionManager`) in the macOS Menu Bar.
- **Call HUD:** Incoming dialer call alerts with **Answer** and **Decline** actions.
- **Pro Cloud Relay (`relay/`):** Signed WebRTC signaling, `coturn` ephemeral credentials with a 5 GB/month TURN quota (25 MB max relay file), content-free FCM `{"type": "wake"}` pings, and RevenueCat entitlements (Stripe on Mac, Play Billing on Android).

---

## Repository Structure

```text
.
├── proto/twoway/v1/envelope.proto   # Canonical Protobuf wire schema
├── macos/                           # Swift Package (TwoWayCore, TwoWayMac, TwoWaySpikeRunner)
│   └── scripts/package_dmg.sh       # Release .app + Developer ID signing + Notarization + DMG
├── android/                         # Kotlin + Jetpack Compose Gradle project (minSdk 31, targetSdk 37)
├── relay/                           # Pro signaling backend, coturn config, and unit tests
├── docs/PLAY_STORE_CHECKLIST.md     # 14-day / 20-tester closed testing & Play compliance checklist
├── AIRSYNC_PRD_AND_ARCHITECTURE.md  # Full PRD & technical specification (v3.2)
└── .github/workflows/ci.yml         # CI for relay, macOS, and Android
```

---

## Quick Start & Testing

### 1. macOS App & Spike Suite
```bash
# Build & launch the macOS Menu Bar + Landing Page
cd macos
swift build
swift run TwoWayMac

# Run all 8 Phase 0–4 & edge-case tests
swift run TwoWaySpikeRunner

# Build release DMG
./scripts/package_dmg.sh
```

### 2. Android App
Open `android/` in **Android Studio**:
- Run `Phase0SpikeTests` (`android/app/src/test/java/com/twoway/app/Phase0SpikeTests.kt`) for unit & edge-case tests.
- Deploy `app` to your Android phone, paste or scan the Mac's `twoway://pair?...` URI, and complete the 4-step Setup Checklist.

### 3. Relay Backend Tests
```bash
python3 -m unittest discover -s relay/tests -v
```

---

## Documentation
- [PRD & Technical Architecture](AIRSYNC_PRD_AND_ARCHITECTURE.md)
- [Google Play Closed Testing & Release Checklist](docs/PLAY_STORE_CHECKLIST.md)
