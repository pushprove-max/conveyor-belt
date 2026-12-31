# SPDX-License-Identifier: Apache-2.0
"""Reading-selection parity tests for choose_reading(), fetch(), and account_reading() in dashboard_limit.py."""
import importlib.util
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

spec = importlib.util.spec_from_file_location("dashboard_limit", Path(__file__).parents[1] / "dashboard_limit.py")
limit = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = limit
spec.loader.exec_module(limit)

MIDWEEK_NOW = int(limit.epoch("2027-01-21T15:00:00Z"))


class ChooseReading(unittest.TestCase):
    def test_choose_reading_orders_all_source_pairs_and_isolates_logins_and_deadlines(self):
        # Bug it catches (limit-reading-pick-forks): fetch(), account_reading() and accounts() each compared reading
        # times separately, so fixes drifted across sources, logins, and 429 deadlines.
        now = MIDWEEK_NOW
        sig_a = limit._usage._email_sig("a@example.com")
        sig_b = limit._usage._email_sig("b@example.com")
        body = lambda pct: {"seven_day": {"utilization": pct, "resets_at": limit.iso(now + limit.DAY)}}
        make = {
            "kept": lambda at, pct, **kw: {"body": body(pct), "bodyAt": at, "emailSig": sig_a, "error": None, **kw},
            "event": lambda at, pct, **kw: {"body": body(pct), "bodyAt": at, **kw},
            "shared": lambda at, pct, **kw: {"body": body(pct), "bodyAt": at, "error": None, **kw},
            "host": lambda at, pct, **kw: {"body": body(pct), "bodyAt": at, **kw},
        }
        names = ("kept", "event", "shared", "host")
        for i, first in enumerate(names):
            for second in names[i + 1:]:
                for newer, older in ((first, second), (second, first)):
                    got = limit.choose_reading(now, email_sig=sig_a, **{
                        newer: make[newer](now - 10, 71),
                        older: make[older](now - 20, 42),
                    })
                    self.assertEqual((got["source"], got["body"]["seven_day"]["utilization"], got["bodyAt"], got["mayFetch"]),
                                     (newer, 71, now - 10, False), (first, second, newer))
        # Tie-break order matches existing callers: shared > event > kept > host.
        for expected, subset in (
            ("shared", ("host", "kept", "event", "shared")),
            ("event", ("host", "kept", "event")),
            ("kept", ("host", "kept")),
        ):
            got = limit.choose_reading(now, email_sig=sig_a, **{n: make[n](now - 15, 50) for n in subset})
            self.assertEqual(got["source"], expected, subset)
        # Another login's readings and 429 deadline never count.
        other_deadline = {"emailSig": sig_b, "next": now + 600, "error": "rate limited (429); retry after 600 s"}
        got_other = limit.choose_reading(
            now, email_sig=sig_a,
            kept=make["kept"](now - 10, 11, emailSig=sig_b, error="HTTP 401"),
            event=make["event"](now - 10, 12, emailSig=sig_b),
            shared=make["shared"](now - 10, 13, emailSig=sig_b, error="HTTP 403"),
            host=make["host"](now - 10, 14, emailSig=sig_b),
            deadline=other_deadline,
        )
        self.assertEqual((got_other["body"], got_other["bodyAt"], got_other["error"], got_other["inBackoff"], got_other["mayFetch"]),
                         (None, None, None, False, True))
        # Legacy cache without emailSig rejects body for a named login, honors 429 backoff, and keeps local HTTP 401 over newer host.
        legacy_429 = {"body": body(30), "bodyAt": now - 600, "next": now + 600, "error": "rate limited (429); retry after 600 s"}
        got_legacy = limit.choose_reading(now, email_sig=sig_a, kept=legacy_429, deadline=legacy_429)
        self.assertEqual((got_legacy["body"], got_legacy["inBackoff"], got_legacy["mayFetch"], got_legacy["next"]),
                         (None, True, False, now + 600))
        legacy_401 = {"body": body(30), "bodyAt": now - 600, "error": "HTTP 401"}
        got_401 = limit.choose_reading(now, email_sig=sig_a, kept=legacy_401, host=make["host"](now - 30, 68), deadline=legacy_401)
        self.assertEqual((got_401["source"], got_401["body"]["seven_day"]["utilization"], got_401["error"]),
                         ("host", 68, "HTTP 401"))
        # Placeholder "not read yet" stays only with no body; active 429 blocks fetch; non-429 next and >60s future skew do not.
        self.assertEqual(limit.choose_reading(now, email_sig=sig_a, shared={"body": None, "bodyAt": None, "error": "not read yet"})["error"],
                         "not read yet")
        self.assertIsNone(limit.choose_reading(now, email_sig=sig_a, shared={"body": None, "bodyAt": None, "error": "not read yet"},
                                               event=(body(55), now - 60))["error"])
        stale_net = {"body": None, "bodyAt": None, "emailSig": sig_a, "next": now + 300, "error": "network error"}
        self.assertTrue(limit.choose_reading(now, email_sig=sig_a, kept=stale_net, deadline=stale_net)["mayFetch"])
        skew = limit.choose_reading(now, email_sig=sig_a, event=(body(55), now + 120))
        self.assertEqual((skew["fresh"], skew["mayFetch"]), (False, True))
        # Expired 429 with no fresh reading allows fetching again.
        expired_429 = {"body": body(30), "bodyAt": now - 600, "emailSig": sig_a, "next": now - 1,
                       "error": "rate limited (429); retry after 600 s"}
        self.assertEqual((limit.choose_reading(now, email_sig=sig_a, kept=expired_429, deadline=expired_429)["inBackoff"],
                          limit.choose_reading(now, email_sig=sig_a, kept=expired_429, deadline=expired_429)["mayFetch"]),
                         (False, True))

    def test_fetch_and_account_reading_agree_on_reading_and_request_choice(self):
        # Bug it catches (limit-reading-pick-forks): fetch() and account_reading() disagreed on whether to call usage()
        # for a fresh kept answer and for a same-login non-429 error with a future next timestamp.
        now = MIDWEEK_NOW
        reset = now + limit.DAY
        sig_a = limit._usage._email_sig("a@example.com")
        sig_b = limit._usage._email_sig("b@example.com")
        b = lambda pct: {"seven_day": {"utilization": pct, "resets_at": limit.iso(reset)}}
        cases = [
            ("fresh kept no event", {"at": now - 60, "next": now + 240, "bodyAt": now - 60, "body": b(41), "error": None, "emailSig": sig_a},
             (None, None), 41, now - 60, 0),
            ("fresh event newer than kept", {"at": now - 90, "next": now + 210, "bodyAt": now - 90, "body": b(41), "error": None, "emailSig": sig_a},
             (b(52), now - 30), 52, now - 30, 0),
            ("fresh kept newer than event", {"at": now - 20, "next": now + 280, "bodyAt": now - 20, "body": b(63), "error": None, "emailSig": sig_a},
             (b(52), now - 30), 63, now - 20, 0),
            ("stale kept active 429", {"at": now - 600, "next": now + 300, "bodyAt": now - 600, "body": b(41),
                                       "error": "rate limited (429); retry after 300 s", "emailSig": sig_a},
             (None, None), None, None, 0),
            ("stale kept expired 429", {"at": now - 600, "next": now - 1, "bodyAt": now - 600, "body": b(41),
                                        "error": "rate limited (429); retry after 600 s", "emailSig": sig_a},
             (None, None), 99, now, 1),
            ("same-login non-429 error future next", {"at": now - 30, "next": now + 270, "bodyAt": None, "body": None,
                                                      "error": "network error", "emailSig": sig_a},
             (None, None), 99, now, 1),
            ("wrong-login kept active 429", {"at": now - 30, "next": now + 600, "bodyAt": now - 30, "body": b(11),
                                             "error": "rate limited (429); retry after 600 s", "emailSig": sig_b},
             (None, None), 99, now, 1),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            acct, cache = root / "acct", root / "cache"
            acct.mkdir()
            cache.mkdir()
            (acct / ".claude.json").write_text(json.dumps({"oauthAccount": {"emailAddress": "a@example.com"}}))
            cpath, _ = limit.account_cache(str(cache), str(acct))
            for label, kept, ev, exp_pct, exp_at, exp_calls in cases:
                with self.subTest(label):
                    Path(cpath).write_text(json.dumps(kept))
                    u_ar = mock.Mock(return_value=(b(99), None))
                    with mock.patch.object(limit._probes, "card_rate_limit", return_value=ev), \
                            mock.patch.object(limit._usage, "usage", u_ar):
                        ar = limit.account_reading(str(cache), str(acct), now)
                    self.assertEqual(u_ar.call_count, exp_calls, label)
                    Path(cpath).write_text(json.dumps(kept))
                    u_f = mock.Mock(return_value=(b(99), None))
                    out, err = io.StringIO(), io.StringIO()
                    with mock.patch.object(limit._probes, "card_rate_limit", return_value=ev), \
                            mock.patch.object(limit._usage, "usage", u_f), \
                            mock.patch.object(limit._usage.time, "time", return_value=now), \
                            redirect_stdout(out), mock.patch.object(sys, "stderr", err):
                        rc = limit.fetch(str(acct), str(cache))
                    self.assertEqual(u_f.call_count, exp_calls, label)
                    if exp_pct is None:
                        self.assertEqual(rc, 1, label)
                        self.assertIn("rate limited (429)", err.getvalue(), label)
                    else:
                        self.assertEqual(rc, 0, label)
                        fetched = json.loads(out.getvalue())
                        self.assertEqual(ar["body"]["seven_day"]["utilization"], exp_pct, label)
                        self.assertEqual(fetched["seven_day"]["utilization"], exp_pct, label)
                        self.assertEqual(ar["bodyAt"], exp_at, label)
                        if "readAt" in fetched:
                            self.assertAlmostEqual(limit.epoch(fetched["readAt"]), exp_at, places=3, msg=label)


if __name__ == "__main__":
    unittest.main()
