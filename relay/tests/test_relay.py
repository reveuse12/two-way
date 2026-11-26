import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "signaling"))
from server import MAX_RELAY_FILE_BYTES, TURN_MONTHLY_QUOTA_BYTES, RelayBackend, RelayMessage


class RelayBackendTests(unittest.TestCase):
    def setUp(self):
        self.backend = RelayBackend(turn_secret="unit-test-secret")
        self.backend.register_device("u1", "mac-1")
        self.backend.register_device("u1", "pixel-9", fcm_token="fcm-tok-123")
        self.backend.register_device("u2", "other-mac")

    def test_free_user_blocked_from_turn_and_fcm(self):
        code, body = self.backend.issue_turn_credentials("u1")
        self.assertEqual(code, 403)
        fcm_code, _ = self.backend.send_content_free_fcm_wake("u1")
        self.assertEqual(fcm_code, 403)

    def test_revenuecat_webhook_activates_pro_and_turn_credentials(self):
        res = self.backend.handle_revenuecat_webhook({"type": "INITIAL_PURCHASE", "app_user_id": "u1"})
        self.assertEqual(res["status"], 200)
        self.assertTrue(res["is_pro"])

        code, creds = self.backend.issue_turn_credentials("u1")
        self.assertEqual(code, 200)
        self.assertEqual(creds["remaining_bytes"], TURN_MONTHLY_QUOTA_BYTES)
        self.assertEqual(creds["max_file_bytes"], MAX_RELAY_FILE_BYTES)
        self.assertIn(":u1", creds["username"])

    def test_turn_monthly_quota_enforced(self):
        self.backend.handle_revenuecat_webhook({"type": "INITIAL_PURCHASE", "app_user_id": "u1"})
        code, _ = self.backend.record_turn_usage("u1", TURN_MONTHLY_QUOTA_BYTES)
        self.assertEqual(code, 200)

        code2, body2 = self.backend.issue_turn_credentials("u1")
        self.assertEqual(code2, 429)
        self.assertIn("quota", body2["error"].lower())

        # Expiration revokes Pro
        self.backend.handle_revenuecat_webhook({"type": "EXPIRATION", "app_user_id": "u1"})
        code3, _ = self.backend.issue_turn_credentials("u1")
        self.assertEqual(code3, 403)

    def test_signed_signaling_enforces_account_isolation_and_signature(self):
        # Cross-account rejected
        code, _ = self.backend.enqueue_signed_signal(
            RelayMessage(from_device="mac-1", to_device="other-mac", kind="sdp_offer", payload_b64="c2Rw", signature_b64="c2ln")
        )
        self.assertEqual(code, 403)

        # Unsigned rejected
        code2, _ = self.backend.enqueue_signed_signal(
            RelayMessage(from_device="mac-1", to_device="pixel-9", kind="sdp_offer", payload_b64="c2Rw", signature_b64="")
        )
        self.assertEqual(code2, 400)

        # Signed same-account queued and drained
        code3, _ = self.backend.enqueue_signed_signal(
            RelayMessage(from_device="mac-1", to_device="pixel-9", kind="sdp_offer", payload_b64="c2Rw", signature_b64="c2ln")
        )
        self.assertEqual(code3, 200)
        drained = self.backend.drain_signals("pixel-9")
        self.assertEqual(len(drained), 1)
        self.assertEqual(drained[0]["kind"], "sdp_offer")
        self.assertEqual(self.backend.drain_signals("pixel-9"), [])

    def test_fcm_wake_is_strictly_content_free(self):
        self.backend.handle_revenuecat_webhook({"type": "RENEWAL", "app_user_id": "u1"})
        code, body = self.backend.send_content_free_fcm_wake("u1")
        self.assertEqual(code, 200)
        self.assertEqual(body["payload"], {"type": "wake"})
        self.assertEqual(self.backend.wake_log[0]["data"], {"type": "wake"})


if __name__ == "__main__":
    unittest.main(verbosity=2)
