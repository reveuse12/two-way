import base64
import hashlib
import hmac
import json
import time
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple


TURN_MONTHLY_QUOTA_BYTES = 5 * 1024 * 1024 * 1024  # 5 GB / month
MAX_RELAY_FILE_BYTES = 25 * 1024 * 1024          # 25 MB / transfer


@dataclass
class UserEntitlement:
    user_id: str
    is_pro: bool = False
    turn_bytes_used: int = 0
    fcm_tokens: List[str] = field(default_factory=list)


@dataclass
class RelayMessage:
    from_device: str
    to_device: str
    kind: str  # "sdp_offer" | "sdp_answer" | "ice"
    payload_b64: str
    signature_b64: str
    created_at: float = field(default_factory=time.time)


class RelayBackend:
    """Core TwoWay Pro signaling, TURN quota, FCM wake, and RevenueCat webhook engine."""

    def __init__(self, turn_secret: str = "dev-turn-secret", turn_host: str = "turn.twoway.app"):
        self.turn_secret = turn_secret
        self.turn_host = turn_host
        self.users: Dict[str, UserEntitlement] = {}
        self.devices: Dict[str, str] = {}  # device_id -> user_id
        self.pending_signals: Dict[str, List[RelayMessage]] = {}
        self.wake_log: List[dict] = []

    def register_device(self, user_id: str, device_id: str, fcm_token: Optional[str] = None) -> dict:
        user = self.users.setdefault(user_id, UserEntitlement(user_id=user_id))
        self.devices[device_id] = user_id
        if fcm_token and fcm_token not in user.fcm_tokens:
            user.fcm_tokens.append(fcm_token)
        return {"user_id": user_id, "device_id": device_id, "is_pro": user.is_pro}

    def handle_revenuecat_webhook(self, event: dict) -> dict:
        event_type = event.get("type", "")
        user_id = event.get("app_user_id", "")
        if not user_id:
            return {"status": 400, "error": "Missing app_user_id"}
        user = self.users.setdefault(user_id, UserEntitlement(user_id=user_id))
        if event_type in ("INITIAL_PURCHASE", "RENEWAL", "UNCANCELLATION"):
            user.is_pro = True
        elif event_type in ("EXPIRATION", "CANCELLATION", "BILLING_ISSUE"):
            user.is_pro = False
        return {"status": 200, "user_id": user_id, "is_pro": user.is_pro}

    def issue_turn_credentials(self, user_id: str, ttl_seconds: int = 3600) -> Tuple[int, dict]:
        user = self.users.get(user_id)
        if not user or not user.is_pro:
            return 403, {"error": "TwoWay Pro subscription required for cloud relay"}
        if user.turn_bytes_used >= TURN_MONTHLY_QUOTA_BYTES:
            return 429, {"error": "Monthly 5 GB TURN quota exceeded"}

        expiry = int(time.time()) + ttl_seconds
        username = f"{expiry}:{user_id}"
        mac = hmac.new(self.turn_secret.encode("utf-8"), username.encode("utf-8"), hashlib.sha1).digest()
        password = base64.b64encode(mac).decode("ascii")
        remaining = TURN_MONTHLY_QUOTA_BYTES - user.turn_bytes_used
        return 200, {
            "uris": [f"turn:{self.turn_host}:3478?transport=udp", f"turns:{self.turn_host}:5349?transport=tcp"],
            "username": username,
            "password": password,
            "ttl": ttl_seconds,
            "remaining_bytes": remaining,
            "max_file_bytes": MAX_RELAY_FILE_BYTES,
        }

    def record_turn_usage(self, user_id: str, bytes_transferred: int) -> Tuple[int, dict]:
        user = self.users.get(user_id)
        if not user or not user.is_pro:
            return 403, {"error": "Pro required"}
        if bytes_transferred < 0:
            return 400, {"error": "Invalid byte count"}
        user.turn_bytes_used += bytes_transferred
        if user.turn_bytes_used > TURN_MONTHLY_QUOTA_BYTES:
            return 429, {"error": "Quota exceeded", "turn_bytes_used": user.turn_bytes_used}
        return 200, {"turn_bytes_used": user.turn_bytes_used, "remaining_bytes": TURN_MONTHLY_QUOTA_BYTES - user.turn_bytes_used}

    def enqueue_signed_signal(self, msg: RelayMessage) -> Tuple[int, dict]:
        if msg.from_device not in self.devices or msg.to_device not in self.devices:
            return 404, {"error": "Unknown device"}
        if self.devices[msg.from_device] != self.devices[msg.to_device]:
            return 403, {"error": "Devices belong to different accounts"}
        if not msg.signature_b64:
            return 400, {"error": "Signed SDP/ICE signature required"}
        self.pending_signals.setdefault(msg.to_device, []).append(msg)
        return 200, {"queued": True}

    def drain_signals(self, device_id: str) -> List[dict]:
        items = self.pending_signals.pop(device_id, [])
        return [
            {
                "from_device": m.from_device,
                "kind": m.kind,
                "payload_b64": m.payload_b64,
                "signature_b64": m.signature_b64,
            }
            for m in items
        ]

    def send_content_free_fcm_wake(self, user_id: str) -> Tuple[int, dict]:
        user = self.users.get(user_id)
        if not user or not user.is_pro:
            return 403, {"error": "Pro subscription required"}
        if not user.fcm_tokens:
            return 404, {"error": "No FCM token registered"}
        # Content-free wake ping: zero notification text/metadata sent to Google FCM
        pings = []
        for token in user.fcm_tokens:
            entry = {"token": token, "data": {"type": "wake"}}
            self.wake_log.append(entry)
            pings.append(entry)
        return 200, {"dispatched": len(pings), "payload": {"type": "wake"}}
