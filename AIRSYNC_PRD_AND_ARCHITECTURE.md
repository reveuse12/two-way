# TwoWay — Android & macOS Continuity Ecosystem
## Product Requirements Document (PRD) & Technical Architecture (v3.2)

---

## 1. Product Scope, Personas & Commercial SaaS Architecture

### 1.1 Product Definition & Target Audience
**TwoWay** is an ecosystem continuity bridge for users operating a **macOS workstation** alongside an **Android smartphone**.
- **Minimum OS Support:** macOS 13.0+ (Ventura) | Android 12.0+ (API 31+).
- **Core Value Proposition:** High-fidelity Apple Continuity experience (notifications with inline reply, fast file drop, clipboard sync, media controls, call HUD) built with 100% respect for modern OS security sandboxes and Google Play Store policies.
- **Release Strategy:** Core continuity released in **v1.0** (16 weeks / 80 working days); Camera Extension (Phone as Mac Webcam) moved to **v1.1** post-launch to de-risk core delivery.

### 1.2 v1.0 Success Metrics (KPIs)
- **Reconnect Latency:** `< 2.0s` from Mac wake (`NSWorkspace.didWakeNotification`) to active Control Lane on LAN.
- **Notification Delivery Latency:** `< 500ms` end-to-end on local Wi-Fi.
- **Reliability:** `> 99.5%` crash-free sessions across macOS and Android.
- **Onboarding Completion:** `> 75%` of users completing all required Android permission grants and pairing.
- **Monetization:** `3%–5%` Free $\to$ Pro conversion within 60 days of active install.

### 1.3 Commercial Model & Entitlements
```mermaid
flowchart TD
    subgraph FreeTier["Free / Community Tier (Local P2P)"]
        F1["100% Local Wi-Fi (Direct TLS 1.3 via mDNS)"]
        F2["Notification Mirroring & Quick Reply"]
        F3["High-Speed Local File Drop (Unlimited LAN)"]
        F4["Universal Clipboard (QS Tile Trampoline / Mac Paste)"]
        F5["Media Controls & Battery/Wi-Fi Status"]
        F6["Privacy Defaults: Per-App Allowlist & Encrypted Mac Cache"]
    end

    subgraph ProTier["TwoWay Pro ($3.99/mo or $29/yr | ₹249/mo)"]
        P1["Remote Cloud Relay (WebRTC + Signed Signaling)"]
        P2["Monthly TURN Relay Quota (5 GB/mo per user)"]
        P3["FCM Content-Free Push Wake (Cellular Connectivity)"]
        P4["Multi-Device Hub (Up to 3 Macs + 2 Androids)"]
        P5["Multi-Device Dismiss/Reply Synchronization"]
    end
```

### 1.4 Entitlement Infrastructure & Anti-Steering Compliance
- **Unified Entitlement Engine:** **RevenueCat** coordinates subscription state between:
  - **macOS Developer ID Build:** Direct Stripe checkout.
  - **Android Google Play Build:** Google Play Billing Library.
- **Anti-Steering Compliance:** The Android Google Play build contains **zero** links, mentions, or references to Stripe or web billing, strictly observing Google Play's Payments policy.

### 1.5 Relay Cost Model & Carrier NAT Realities
- **The Symmetric NAT Reality:** Mobile carrier networks (CGNAT) are overwhelmingly symmetric, meaning cellular phone $\to$ Mac connections will require TURN relay fallback more frequently than desktop LANs.
- **Hard Spend Cap:**
  - **Relay File Drop:** Strictly capped at **25 MB per transfer** and deducted from the user's **5 GB/month TURN quota**.
  - **Local LAN File Drop:** Completely unlimited (never routes through cloud servers).
  - Notifications, clipboard, and control messages use sub-kilobyte binary payloads that consume `< 20 MB/month` total per user.

---

## 2. Hard Platform Constraints, UX Policies & Implementation Realities

| Platform Constraint | Naive Approach | TwoWay v3.2 Hardened Solution |
| :--- | :--- | :--- |
| **Android $\to$ Mac Clipboard** | Background service or QS Tile direct read (Fails: QS tiles lack window focus). | **Transparent Trampoline Activity:** The Quick Settings Tile and Notification Action fire a `PendingIntent` that launches an invisible, 1-pixel, theme-translucent `Activity` (`ClipboardTrampolineActivity`, `noHistory=true`, zero animation). It gains window focus for `< 50ms`, reads `ClipboardManager.getPrimaryClip()`, hands the payload off to the background service, and finishes. |
| **Clipboard Privacy, Loops & Size** | Read everything blindly and send raw PNGs on Control Lane. | **1. Sensitive Flags:** Honor `ClipDescription.EXTRA_IS_SENSITIVE` (Android 13+); on Android 12, apply password/pattern heuristics. On macOS, ignore pasteboard types marked `org.nspasteboard.ConcealedType` (1Password, Bitwarden, Keychain).<br>**2. Echo Suppression:** 64-bit payload hash cache with a 2-second cooldown suppresses bounce loops.<br>**3. Lane Routing:** Images `> 256 KB` route through the **Bulk Lane** (`FileOffer` with `is_clipboard_image = true`) so Retina screenshots never block notifications. |
| **Messaging & SMS Continuity** | `SmsManager` & `InCallService` (Blocked by Google Play). | **Notification Quick Reply:** Operates via `NotificationListenerService` + `RemoteInput`. Supports Google Messages (SMS **and** RCS), WhatsApp, Signal, and Telegram. Does not claim to be a chat history store; replies remain valid while the notification exists on the phone. |
| **In-Call Controls** | Audio capture or "Reject with SMS". | **Dialer Action HUD:** Intercepts dialer notifications to trigger native "Answer" and "Decline" actions. "Reject with SMS" is excluded (requires restricted `SEND_SMS`). Dialing from Mac triggers an Android heads-up notification with a single-tap call intent, satisfying Android's Background Activity Launch (BAL) restrictions. |
| **OTP / Sensitive Notifications** | Mirror OTP SMS notifications. | **Android 15 Privacy Behavior:** Android 15 conceals sensitive notification content for third-party listeners. TwoWay displays `[Sensitive notification: Content protected by Android]`. We explicitly do **not** market OTP sync. Document manual local ADB bypass for power users (`cmd notification allow_sensitive_notifications`). |
| **File Receive Policy (Android $\to$ Mac)** | Auto-save all incoming files silently. | **Safe-Auto-Save + Executable Guard:** Standard media/documents auto-save to `~/Downloads/TwoWay` (with `com.apple.quarantine` xattr applied). Executables, scripts, and archives (`.app`, `.dmg`, `.pkg`, `.sh`, `.command`, `.zip`) require an explicit Mac confirmation prompt before writing. |
| **Permission Onboarding** | Prompt all 5 system permissions on launch. | **4-Step Progressive Checklist:** Guided setup with visual explainers before each OS prompt: (1) Notification Access + prominent disclosure, (2) Post Notifications, (3) Android 17 Local Network permission, (4) OEM Battery Settings + QS Tile pinning. |
| **Foreground Service Type** | Raw TCP listener or `connectedDevice` (Play scrutiny). | **Spike `remoteMessaging` vs `connectedDevice`:** Target `FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING` (added in Android 14 for cross-device message/notification continuity). Requires `FOREGROUND_SERVICE_REMOTE_MESSAGING` permission and Play Console declaration. |
| **OEM Battery Optimization** | Rely on OS defaults (background death on Samsung/Xiaomi). | **OEM Onboarding Wizard:** First-launch interactive setup walks users through vendor-specific settings (Samsung One UI, Xiaomi HyperOS, Oppo/Vivo) using `dontkillmyapp.com` guidelines. Avoids blanket `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` prompts. |
| **Local Network Permissions** | Silent background network discovery. | **Android 17 & macOS Network Guards:**<br>- macOS: `NSLocalNetworkUsageDescription` + Bonjour entitlements in `Info.plist`.<br>- Android 17: Runtime local network permission prompt during onboarding, with distinct UI diagnostics separating permission denials from Wi-Fi AP isolation. |

---

## 3. Protocol, Networking & Security Engine

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant Mac as macOS App (NWListener :dynamic)
    participant Android as Android App (OkHttp)
    participant Relay as WebRTC / Signaling Server

    Note over Mac,Android: Phase 1: Cryptographic Pairing (First-Time Only)
    Mac->>Mac: Generates self-signed ECDSA P-256 Certificate & binds dynamic port Y
    Mac->>User: Displays QR: twoway://pair?ip=X&port=Y&cert_sha256=Z&nonce=N (exp 120s)
    User->>Android: Scans QR code
    Android->>Android: Generates self-signed ECDSA P-256 Certificate & pins Mac cert_sha256
    Android->>Mac: Initiates Outbound TLS 1.3 to /ws/control (custom X509TrustManager + Keystore KeyManager)
    Android->>Mac: Sends DeviceHello (with pairing_nonce = N)
    Mac->>Mac: Verifies Nonce N (<120s) & stores pinned Android cert
    Note over Mac,Android: (6-digit SAS PIN from TLS transcript shown only during manual IP / relay pairing).

    Note over Mac,Android: Phase 2: Dual-Lane Runtime Architecture (Single Dynamic Port, Phone-Dialed)
    Android->>Mac: 1. Control Lane: wss://mac:Y/ws/control (Persistent)
    Note over Mac,Android: Pings, Notifications, Quick Replies, Clipboard (<=256KB), Media, Battery
    
    User->>Mac: Drops 1GB file onto Dropzone (or Android shares file to Mac)
    Mac->>Android: Control Lane: FileOffer (transfer_id: "f1", name: "archive.zip", size: 1GB)
    Android->>Mac: Control Lane: FileAck (transfer_id: "f1", accepted: true)
    Android->>Mac: 2. Bulk Lane: wss://mac:Y/ws/bulk?transfer_id=f1
    Note over Mac,Android: Bidirectional chunked stream with backpressure; Control Lane stays 100% unblocked.

    Note over Mac,Android: Phase 3: Off-LAN / WebRTC Security
    Android->>Relay: Sends SDP Offer signed with Android ECDSA Identity Key
    Relay->>Mac: Forwards Signed SDP Offer
    Mac->>Mac: Verifies Android signature against pinned key (Prevents Relay MITM)
    Mac->>Relay: Sends Signed SDP Answer
    Relay->>Android: Forwards Signed SDP Answer
    Note over Mac,Android: Control over RTCDataChannel "control"; Bulk over RTCDataChannel "bulk-f1" (TURN fallback).
```

### 3.1 Networking Stack Choices
- **macOS:** Apple `Network.framework` (`NWListener` bound to a **single dynamic port** advertised via Bonjour, `NWConnection`) for low-power sockets without hardcoded port collisions or per-transfer firewall prompts.
- **Android:** **OkHttp** engine (directly or as Ktor's engine) for guaranteed TLS 1.3. Self-signed mTLS uses a **custom `X509TrustManager`** (comparing the leaf SHA-256 fingerprint against the pinned Mac cert) plus an Android Keystore-backed **`KeyManager`** for the client cert (`CertificatePinner` alone cannot pin self-signed certs).
- **Discovery Wrapper (`NsdManager`):** Because `NsdManager` serializes resolves and `ServiceInfoCallback` requires Android 14+ (API 34), Android uses a version-branched wrapper (`resolveService` on API 31–33, `registerServiceInfoCallback` on API 34+) with fast fallback to last-known IP or Cloud Relay.
- **Post-Pairing Discovery Hierarchy:**
  1. **Primary:** mDNS / Bonjour resolution (`_twoway._tcp`).
  2. **Secondary:** Direct probe to last-known local IP (with 2.0-second timeout).
  3. **Tertiary (Pro):** Cloud Relay connection initiated via content-free FCM wake (`{"type": "wake"}`).
- **Off-LAN Bulk Transfers (WebRTC DataChannels):** For v1.0 (DataChannels only), evaluate lightweight **`libdatachannel`** (C++/JNI) vs. a community `libwebrtc` build to avoid shipping heavy video codecs before v1.1. File transfers (up to the 25 MB relay cap) open a dedicated `RTCDataChannel` labeled `bulk-<transfer_id>` (`ordered = true`) using `bufferedAmountLowThreshold` for backpressure.
- **macOS Notification & Pasteboard Mechanics:**
  - `UNUserNotificationCenter` categories with `UNTextInputNotificationAction` must be registered prior to delivery; source Android app icons are attached as `UNNotificationAttachment` thumbnails (since macOS banners always show TwoWay's app icon).
  - `NSPasteboard` has no system change callback; TwoWay polls `NSPasteboard.general.changeCount` on a lightweight timer.
- **Sleep/Wake & Differentiated Notification Queuing:**
  - Mac sleep registers `NSWorkspace.didWakeNotification`.
  - Offline queue on Android applies differentiated TTL:
    - **High Priority (Messages, Calls):** 15-minute TTL.
    - **Low Priority (General alerts):** 3-minute TTL.
    - Queue capped at the 50 most recent items.
  - When Mac wakes, the phone pushes a `SyncDigest` to reconcile states without alert flooding.
- **Multi-Device State Propagation:**
  - When a notification is dismissed or replied to on Mac A, the phone broadcasts `NotificationDismissed` to Mac B to clear its banner.
  - When a notification is dismissed or read on the phone (`onNotificationRemoved`), the phone sends `NotificationRemoved` to all connected Macs.

### 3.2 Complete Wire Protocol (Protobuf Specification)
```protobuf
syntax = "proto3";
package twoway;

message Envelope {
  string message_id = 1;
  uint64 sequence_id = 2; // Monotonically increasing per session for replay protection
  int64 timestamp = 3;
  
  oneof payload {
    Ping ping = 4;
    Pong pong = 5;
    DeviceHello hello = 6;
    Capabilities capabilities = 7;
    NotificationEvent notification = 8;
    NotificationAction action = 9;
    NotificationRemoved notification_removed = 10;
    NotificationDismissed notification_dismissed = 11;
    IconRequest icon_request = 12;
    IconResponse icon_response = 13;
    ClipboardData clipboard = 14;
    MediaControl media = 15;
    BatteryStatus battery = 16;
    FileOffer file_offer = 17;
    FileAck file_ack = 18;
    CallEvent call_event = 19;
    CallAction call_action = 20;
    SyncDigest sync_digest = 21;
    Unpair unpair = 22;
    Error error = 23;
  }
}

message Ping { int64 sent_at = 1; }
message Pong { int64 sent_at = 1; }

message DeviceHello {
  string device_id = 1;
  string device_name = 2;
  string os_version = 3;
  string app_version = 4;
  string pairing_nonce = 5; // Sent during QR pairing to prove freshness (<120s)
}

message Capabilities {
  uint32 protocol_version = 1;
  repeated string supported_features = 2;
}

message NotificationEvent {
  string notification_key = 1;
  string package_name = 2;
  string app_name = 3;
  string icon_hash = 4; // SHA-256 of app icon; Mac requests bytes only on cache miss
  string title = 5;
  string body = 6;
  bool is_sensitive = 7;
  repeated Action actions = 8;
  int64 post_time = 9;
}

message IconRequest { string package_name = 1; string icon_hash = 2; }
message IconResponse { string package_name = 1; string icon_hash = 2; bytes icon_png = 3; }

message Action {
  string action_key = 1;
  string title = 2;
  bool is_quick_reply = 3;
}

message NotificationAction {
  string notification_key = 1;
  string action_key = 2;
  string reply_text = 3; // Populated for RemoteInput inline replies
}

message NotificationRemoved {
  string notification_key = 1; // Phone -> Mac: notification cleared on phone
}

message NotificationDismissed {
  string notification_key = 1; // Phone -> Other Macs: dismissed from Mac A
}

message ClipboardData {
  string text = 1;
  bytes image_png = 2; // Capped at 256 KB; larger images route via FileOffer
  uint64 content_hash = 3; // Used for echo loop suppression
}

message MediaControl {
  enum Command { PLAY = 0; PAUSE = 1; NEXT = 2; PREVIOUS = 3; SEEK = 4; }
  Command command = 1;
  string title = 2;
  string artist = 3;
  bool is_playing = 4;
  int64 position_ms = 5;
}

message BatteryStatus {
  uint32 level_percent = 1;
  bool is_charging = 2;
  string network_type = 3; // "wifi", "5g", "lte"
}

message FileOffer {
  string transfer_id = 1;
  string file_name = 2;
  string mime_type = 3;
  uint64 file_size = 4;
  string sha256_hash = 5;
  bool is_clipboard_image = 6; // True if large screenshot routed to Bulk Lane
}

message FileAck {
  string transfer_id = 1;
  bool accepted = 2;
  string reject_reason = 3;
}

message CallEvent {
  enum State { RINGING = 0; ACTIVE = 1; ENDED = 2; }
  string call_id = 1;
  State state = 2;
  string caller_name = 3;
  string caller_number = 4;
  bool can_answer = 5;
  bool can_decline = 6;
}

message CallAction {
  enum Action { ANSWER = 0; DECLINE = 1; }
  string call_id = 1;
  Action action = 2;
}

message SyncDigest {
  repeated string active_notification_keys = 1;
}

message Unpair {
  string reason = 1;
}

message Error {
  uint32 code = 1;
  string message = 2;
}
```

---

## 4. Engineering Execution Roadmap (16 Weeks / 80 Working Days)

```mermaid
gantt
    title TwoWay 16-Week Production Roadmap (80 Working Days, Excludes Weekends)
    dateFormat  YYYY-MM-DD
    excludes    weekends

    section Phase 0: Spikes & Accounts (Weeks 1–2 | 10d)
    Play Console Setup & Closed Testing Pool (20 testers) :s1, 2026-12-01, 10d
    Spike 0.1: Clipboard Trampoline Activity & Focus       :s2, 2026-12-01, 4d
    Spike 0.2: remoteMessaging FGS & Android 17 Net Perm   :s3, after s2, 3d
    Spike 0.3: OkHttp TLS 1.3 & ECDSA P-256 Pinning        :s4, after s3, 3d

    section Phase 1: Core P2P Bridge & Signing (Weeks 3–6 | 20d)
    Apple DevID Signing, Notarization & CI Pipeline        :p1_1, after s1, 5d
    Protobuf CodeGen & Single-Port Dual-Lane Engine        :p1_2, after s1, 7d
    QR Pairing (TLS 1.3 Pinned ECDSA + Nonce)              :p1_3, after p1_2, 4d
    Notification Mirroring, Icon Cache & Quick Reply       :p1_4, after p1_3, 5d
    Bidirectional File Drop (/ws/bulk + Executable Guard)  :p1_5, after p1_4, 4d

    section Phase 2: Clipboard, Controls & Onboarding (Weeks 7–9 | 15d)
    Clipboard (Trampoline, Sensitive Filters, Bulk Images) :p2_1, after p1_5, 6d
    MediaSessionManager & Menu Bar Battery/Media Widget    :p2_2, after p2_1, 5d
    4-Step Guided Permission Onboarding Flow               :p2_3, after p2_2, 4d

    section Phase 3: Telephony HUD & SaaS (Weeks 10–13 | 20d)
    Dialer Notification HUD (Answer/Decline)               :p3_1, after p2_3, 4d
    WebRTC Signed Signaling & TURN Relay (5GB Quota)       :p3_2, after p3_1, 8d
    FCM Content-Free Wake & Multi-Device Sync              :p3_3, after p3_2, 4d
    RevenueCat Integration (Stripe + Google Play)          :p3_4, after p3_3, 4d

    section Phase 4: Testing, Polish & Launch (Weeks 14–16 | 15d)
    Play Console 14-Day Mandatory Closed Testing           :p4_1, after p3_4, 10d
    OEM Battery Saver Wizard & Sparkle Auto-Updater        :p4_2, after p3_4, 10d
    End-to-End Stress Testing & v1.0 Production Launch     :p4_3, after p4_1, 5d
```

### Detailed Phase Milestones

#### Phase 0: Feasibility Spikes & Account Setup (Weeks 1–2 / 10 Working Days)
- **Spike 0.1 (Clipboard Trampoline):** Validate transparent `ClipboardTrampolineActivity` lifecycle on Android 12–15; confirm clipboard read succeeds in `< 50ms`.
- **Spike 0.2 (Permissions & FGS):** Prototype `FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING`; test Android 17 local network permission prompt.
- **Spike 0.3 (Networking & Crypto):** Verify OkHttp handles custom TLS 1.3 socket factories with self-signed ECDSA P-256 certificate pinning.
- **Store Setup:** Initialize Google Play Console and recruit the 20-tester closed-testing cohort.

#### Phase 1: Core P2P Bridge & Production Signing (Weeks 3–6 / 20 Working Days)
- Establish CI/CD pipeline with automated Apple Developer ID signing and Notarization (runs in parallel with Protobuf/Socket engine).
- Implement single dynamic port dual-lane engine (`/ws/control` and `/ws/bulk`).
- Implement QR pairing with SHA-256 cert fingerprint verification and `DeviceHello.pairing_nonce`.
- Deploy notification mirroring with `icon_hash` caching, `NotificationRemoved` sync, and `RemoteInput` inline quick replies.
- Implement bidirectional chunked file transfer with macOS executable confirmation guard.

#### Phase 2: Clipboard, Controls & Onboarding (Weeks 7–9 / 15 Working Days)
- Mac $\to$ Android instant clipboard sync; Android $\to$ Mac via QS Tile & Notification trampoline.
- Echo suppression, `EXTRA_IS_SENSITIVE` / `ConcealedType` filtering, and Bulk Lane routing for images `> 256 KB`.
- `MediaSessionManager` playback controls and battery indicators in the Mac Menu Bar.
- 4-step progressive permission onboarding flow.

#### Phase 3: Telephony HUD & SaaS Infrastructure (Weeks 10–13 / 20 Working Days)
- Incoming call alert banner with Answer / Decline triggers.
- Cloud Relay setup: WebRTC Data Channels (`control` + `bulk-<id>`) with ECDSA-signed SDP offers/answers + TURN fallback with 5 GB/mo quota enforcement.
- FCM content-free push wake and multi-device `NotificationDismissed` sync.
- RevenueCat integration for Stripe (Mac) and Play Billing (Android).

#### Phase 4: Closed Testing, Polish & v1.0 Launch (Weeks 14–16 / 15 Working Days)
- Run the mandatory **14-day continuous closed-testing track** on Google Play in parallel with building the OEM battery-saver wizard and Sparkle macOS updater.
- End-to-end stress testing against KPI targets (`< 2s` wake reconnect, `< 500ms` LAN notification delivery).
- Public v1.0 Launch. *(CoreMediaIO Camera Extension begins immediately as v1.1).*

---

## 5. Pinned Stack Decisions

| Layer | Technology / Library | Purpose & Notes |
| :--- | :--- | :--- |
| **Android App** | Kotlin, Jetpack Compose (Material 3), Coroutines/Flow | Native UI + background service (`remoteMessaging`). |
| **Android Networking** | OkHttp (TLS 1.3 + custom `X509TrustManager` & Keystore `KeyManager`), version-branched `NsdManager` | Self-signed mTLS pinning; `resolveService` (API 31–33) / `registerServiceInfoCallback` (API 34+). |
| **Android Storage** | `Room` + `DataStore` | Per-app notification allowlists, pinned peer certs, and offline TTL queue. |
| **Android QR Pairing** | `CameraX` + `ML Kit Barcode Scanning` (or GMS Code Scanner) | Scans Mac pairing QR; GMS Code Scanner avoids requiring `CAMERA` permission in v1.0. |
| **macOS App** | Swift 5.10+/6, SwiftUI (`MenuBarExtra`) + AppKit (`NSPasteboard`, `NSWorkspace`) | Native menu bar daemon, `changeCount` pasteboard polling, sleep/wake reconnect. |
| **macOS Networking & UI** | `Network.framework` (`NWListener` dynamic port, `NWProtocolWebSocket`), `UNUserNotificationCenter` | Pre-registered `UNNotificationCategory` for inline replies; `UNNotificationAttachment` for source app icons. |
| **macOS QR & Storage** | `CoreImage` (`CIFilter.qrCodeGenerator`), Keychain, SQLCipher/SQLite | Generates pairing QR; stores identity keys and encrypted notification/icon cache. |
| **Protobuf & Schema** | `buf` + `swift-protobuf` (macOS) + `protobuf-kotlin-lite` (Android) | Schema discipline, breaking-change checks, and minimal Android APK size. |
| **Off-LAN P2P (v1.0)** | `libdatachannel` (evaluated vs. community `libwebrtc`) | DataChannels only (`control` + `bulk-<id>`) for v1.0; full WebRTC video deferred to v1.1. |
| **Backend (Pro Tier)** | FastAPI (Python) or NestJS (TypeScript) + Postgres + Redis queue | Auth, device registry, WebRTC signed signaling, FCM wake queue, Stripe/Play/RevenueCat webhooks. |
| **TURN Relay** | `coturn` (self-hosted) or managed TURN | Ephemeral REST credentials enforcing the 5 GB/mo per-user relay quota. |
| **Billing** | RevenueCat + Stripe (Mac DevID) + Google Play Billing (Android) | Unified entitlement state; zero web/Stripe references inside the Play Store app. |
| **Observability** | Sentry (with `beforeSend` scrubbing) | Crash reporting strictly scrubbed of notification text, clipboard payloads, and filenames. |
| **CI & Distribution** | GitHub Actions, Fastlane, `notarytool`, Sparkle (macOS) | Automated builds, Developer ID signing/notarization, and Play App Bundle releases. |
| **Camera (v1.1)** | `CameraX` + `MediaCodec` (Android) + `CoreMediaIO` Camera Extension (macOS) | User-initiated phone-as-webcam pipeline deferred to v1.1. |
