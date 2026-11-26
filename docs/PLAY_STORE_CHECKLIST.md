# Google Play Closed Testing & Release Checklist (Phase 4)

1. **Developer Account & Closed Testing (Mandatory for new personal accounts):**
   - Enroll 20+ opted-in testers across Samsung, Xiaomi, Pixel, and Oppo/OnePlus devices.
   - Maintain an active closed-testing track for **14 continuous days** before applying for Production access.
2. **Foreground Service Declaration (App Content):**
   - Declare `FOREGROUND_SERVICE_REMOTE_MESSAGING` for cross-device notification & message continuity.
3. **Notification Access Disclosure & Data Safety Form:**
   - Prominent in-app disclosure shown *before* opening `ACTION_NOTIFICATION_LISTENER_SETTINGS`.
   - Data Safety form states local LAN E2EE processing (TLS 1.3 pinned ECDSA P-256), zero third-party notification storage, and content-free FCM wake pings (`{"type":"wake"}`).
4. **Anti-Steering Compliance:**
   - Verify zero links, buttons, or mentions of Stripe / external web checkout exist in the Play Store APK/AAB.
