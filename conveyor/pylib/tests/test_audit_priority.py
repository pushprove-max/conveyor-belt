# SPDX-License-Identifier: Apache-2.0
"""Tests for canonical Code Audit priority parsing and Open-list ordering."""
import json
import os
import tempfile
import unittest

from pylib.snapshot import auditprio, heals

AT = "2026-12-09T12:00:00Z"
NOW = 1796817600


class AuditPriority(unittest.TestCase):
    def test_audit_open_priority_order_ties_fallback_and_expiring_profile(self):
        """Bug caught (#4971): auditpart() sorted capped open findings by recency instead of effective priority,
        burying older P1 findings behind newer P3s and ignoring expiring perf profiles."""
        prios = auditprio.load_priorities(required=heals.AUDITS.values())
        self.assertEqual(set(prios), set(heals.AUDITS.values()))
        self.assertEqual(prios["ssot"], {"Diverged": 1, "Bypass": 2, "Exact copy": 3})
        with self.assertRaisesRegex(ValueError, ":2:"):
            auditprio.parse_priorities("CA_SUB=ssot\nCA_PRIORITY=\"bad\"\n", "fake.sh")
        with self.assertRaisesRegex(ValueError, "invalid CA_PRIORITY map"):
            auditprio.parse_priorities("CA_SUB=ssot\nCA_PRIORITY='{\"Diverged\": true}'\n", "fake.sh")

        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            sdir = os.path.join(acts, "ssot")
            os.makedirs(sdir, exist_ok=True)
            old_at = "2026-12-01T00:00:00Z"
            mid_at = "2026-12-05T00:00:00Z"
            new_at = "2026-12-09T00:00:00Z"
            findings = [
                {"pairId": "duplicate-helper:0000000000000002", "status": "Open", "condition": "Exact copy", "writtenAt": new_at},
                {"pairId": "duplicate-helper:0000000000000001", "status": "Open", "condition": "Exact copy", "writtenAt": new_at},
                {"pairId": "duplicate-helper:0000000000000003", "status": "Open", "condition": "Exact copy", "writtenAt": mid_at},
                {"pairId": "duplicate-helper:0000000000000004", "status": "Open", "condition": "Exact copy", "writtenAt": mid_at},
                {"pairId": "diverged-contract:0000000000000001", "status": "Open", "condition": "Diverged", "writtenAt": old_at},
                {"pairId": "wrapper-bypass:0000000000000001", "status": "Open", "condition": "Bypass", "writtenAt": old_at},
                {"pairId": "duplicate-helper:0000000000000009", "status": "Open", "condition": "Unknown", "writtenAt": new_at},
            ]
            with open(os.path.join(sdir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump({"findings": findings}, fh)
            part = heals.auditpart(acts, [], "ssot")
            self.assertEqual(part["priorities"], prios["ssot"])
            self.assertEqual([x["pairId"] for x in part["open"]], [
                "diverged-contract:0000000000000001",
                "wrapper-bypass:0000000000000001",
                "duplicate-helper:0000000000000001",
                "duplicate-helper:0000000000000002",
                "duplicate-helper:0000000000000003",
                "duplicate-helper:0000000000000004",
                "duplicate-helper:0000000000000009",
            ])

            # Beyond the 200-row cap, an older P1 still appears first on out["open"].
            many = [
                {"pairId": f"duplicate-helper:{i:016x}", "status": "Open", "condition": "Exact copy", "writtenAt": new_at}
                for i in range(205)
            ] + [{"pairId": "diverged-contract:ffffffffffffffff", "status": "Open", "condition": "Diverged", "writtenAt": old_at}]
            with open(os.path.join(sdir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump({"findings": many}, fh)
            capped = heals.auditpart(acts, [], "ssot")
            self.assertEqual((len(capped["open"]), capped["openTotal"]), (200, 206))
            self.assertEqual(capped["open"][0]["pairId"], "diverged-contract:ffffffffffffffff")

            # Perf: fresh Measured hot promotes an older Large input to P1; after expiry it drops below Repeated work.
            pdir = os.path.join(acts, "perf")
            os.makedirs(pdir, exist_ok=True)
            perf_rows = [
                {"pairId": "quadratic-lookup:0000000000000001", "status": "Open", "condition": "Repeated work", "writtenAt": new_at},
                {"pairId": "late-limit:0000000000000002", "status": "Open", "condition": "Large input", "writtenAt": old_at,
                 "measured": {"state": "hot", "text": "500 ms CPU", "freshUntil": AT}},
            ]
            with open(os.path.join(pdir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump({"findings": perf_rows}, fh)
            fresh_part = heals.auditpart(acts, [], "perf", NOW)
            self.assertEqual([x["pairId"] for x in fresh_part["open"]], [
                "late-limit:0000000000000002",
                "quadratic-lookup:0000000000000001",
            ])
            expired_part = heals.auditpart(acts, [], "perf", NOW + 1)
            self.assertEqual([x["pairId"] for x in expired_part["open"]], [
                "quadratic-lookup:0000000000000001",
                "late-limit:0000000000000002",
            ])


if __name__ == "__main__":
    unittest.main()
