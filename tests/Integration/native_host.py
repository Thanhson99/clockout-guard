"""Black-box Chrome framing tests against the debug native host."""

import concurrent.futures
import json
import os
from pathlib import Path
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time
import unittest
import uuid


BINARY = Path(sys.argv.pop(1)).resolve()
ORIGIN = "chrome-extension://" + "a" * 32 + "/"
HEARTBEAT = {"version": 1, "provider": "base.vn", "kind": "heartbeat"}


def frame(payload):
    content = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
    return struct.pack("<I", len(content)) + content


class NativeHostTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        directory = Path(self.temporary.name)
        self.host = directory / "host"
        shutil.copy2(BINARY, self.host)
        (directory / "allowed-origin").write_text(ORIGIN + "\n", encoding="utf-8")
        self.support = directory / "storage"

    def send(self, data, origin=ORIGIN):
        run = subprocess.run(
            [self.host, origin],
            input=data,
            capture_output=True,
            check=True,
            timeout=10,
            env={**os.environ, "CLOCKOUT_TEST_SUPPORT": str(self.support)},
        )
        self.assertEqual(run.stderr, b"")
        messages = []
        remaining = run.stdout
        while remaining:
            length = struct.unpack("<I", remaining[:4])[0]
            payload = remaining[4:4 + length]
            self.assertEqual(len(payload), length)
            messages.append(json.loads(payload))
            remaining = remaining[4 + length:]
        return messages

    def snapshot(self, day="2015-11-17", observed=None):
        return {
            "version": 1, "provider": "base.vn", "kind": "snapshot",
            "observedAt": time.time() if observed is None else observed,
            "rows": [{"day": day, "punches": [{"inMinute": 471, "outMinute": 1082}]}],
        }

    def test_valid_stream(self):
        self.assertEqual(self.send(frame(HEARTBEAT) + frame(self.snapshot())), [{"ok": True}] * 2)
        path = self.support / "attendance-v1.json"
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.support.stat().st_mode), 0o700)
        saved = json.loads(path.read_bytes())
        self.assertEqual(saved["schema"], 1)
        self.assertIn("2015-11-17", json.dumps(saved))

    def test_ping_receipt_and_legacy_heartbeat(self):
        request_id = str(uuid.uuid4()).upper()
        ping = {"kind": "ping", "version": 1, "requestId": request_id}
        expected = {"ok": True, "type": "PONG", "requestId": request_id, "schemaVersion": 1}
        self.assertEqual(self.send(frame(ping) + frame(HEARTBEAT)), [expected, {"ok": True}])

        path = self.support / "attendance-v1.json"
        saved = json.loads(path.read_bytes())
        self.assertEqual(saved["records"], [])
        self.assertNotIn("lastSuccess", saved)
        saved["bridgeTest"] = {"id": request_id, "requestedAt": time.time() - 978307200}
        path.write_text(json.dumps(saved))
        self.assertEqual(self.send(frame(ping)), [{**expected, "testID": request_id}])
        report = {"base": "absent", "parser": "waiting", "sync": "idle", "latencyMs": 12,
                  "extensionVersion": "0.1.0", "testID": request_id}
        message = {"kind": "diagnostics", "version": 1, "diagnostic": report}
        self.assertEqual(self.send(frame(message)), [{"ok": True}])
        saved = json.loads(path.read_bytes())
        self.assertNotIn("bridgeTest", saved)
        self.assertEqual(saved["bridgeTestReceipt"], saved["bridgeReceipt"])
        self.assertNotIn("lastSuccess", saved)

    def test_invalid_ping_and_storage_failure(self):
        request_id = str(uuid.uuid4()).upper()
        ping = {"kind": "ping", "version": 1, "requestId": request_id}
        for message in ({**ping, "requestId": "invalid"}, {**ping, "extra": "synthetic"}):
            self.assertEqual(self.send(frame(message)), [{"ok": False, "error": "invalidSchema"}])
        self.support.touch()
        self.assertEqual(self.send(frame(ping)), [{
            "ok": False, "type": "PONG", "requestId": request_id, "schemaVersion": 1, "error": "storageFailure",
        }])
        self.assertEqual(self.send(frame(self.snapshot())), [{"ok": False, "error": "storageFailure"}])

    def test_invalid_frames(self):
        cases = [
            (b"\x04", "invalidLength"),
            (struct.pack("<I", 0), "invalidLength"),
            (struct.pack("<I", 5) + b"{}", "invalidLength"),
            (struct.pack("<I", 65537), "oversizedMessage"),
            (frame(b"{broken"), "invalidJSON"),
        ]
        for message, error in cases:
            with self.subTest(error=error):
                self.assertEqual(self.send(message), [{"ok": False, "error": error}])
        self.assertEqual(self.send(b""), [])

    def test_schema_and_origin(self):
        cases = [
            ({**HEARTBEAT, "name": "synthetic"}, "invalidSchema"),
            ({**HEARTBEAT, "version": 2}, "unsupportedVersion"),
            ({**HEARTBEAT, "provider": "other"}, "unsupportedProvider"),
            (self.snapshot(day="2020-02-30"), "invalidSchema"),
            (self.snapshot(observed=time.time() - 600), "invalidSchema"),
            ({**self.snapshot(), "rows": [{"day": "2015-11-17", "punches": [{"inMinute": 450, "extra": 1}]}]}, "invalidSchema"),
        ]
        for message, error in cases:
            with self.subTest(error=error):
                self.assertEqual(self.send(frame(message)), [{"ok": False, "error": error}])
        self.assertEqual(self.send(frame(HEARTBEAT), ORIGIN.replace("a" * 32, "b" * 32)),
                         [{"ok": False, "error": "invalidOrigin"}])
        self.assertFalse(self.support.exists())

    def test_concurrent_writes_are_merged(self):
        days = [f"2020-10-{index:02d}" for index in range(1, 19)]
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            for result in pool.map(lambda day: self.send(frame(self.snapshot(day))), days):
                self.assertEqual(result, [{"ok": True}])
        data = (self.support / "attendance-v1.json").read_text(encoding="utf-8")
        for day in days:
            self.assertIn(day, data)
        self.assertEqual(len(list(self.support.iterdir())), 2)

    def test_issue_recovery_preserves_verification_of_unchanged_days(self):
        first = self.snapshot(observed=time.time() - 10)
        self.assertEqual(self.send(frame(first)), [{"ok": True}])
        snapshot_file = self.support / "attendance-v1.json"
        before = json.loads(snapshot_file.read_bytes())
        metadata = {"version": 1, "provider": "base.vn", "kind": "snapshot"}
        issue = {**metadata, "observedAt": time.time() - 5, "issue": "unsupportedDOM"}
        recovery = {**metadata, "observedAt": time.time(), "rows": []}
        self.assertEqual(self.send(frame(issue) + frame(recovery)), [{"ok": True}] * 2)
        after = json.loads(snapshot_file.read_bytes())
        self.assertNotIn("issue", after)
        self.assertEqual(after["lastError"], "unsupportedDOM")
        self.assertEqual(before["records"], after["records"])

    def test_older_snapshot_cannot_replace_newer_record(self):
        current = self.snapshot()
        old = self.snapshot(observed=current["observedAt"] - 60)
        old["rows"][0]["punches"] = [{"inMinute": 471}]
        self.send(frame(current) + frame(old))
        self.assertIn("checkOut", (self.support / "attendance-v1.json").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
