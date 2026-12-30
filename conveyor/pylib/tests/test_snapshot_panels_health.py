# SPDX-License-Identifier: Apache-2.0
"""Contract tests for Health account-use rules in pylib.snapshot.panels."""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CONVEYOR = os.path.dirname(os.path.dirname(HERE))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)

from pylib.snapshot import panels as snapshot_panels


def _acct_rows(records, accounts=None):
    accts = accounts if accounts is not None else [
        {"name": "default", "listedAs": [], "default": True, "email": "a@example.com"},
    ]
    lim = {"accounts": {"here": [], "host": {"name": "devbox", "error": None, "accounts": accts}}}
    return snapshot_panels._panel_health(
        {"host": "devbox", "local": False}, records, None, lim, {}, None, None, None
    )["data"]["accounts"]["list"]


class SnapshotPanelsHealthTest(unittest.TestCase):
    def test_account_uses_requires_claude_builder_and_keeps_inflight(self):
        """Bug caught (#4584): _account_uses() named a Claude account for build and fix even when the builder ran on Antigravity."""
        ag_rec = {"repo": "proj", "snap": {
            "control": {"account": None, "reviewAccount": None},
            "modelSettings": {"builder": {"agent": "antigravity"}, "reviewer": {"agent": "antigravity"}},
            "inFlight": [],
            "health": {},
        }}
        self.assertEqual(_acct_rows([ag_rec])[0]["usedFor"], ["not used by the Conveyor"])
        self.assertFalse(_acct_rows([ag_rec])[0]["cards"])

        cl_rec = {"repo": "proj", "snap": {
            "control": {"account": None, "reviewAccount": None},
            "modelSettings": {"builder": {"agent": "claude"}, "reviewer": {"agent": "antigravity"}},
            "inFlight": [],
            "health": {},
        }}
        self.assertEqual(_acct_rows([cl_rec])[0]["usedFor"], ["cards of proj: build and fix"])
        self.assertTrue(_acct_rows([cl_rec])[0]["cards"])

        ag_fly = {"repo": "proj", "snap": {
            "control": {"account": None, "reviewAccount": None},
            "modelSettings": {"builder": {"agent": "antigravity"}, "reviewer": {"agent": "antigravity"}},
            "inFlight": [{"account": None, "reviewAccount": None}],
            "health": {},
        }}
        self.assertEqual(_acct_rows([ag_fly])[0]["usedFor"], ["not used by the Conveyor"])
        self.assertFalse(_acct_rows([ag_fly])[0]["cards"])

        cl_fly = {"repo": "proj", "snap": {
            "control": {"account": "other", "reviewAccount": None},
            "modelSettings": {"builder": {"agent": "claude"}, "reviewer": {"agent": "antigravity"}},
            "inFlight": [{"account": None, "reviewAccount": None}],
            "health": {},
        }}
        self.assertEqual(_acct_rows([cl_fly])[0]["usedFor"], ["cards in flight of proj: build and fix"])
        self.assertTrue(_acct_rows([cl_fly])[0]["cards"])

    def test_account_uses_keeps_explicit_default_review_account(self):
        """Bug caught: _account_uses() turned reviewAccount='default' into None before falling back to control.account, attributing Claude reviews to the builder account instead of the default login."""
        accts = [
            {"name": "default", "listedAs": [], "default": True, "email": "a@example.com"},
            {"name": "second", "listedAs": ["second"], "default": False, "email": "b@example.com"},
        ]
        default_rec = {"repo": "proj", "snap": {
            "control": {"account": "second", "reviewAccount": "default", "accountOrder": {"claude": ["second", None]}},
            "modelSettings": {"builder": {"agent": "claude"}, "reviewer": {"agent": "claude"}},
            "inFlight": [],
            "health": {},
        }}
        rows = {r["name"]: r for r in _acct_rows([default_rec], accounts=accts)}
        self.assertEqual(rows["default"]["usedFor"], ["cards of proj: reviews"])
        self.assertTrue(rows["default"]["cards"])
        self.assertEqual(rows["second"]["usedFor"], ["cards of proj: build and fix"])
        self.assertTrue(rows["second"]["cards"])

        unset_rec = {"repo": "proj", "snap": {
            "control": {"account": "second", "reviewAccount": None, "accountOrder": {"claude": ["second", None]}},
            "modelSettings": {"builder": {"agent": "claude"}, "reviewer": {"agent": "claude"}},
            "inFlight": [],
            "health": {},
        }}
        rows = {r["name"]: r for r in _acct_rows([unset_rec], accounts=accts)}
        self.assertEqual(rows["default"]["usedFor"], ["not used by the Conveyor"])
        self.assertFalse(rows["default"]["cards"])
        self.assertEqual(rows["second"]["usedFor"], ["cards of proj: build and fix", "cards of proj: reviews"])
        self.assertTrue(rows["second"]["cards"])

    def test_health_marks_null_or_missing_record_limits_unread_without_marking_empty_list(self):
        """Bug caught (#4580): _panel_health collapsed null/missing record limits into d.limits = [], so Health could not tell them from []."""
        at = "2026-12-09T12:00:00Z"
        records = [
            {"repo": "read-empty", "snap": {"health": {}, "limits": []}},
            {"repo": "read-null", "snap": {"health": {}, "limits": None}},
            {"repo": "read-missing", "snap": {"health": {}}},
            {"repo": "read-one", "snap": {"health": {}, "limits": [{"account": None, "uses": ["build"], "pct": 12, "readAt": at, "email": "a@example.com"}]}},
        ]
        health = snapshot_panels._panel_health({"host": "h", "local": True}, records, None, {}, {}, None, None, None)["data"]
        self.assertEqual([r.get("limitsUnread") for r in health["records"]], [None, True, True, None])
        self.assertEqual([x["repo"] for x in health["limits"]], ["read-one"])
        # records=None still produces limits=None so Health shows "Not read".
        none_health = snapshot_panels._panel_health({"host": "h", "local": True}, None, None, {}, {}, None, None, None)["data"]
        self.assertIsNone(none_health["records"])
        self.assertIsNone(none_health["limits"])


if __name__ == "__main__":
    unittest.main()
