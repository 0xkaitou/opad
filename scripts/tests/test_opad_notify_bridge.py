import importlib.machinery
import importlib.util
import json
from pathlib import Path
import unittest

SCRIPT = Path(__file__).resolve().parents[2] / "tools" / "opad-notify-bridge"


def load_module():
    loader = importlib.machinery.SourceFileLoader("opad_notify_bridge", str(SCRIPT))
    spec = importlib.util.spec_from_loader("opad_notify_bridge", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


class TestOpadNotifyBridge(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_module()

    def test_base_url_normalizes_host_port_and_scheme(self):
        self.assertEqual(self.mod.base_url("100.64.0.12"), "http://100.64.0.12:8491")
        self.assertEqual(self.mod.base_url("100.64.0.12:9000/"), "http://100.64.0.12:9000")
        self.assertEqual(self.mod.base_url("http://ipad.local:8491/"), "http://ipad.local:8491")

    def test_chrome_web_push_and_markup_preserve_content(self):
        payload = self.mod.build_payload_from_dbus(
            "Google Chrome",
            0,
            "",
            "<b>@alice</b> replied",
            "Check this &amp; ship it<br>now",
            [],
            {"urgency": 1, "desktop-entry": "google-chrome"},
            5000,
        )
        self.assertEqual(
            payload,
            {
                "summary": "@alice replied",
                "body": "Check this & ship it\nnow",
                "app": "Google Chrome",
                "urgency": "normal",
                "groupKey": "google-chrome",
                "timeout": 5000,
            },
        )

    def test_skips_noisy_apps_and_transient_notifications(self):
        self.assertIsNone(
            self.mod.build_payload_from_dbus("omarchy-action", 0, "", "Volume", "50%", [], {}, 2000)
        )
        self.assertIsNone(
            self.mod.build_payload_from_dbus("Google Chrome", 0, "", "Ephemeral", "", [], {"transient": True}, 0)
        )

    def test_body_only_promotes_and_replaces_id_and_bearer_header(self):
        payload = self.mod.build_payload_from_dbus(
            "Chromium",
            42,
            "",
            "",
            "Your code is 482910",
            [],
            {"urgency": 2, "resident": True},
            0,
        )
        self.assertEqual(payload["summary"], "Your code is 482910")
        self.assertNotIn("body", payload)
        self.assertEqual(payload["urgency"], "critical")
        self.assertTrue(payload["sticky"])
        self.assertEqual(payload["replacesId"], "dbus:Chromium:42")

        req = self.mod.build_request(payload, target_url="http://100.64.0.12:8491", token="secret-tok")
        self.assertEqual(req.full_url, "http://100.64.0.12:8491/v1/notify")
        self.assertEqual(req.get_header("Authorization"), "Bearer secret-tok")
        self.assertEqual(json.loads(req.data.decode("utf-8"))["summary"], "Your code is 482910")

    def test_print_service_unit(self):
        unit = self.mod.render_systemd_unit("http://100.64.0.12:8491")
        self.assertIn("Environment=OPAD_URL=http://100.64.0.12:8491", unit)
        self.assertIn("ExecStart=%h/.local/bin/opad-notify-bridge", unit)


if __name__ == "__main__":
    unittest.main()
