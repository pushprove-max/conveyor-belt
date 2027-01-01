# SPDX-License-Identifier: Apache-2.0
"""pylib.control's seat and account actions (pylib/control/seats.py and routes.py): model, reviewer, judge, tests,
card, heals, account and review-account, their refusals, their CLI and daemon calls, and their parity with
lib/control.sh's control() under CONVEYOR_PY_VERIFY."""
# unit: conveyor/pylib/control/__init__.py
# unit: conveyor/pylib/control/seats.py
# unit: conveyor/pylib/control/routes.py
# unit: conveyor/pylib/control/jq.py
# unit: conveyor/lib/control.sh
# unit: conveyor/lib/preset.sh
# unit: conveyor/lib/paths.sh
import importlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
control = importlib.import_module("pylib.control")
seats = importlib.import_module("pylib.control.seats")
routes = importlib.import_module("pylib.control.routes")
daemon = importlib.import_module("pylib.daemon")

DEFAULTS = os.path.join(CONVEYOR, "lib", "control-defaults.json")
FACTS = ["cap0=6", "nowmax=3", "lanesmax=100", 'lanekinds=["issue"]', "cardidre=^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+$"]
EFFORTS = {"claude": ["low", "medium", "high"], "codex": ["low", "medium"], "opencode": ["low"], "antigravity": ["high"]}
HOSTCLIS = {"claude": None, "codex": ["gpt-x"], "opencode": ["p/m"], "antigravity": ["gem-1"]}
SEATKEYS = ["clinames=claude codex opencode antigravity", "efforts=" + json.dumps(EFFORTS),
            'clis={"claude": null, "codex": ["gpt-x"], "opencode": null}']
CATALOG = {"claude": ["claude-a", "claude-b"], "codex": ["gpt-x"], "opencode": ["opencode:p/m"], "antigravity": ["gem-1"]}
CARDKEYS = ["clinames=claude codex opencode antigravity", "efforts=" + json.dumps(EFFORTS),
            "catalog=" + json.dumps(CATALOG), "clis=" + json.dumps(HOSTCLIS)]


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(subprocess.run, ["rm", "-rf", self.dir], check=False)
        self.path = os.path.join(self.dir, "control.json")
        self.host = os.path.join(self.dir, "host.json")

    def put(self, rec, path=None):
        with open(path or self.path, "w", encoding="utf-8") as f:
            f.write(rec if isinstance(rec, str) else json.dumps(rec))

    def argv(self, args, keys):
        return ["pylib.control", self.dir, "apply", self.path, DEFAULTS, *FACTS, f"holdlog={self.dir}/holds", "by=control x",
                "clock=1767225600", *keys, "--", *args]

    def act(self, *args, keys=()):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(sys, "stdout", out), mock.patch.object(sys, "stderr", err):
            rc = control.main(self.argv(args, keys))
        return rc, out.getvalue(), err.getvalue()

    def rec(self, *args, keys=()):
        rc, out, err = self.act(*args, keys=keys)
        self.assertEqual(rc, 0, f"control {' '.join(args)}: {err}")
        return json.loads(out)

    def refused(self, *args, keys=(), said=""):
        before = self.file()
        rc, out, err = self.act(*args, keys=keys)
        self.assertEqual((rc, out), (2, ""), f"control {' '.join(args)}: {err}")
        self.assertIn(said, err, f"control {' '.join(args)}")
        self.assertEqual(self.file(), before, f"control {' '.join(args)} wrote the record")

    def file(self):
        try:
            with open(self.path, "rb") as f:
                return f.read()
        except FileNotFoundError:
            return None


class Seat(Base):
    def test_a_seat_is_set_to_its_cli_model_and_effort_and_default_clears_it(self):
        """Bug caught: model, reviewer, judge or tests saved another shape than {cli, model, effort} (effort null
        with none named), or default did not clear the seat."""
        self.assertEqual(self.rec("model", "claude", "claude-x", "high", keys=SEATKEYS)["model"],
                         {"cli": "claude", "model": "claude-x", "effort": "high"})
        self.assertEqual(self.rec("tests", "codex", "gpt-x", keys=SEATKEYS)["tests"], {"cli": "codex", "model": "gpt-x", "effort": None})
        self.assertEqual(self.rec("reviewer", "default")["reviewer"], None)

    def test_fix_and_test_fix_set_the_fix_and_testfix_seats_at_an_effort(self):
        """Bug caught: `control fix` and `control test-fix` failed or wrote the wrong key."""
        self.assertEqual(self.rec("fix", "opencode", "p/m", "low", keys=SEATKEYS)["fix"], {"cli": "opencode", "model": "p/m", "effort": "low"})
        r = self.rec("test-fix", "opencode", "p/m", "low", keys=SEATKEYS)
        self.assertEqual((r["testFix"], "test-fix" in r), ({"cli": "opencode", "model": "p/m", "effort": "low"}, False))
        self.refused("test-fix", "opencode", "p/m", "high", keys=SEATKEYS, said="opencode takes no effort high (it takes low)")
        self.assertEqual(self.rec("test-fix", "default")["testFix"], None)

    def test_a_cli_not_installed_or_an_effort_it_does_not_take_is_refused(self):
        """Bug caught: a seat was saved on an uninstalled CLI or at an unsupported effort."""
        self.refused("judge", "antigravity", "gem-1", keys=SEATKEYS, said="antigravity (agy) is not installed on this host")
        self.refused("reviewer", "codex", "gpt-x", "high", keys=SEATKEYS, said="codex takes no effort high (it takes low, medium)")
        self.refused("model", "opencode", "p/m", "high", keys=SEATKEYS, said="opencode takes no effort high (it takes low)")
        self.assertEqual(self.rec("model", "opencode", "p/m", "low", keys=SEATKEYS)["model"], {"cli": "opencode", "model": "p/m", "effort": "low"})
        self.refused("model", "cursor", "m", keys=SEATKEYS)
        self.refused("model", "claude", "-x", keys=SEATKEYS)
        self.refused("model", "claude", "m", keys=SEATKEYS[:2], said="needs clis=")

    def test_an_antigravity_seat_takes_the_efforts_agy_lists_its_model_with(self):
        """Bug caught: an Antigravity seat accepted an effort agy does not list for that model."""
        keys = [SEATKEYS[0], "efforts=" + json.dumps({**EFFORTS, "antigravity": ["low", "high"]}), 'clis={"antigravity": ["gem-1", "gem-2-high"]}']
        self.refused("model", "antigravity", "gem-2", "low", keys=keys, said="gem-2 takes no effort low (it takes high)")
        self.assertEqual(self.rec("judge", "antigravity", "gem-1", "low", keys=keys)["judge"], {"cli": "antigravity", "model": "gem-1", "effort": "low"})

    def test_the_judge_on_always_and_rare(self):
        """Bug caught: judge always/rare dropped order or failed to clear."""
        self.assertFalse(self.rec("judge", "off")["judgeOn"])
        self.assertEqual(self.rec("judge", "always", "b", "a", "b")["judgeAlways"], ["b", "a"])
        self.assertEqual(self.rec("judge", "always")["judgeAlways"], [])
        self.assertEqual(self.rec("judge", "rare", "P3", "P2", "P3")["judgeRare"], ["P2", "P3"])
        self.assertEqual(self.rec("judge", "rare", "none")["judgeRare"], [])
        for args in (["rare"], ["rare", "P0"], ["rare", "P1"], ["rare", "none", "P2"], ["on", "x"], ["always", "-a"]):
            self.refused("judge", *args)

    def test_the_light_judge_accepts_any_cli_and_model_and_refuses_unknown_or_bad_effort(self):
        """Bug caught: judge light refused a model not in a list, lost cli, or accepted an unknown name without cli."""
        self.assertEqual(self.rec("judge", "light", "claude-unlisted", "low", keys=CARDKEYS)["judgeLight"],
                         {"cli": "claude", "model": "claude-unlisted", "effort": "low"})
        self.assertEqual(self.rec("judge", "light", "codex", "custom-model", keys=CARDKEYS)["judgeLight"],
                         {"cli": "codex", "model": "custom-model"})
        self.assertIsNone(self.rec("judge", "light", "default")["judgeLight"])
        self.refused("judge", "light", "mystery-model", keys=CARDKEYS, said="name its CLI")
        self.refused("judge", "light", "claude-a", "max", keys=CARDKEYS, said="claude takes no effort max (it takes low, medium, high)")
        self.refused("judge", "light", "claude-a", keys=CARDKEYS[:2], said="needs catalog=")
        for args in (["light"], ["light", "claude", "claude-a", "low", "x"], ["light", "default", "x"]):
            self.refused("judge", *args, keys=CARDKEYS)


class Card(Base):
    def test_a_card_seat_is_set_with_cli_cleared_and_its_empty_entry_dropped(self):
        """Bug caught: a card's seat dropped cli, lost effort rules, or left an empty entry behind."""
        self.put({"cards": {"9": {"judge": {"model": "gpt-x"}}}})
        c = self.rec("card", "12", "builder", "claude-unlisted", "high", keys=CARDKEYS)
        self.assertEqual(c["cards"], {"9": {"judge": {"model": "gpt-x"}}, "12": {"builder": {"cli": "claude", "model": "claude-unlisted", "effort": "high"}}})
        c = self.rec("card", "12", "reviewer", "codex", "custom-x", keys=CARDKEYS)
        self.assertEqual(c["cards"]["12"]["reviewer"], {"cli": "codex", "model": "custom-x"})
        c = self.rec("card", "12", "judge", "opencode:p/m", keys=CARDKEYS)
        self.assertEqual(c["cards"]["12"]["judge"], {"cli": "opencode", "model": "opencode:p/m"})
        self.rec("card", "12", "builder", "clear")
        self.rec("card", "12", "judge", "clear")
        self.assertEqual(self.rec("card", "12", "reviewer", "clear")["cards"], {"9": {"judge": {"model": "gpt-x"}}})
        self.assertEqual(self.rec("card", "9", "clear")["cards"], {})

    def test_unknown_name_uninstalled_cli_bad_effort_and_bad_shape_are_refused(self):
        """Bug caught: seatok() accepted a model with no known CLI, an uninstalled CLI, an unsupported effort, or a
        malformed model name."""
        self.refused("card", "5", "builder", "mystery-1", keys=CARDKEYS, said="name its CLI")
        self.assertEqual(self.rec("card", "5", "builder", "codex", "mystery-1", keys=CARDKEYS)["cards"]["5"]["builder"],
                         {"cli": "codex", "model": "mystery-1"})
        no_agy = [*CARDKEYS[:-1], 'clis={"claude": null, "codex": ["gpt-x"], "opencode": ["p/m"]}']
        self.refused("card", "5", "judge", "gem-1", keys=no_agy, said="antigravity (agy) is not installed on this host")
        self.refused("card", "5", "builder", "opencode:p/m", "high", keys=CARDKEYS, said="opencode takes no effort high (it takes low)")
        self.assertEqual(self.rec("card", "5", "builder", "opencode:p/m", "low", keys=CARDKEYS)["cards"]["5"]["builder"],
                         {"cli": "opencode", "model": "opencode:p/m", "effort": "low"})
        self.refused("card", "5", "judge", "gem-1", "low", keys=CARDKEYS, said="antigravity takes no effort low (it takes high)")
        self.refused("card", "5", "judge", "bad slug", keys=CARDKEYS, said="not a well-formed model name")
        self.refused("card", "0", "clear")
        self.refused("card", "5", "fix", "claude-a", keys=CARDKEYS)

    def test_a_heals_step_accepts_unlisted_models_and_optional_cli(self):
        """Bug caught: control heals refused a model in no list or failed to save cli."""
        r = self.rec("heals", "fix.fixer", "claude-unlisted", "high", keys=CARDKEYS)
        self.assertEqual(r["heals"]["fix"]["fixer"], {"cli": "claude", "model": "claude-unlisted", "effort": "high"})
        r = self.rec("heals", "check.first", "codex", "custom-check", keys=CARDKEYS)
        self.assertEqual(r["heals"]["check"]["first"], {"cli": "codex", "model": "custom-check", "effort": None})
        self.refused("heals", "fix.fixer", "mystery-2", keys=CARDKEYS, said="name its CLI")
        self.rec("heals", "fix.fixer", "default")
        self.assertNotIn("heals", self.rec("heals", "check.first", "default"))

    def test_a_catalog_that_is_not_objects_fails_as_engine_does(self):
        """Bug caught: a malformed catalogue returned exit 2 instead of failing with exit 1."""
        for cat in ("[]", '{"claude": "claude-a"}', "{"):
            with self.subTest(cat=cat):
                rc, _, _ = self.act("card", "5", "builder", "claude-a", keys=[*CARDKEYS[:2], f"catalog={cat}"])
                self.assertEqual(rc, 1)


class Account(Base):
    def test_an_account_the_host_file_lists_is_set_and_none_clears_it(self):
        """Bug caught: account or review-account accepted an unlisted account or failed to clear."""
        self.put({"accounts": [{"name": "work", "configDir": ""}, "x", {"name": "work", "configDir": "~/w"},
                               {"name": "bare"}]}, self.host)
        keys = [f"host={self.host}"]
        self.assertEqual(self.rec("review-account", "work", keys=keys)["reviewAccount"], "work")
        self.assertEqual(self.rec("account", "work", keys=keys)["account"], "work")
        self.assertEqual(self.rec("account")["account"], None)
        os.remove(self.path)
        for name in ("bare", "other", "-x"):
            self.refused("account", name, keys=keys, said=f"{name} is not one of the accounts the host file {self.host} lists")
        self.refused("account", "a", "b", keys=keys)
        for host in ('{"accounts": "work"}', "[]", "{"):
            self.put(host, self.host)
            self.refused("review-account", "work", keys=keys)
        os.remove(self.host)
        self.refused("account", "work", keys=keys)


def seatsof(c, n="", cat=CATALOG, pick="", picks=""):
    got = seats.seats(json.dumps(cat), json.dumps(c), n, json.dumps(EFFORTS), pick, picks)
    return dict(zip(("builder", "reviewer", "judge", "fix", "testFix"), got))


class SeatsInForce(unittest.TestCase):
    def test_catalog_only_offers_models_the_cli_reported(self):
        """Bug caught: a dropped Codex model or an unreported Claude model returned from the built-in list."""
        rep = json.dumps({"claude": None, "codex": ["gpt-new", "gpt-new"], "opencode": ["prov/m", "bad"],
                          "antigravity": ["gem-1", "bad slug"]})
        self.assertEqual(json.loads(seats.catalog(rep)), {
            "claude": [], "codex": ["gpt-new"], "opencode": ["opencode:prov/m"], "antigravity": ["gem-1"],
        })
        self.assertEqual(seats.catalog("[]"), "")

    def test_resolve_cli_uses_explicit_then_catalog_then_prefix(self):
        """Bug caught: resolve_cli() ignored explicit cli, catalogue membership, or prefix fallback."""
        self.assertEqual(seats.resolve_cli(CATALOG, "mystery", "codex"), "codex")
        self.assertEqual(seats.resolve_cli(CATALOG, "claude-a"), "claude")
        self.assertEqual(seats.resolve_cli(CATALOG, "gpt-unlisted"), "codex")
        self.assertEqual(seats.resolve_cli(CATALOG, "opencode:p/new"), "opencode")
        self.assertEqual(seats.resolve_cli(CATALOG, "gemini-9-x"), "antigravity")
        self.assertIsNone(seats.resolve_cli(CATALOG, "unknown-name"))

    def test_the_catalogue_seeds_each_seat_and_the_judge_runs_on_another_cli(self):
        """Bug caught: unset seats did not follow CLI order (builder: claude; reviewer: codex; judge: other CLI)."""
        s = seatsof(None)
        self.assertEqual(s["builder"], {"model": "claude-a", "effort": "medium", "agent": "claude"})
        self.assertEqual(s["reviewer"], {"model": "gpt-x", "effort": "medium", "agent": "codex"})
        self.assertEqual(s["judge"], {"model": "claude-a", "effort": "medium", "agent": "claude"})
        self.assertEqual(s["fix"], s["builder"])

    def test_a_card_seat_with_unlisted_model_runs_on_that_model_not_default(self):
        """Bug caught: percard() dropped a card's seat whose model was not in the catalogue, falling back to default."""
        c = {"model": {"cli": "claude", "model": "claude-b", "effort": "high"},
             "cards": {"7": {"builder": {"model": "claude-unlisted"}, "reviewer": {"cli": "codex", "model": "custom-rev"}}},
             "fix": {"cli": "opencode", "model": "p/m", "effort": "low"}}
        s = seatsof(c, "7")
        self.assertEqual(s["builder"], {"model": "claude-unlisted", "effort": "high", "agent": "claude"})
        self.assertEqual(s["reviewer"], {"model": "custom-rev", "effort": "medium", "agent": "codex"})
        self.assertEqual(s["fix"], {"model": "opencode:p/m", "effort": "low", "agent": "opencode"})
        self.assertEqual(seatsof({"model": {"cli": "opencode", "model": "p/m", "effort": None}})["builder"],
                         {"model": "opencode:p/m", "effort": "", "agent": "opencode"})
        self.assertEqual(seatsof(c, "8")["builder"], {"model": "claude-b", "effort": "high", "agent": "claude"})

    def test_a_card_opencode_builder_takes_no_effort_of_the_project(self):
        """Bug caught: a card's OpenCode builder without an effort inherited the project's effort."""
        c = {"model": {"cli": "claude", "model": "claude-b", "effort": "low"},
             "cards": {"7": {"builder": {"model": "opencode:p/m"}}, "8": {"builder": {"model": "opencode:p/m", "effort": "low"}}}}
        self.assertEqual(seatsof(c, "7")["builder"], {"model": "opencode:p/m", "effort": "", "agent": "opencode"})
        self.assertEqual(seatsof(c, "8")["builder"], {"model": "opencode:p/m", "effort": "low", "agent": "opencode"})

    def test_a_pick_seat_gives_way_to_any_valid_owner_seat(self):
        """Bug caught: PICKSEAT replaced an owner's unlisted card seat instead of preserving it."""
        pick = json.dumps({"model": "claude-b", "effort": "low"})
        self.assertEqual(seatsof({"cards": {"7": {"builder": {"model": "claude-unlisted"}}}}, "7", pick=pick)["builder"]["model"],
                         "claude-unlisted")
        self.assertEqual(seatsof({"cards": {"7": {"builder": {"model": "mystery-no-cli"}}}}, "7", pick=pick)["builder"],
                         {"model": "claude-b", "effort": "low", "agent": "claude"})
        self.assertEqual(seatsof(None, "7", pick=pick)["builder"]["model"], "claude-b")

    def test_a_bad_catalog_fails_whole(self):
        """Bug caught: a catalogue that is not an object returned empty seats instead of exiting 1."""
        self.assertEqual(control_ask("seats", "a=[]", "c=null", "n=", "e={}", "pick=", "picks=")[:2], (1, ""))

    def test_settings_expose_models_by_cli_and_never_allowed(self):
        """Bug caught: modelsettings() still emitted `allowed` instead of `models`, or misreported missing CLIs."""
        c = {"model": {"cli": "opencode", "model": "p/m", "effort": None}}
        s = json.loads(seats.settings(json.dumps(CATALOG), json.dumps(c), json.dumps(EFFORTS), '{"claude": null, "codex": ["gpt-x"]}'))
        self.assertEqual((s["builder"]["modelFrom"], s["builder"]["efforts"], s["builder"]["missing"]),
                         ("control", ["low"], "opencode is not installed on this host (not on PATH)"))
        self.assertEqual((s["reviewer"]["modelFrom"], s["reviewer"]["agent"], s["judge"]["default"]), ("seed", "codex", "claude-a"))
        for k in seats.SEATS:
            self.assertIn("models", s[k])
            self.assertNotIn("allowed", s[k])
        self.assertEqual(control.settings({"a": "{}", "c": "{", "e": "{}", "h": "{}"}), "null\n")

    def test_default_reviewer_without_cli_falls_back_when_codex_absent(self):
        """Bug caught (#3917 E1): on a host without Codex, the default reviewer record (gpt-6.1-sol, no cli) stayed
        on codex via prefix fallback instead of falling back to Claude."""
        claude_only = {"claude": ["claude-a", "claude-b"]}
        c_default = {"model": {"model": "claude-a", "effort": "medium"},
                     "reviewer": {"model": "gpt-6.1-sol", "effort": "medium"},
                     "judge": {"model": "claude-a", "effort": "medium"}}
        s = seatsof(c_default, cat=claude_only)
        self.assertEqual(s["reviewer"], {"model": "claude-a", "effort": "medium", "agent": "claude"})
        ms = json.loads(seats.settings(json.dumps(claude_only), json.dumps(c_default), json.dumps(EFFORTS), '{"claude": null}'))
        self.assertEqual((ms["reviewer"]["agent"], ms["reviewer"]["modelFrom"]), ("claude", "seed"))
        # An explicit cli is kept so missing() reports codex as not installed.
        c_explicit = {**c_default, "reviewer": {"cli": "codex", "model": "gpt-6.1-sol", "effort": "medium"}}
        ms_exp = json.loads(seats.settings(json.dumps(claude_only), json.dumps(c_explicit), json.dumps(EFFORTS), '{"claude": null}'))
        self.assertEqual(ms_exp["reviewer"]["agent"], "codex")
        self.assertIn("codex is not installed", ms_exp["reviewer"]["missing"])

    def test_unresolved_card_or_fix_seat_without_cli_raises_instead_of_dropping(self):
        """Bug caught (#3917 E4): a card seat or fix seat with no cli and an unresolvable model name was silently
        dropped back to the project's seat or builder."""
        with self.assertRaisesRegex(seats.Refused, r"card #7 reviewer.*sol.*name its CLI"):
            seatsof({"cards": {"7": {"reviewer": {"model": "sol"}}}}, "7")
        with self.assertRaisesRegex(seats.Refused, r"fix names sol.*name its CLI"):
            seatsof({"fix": {"model": "sol"}})
        with self.assertRaisesRegex(seats.Refused, r"testFix names sol.*name its CLI"):
            seatsof({"testFix": {"model": "sol"}})

    def test_another_effort_does_not_hide_a_dropped_antigravity_model(self):
        """A surviving base name hid the loss of an effort, both in a slug and in a separate field."""
        cat = json.dumps({**CATALOG, "antigravity": ["gemini-4-neon-low", "gemini-4-neon-high"]})
        e = json.dumps({**EFFORTS, "antigravity": ["low", "high", "xhigh"]})
        for model, effort in (("gemini-4-neon-xhigh", ""), ("gemini-4-neon", "xhigh"), ("gemini-4-neon", "high")):
            c = {"model": {"cli": "antigravity", "model": model, "effort": effort}}
            seat = json.loads(seats.settings(cat, json.dumps(c), e, cat))["builder"]
            self.assertEqual((seat["model"], seat["effort"]), (model, effort))
            self.assertEqual(seat.get("notReported"), None if effort == "high" else "not reported by antigravity")

    def test_an_antigravity_model_takes_the_efforts_agy_lists_it_with(self):
        """Bug caught: modelEfforts offered efforts agy does not list for an Antigravity model."""
        e = {**EFFORTS, "antigravity": ["low", "high", "xhigh", "max"]}
        a = {**CATALOG, "antigravity": ["gemini-4-neon-high", "gemini-9-x"]}
        rep = {"antigravity": ["gemini-4-neon-low", "gemini-4-neon-xhigh", "gemini-4-carbon-low"]}
        s = json.loads(seats.settings(json.dumps(a), "null", json.dumps(e), json.dumps(rep)))
        want = {"gemini-4-neon-high": ["low", "xhigh"], "gemini-9-x": e["antigravity"], "gemini-4-neon-low": ["low", "xhigh"],
                "gemini-4-neon-xhigh": ["low", "xhigh"], "gemini-4-carbon-low": ["low"], "gemini-4-neon": ["low", "xhigh"],
                "gemini-4-carbon": ["low"]}
        self.assertEqual([s[k]["modelEfforts"] for k in seats.SEATS], [want] * 3)
        for h in ("{}", '{"antigravity": null}', '{"antigravity": "gemini-9-x-low"}'):
            s = json.loads(seats.settings(json.dumps(a), "null", json.dumps(e), h))
            self.assertEqual(s["builder"]["modelEfforts"], {m: e["antigravity"] for m in a["antigravity"]}, h)


class Routes(Base):
    def put_host(self, h):
        self.put(h, self.host)
        return self.host

    def test_a_role_route_is_proxy_fallback_or_subscription(self):
        """Bug caught: proxyroute()'s port sent a fallback role through the proxy before its login failed (no
        PROXY_NOW), sent a role set to the subscription through it, read a host file with kind subscription as a
        proxy, or did not take the pack's proxy when the host file names none."""
        h = self.put_host({"claudeProxy": {"baseUrl": "https://p.example.com", "roles": {"builder": "fallback", "reviewer": "subscription"}}})
        self.assertEqual([routes.route(h, "", "claude", r, now) for r, now in (("builder", ""), ("builder", "1"), ("reviewer", "1"), ("judge", ""))],
                         ["subscription", "proxy", "subscription", "proxy"])
        self.put_host({"claudeProxy": {"kind": "subscription"}, "codexProxy": {"kind": "subscription"}})
        self.assertEqual((routes.route(h, "", "claude", "builder", ""), routes.route(h, "", "codex", "builder", "")), ("", ""))
        self.put_host({})
        self.assertEqual(routes.route(h, '{"roles": {"builder": "subscription"}}', "claude", "builder", ""), "subscription")
        self.assertEqual(routes.route(h, "", "claude", "builder", ""), "")

    def test_an_antigravity_route_is_its_proxy_else_its_own_key_as_the_fallback(self):
        """Bug caught: the move of cliproxy() here sent a role with no route of its own through the proxy before the
        login failed, took the CLI's own key over a proxy or a subscription set for it, or read a bad proxy, or bad
        roles of one, as no proxy, so the session ran on the login."""
        def now(r=""):
            return [routes.route(self.host, "", "antigravity", role, r) for role in ("builder", "reviewer")]
        key = os.path.join(self.dir, "keys", "antigravity.key")
        self.assertEqual((routes.cliproxy(self.host, "antigravity"), now()), ("", ["", ""]))
        os.mkdir(os.path.dirname(key))
        self.put("k", key)
        self.assertEqual(json.loads(routes.cliproxy(self.host, "antigravity")), {"kind": "api", "keyFile": key})
        self.assertEqual((now(), now("1")), (["subscription"] * 2, ["proxy"] * 2))
        self.put_host({"antigravityProxy": {"baseUrl": "https://p.example.com", "roles": {"reviewer": "proxy"}}})
        self.assertNotIn("keyFile", json.loads(routes.cliproxy(self.host, "antigravity")))
        self.assertEqual(now(), ["subscription", "proxy"])
        self.put_host({"antigravityProxy": {"kind": "subscription"}})
        self.assertEqual((routes.cliproxy(self.host, "antigravity"), now("1")), ("", ["", ""]))
        for cli in routes.KEYCLIS:
            for bad in ("bad", {"baseUrl": "https://p.example.com", "roles": "bad"}):
                with self.subTest(cli=cli, bad=bad):
                    self.put_host({cli + "Proxy": bad})
                    self.assertRaisesRegex(routes.Fails, cli + "Proxy", routes.route, self.host, "", cli, "builder", "")

    def test_a_route_key_is_read_from_settings_then_its_file_then_named_for_the_environment(self):
        """Bug caught: routekey()'s port read the key file before the settings' env, read a file others may read,
        or did not name the variable the shell reads in the environment Conveyor started in (none for a service)."""
        st = os.path.join(self.dir, "settings.json")
        self.put({"env": {"PK": "sk-set"}}, st)
        key = os.path.join(self.dir, "key")
        self.put("sk-file\r\nmore\n", key)
        os.chmod(key, 0o600)
        self.assertEqual(routes.routekey('{"keyEnv": "PK", "keyFile": "key"}', st, "", self.dir), ("sk-set", f"PK in the env of {st}", ""))
        self.assertEqual(routes.routekey('{"keyEnv": "QK", "keyFile": "key"}', st, "", self.dir), ("sk-file", "the key file key", ""))
        os.chmod(key, 0o644)
        self.assertEqual(routes.routekey('{"keyEnv": "QK", "keyFile": "key"}', st, "", self.dir),
                         ("", "the key file key has mode 644, which lets others read or write it: run chmod 600 on it", "QK"))

    def test_codexroute_returns_base_key_kind_and_proxy(self):
        """Bug caught: codexargs() missed the host's codexProxy or returned it when the role runs on subscription."""
        self.put_host({"codexProxy": {"kind": "proxy", "baseUrl": "https://c.example.com", "keyEnv": "CK", "roles": {"reviewer": "subscription"}}})
        got = routes.codexroute(self.host, "builder", "")
        self.assertEqual((got[0], got[1], got[2]), ("https://c.example.com", "CK", "proxy"))
        self.assertIsNone(routes.codexroute(self.host, "reviewer", ""))

    def test_account_folder_and_env(self):
        """Bug caught: acctdir()/acctenv() accepted a missing account or lost ~ expansion."""
        self.put_host({"accounts": [{"name": "work", "configDir": "~/w"}]})
        self.assertEqual(routes.folder(self.host, "work", self.dir), os.path.join(self.dir, "w"))
        self.assertIsNone(routes.folder(self.host, "other", self.dir))

    def test_codex_accounts_validation(self):
        """Bug caught: codexAccounts[] used configDir instead of home, allowed reserved default/review or
        case-insensitive duplicates, accepted symlinks or protected paths, or let account-order codex accept them."""
        ext = os.path.join(self.dir, "ext")
        cfg_dir = os.path.join(self.dir, "cfg")
        host = os.path.join(cfg_dir, "host.json")
        os.makedirs(ext, exist_ok=True)
        os.makedirs(cfg_dir, exist_ok=True)
        cx_home = os.path.join(ext, "codex-second")
        self.put({"codexAccounts": [{"name": "second", "home": cx_home}]}, host)
        self.assertEqual(routes.codex_home(host, "second", ext), cx_home)
        self.assertEqual(routes.folder(host, "second", ext, "codexAccounts"), cx_home)
        self.assertIsNone(routes.codex_home(host, "missing", ext))
        c = {}
        routes.account_order(c, "account-order", ["codex", "default", "second"], {"host": host, "home": ext})
        self.assertEqual(c["accountOrder"]["codex"], [None, "second"])
        # Reserved names (case-insensitive)
        for bad in ("default", "Default", "review", "REVIEW"):
            self.put({"codexAccounts": [{"name": bad, "home": cx_home}]}, host)
            with self.assertRaises(routes.Fails):
                routes.codex_home(host, "second", ext)
        # Case-insensitive duplicates
        self.put({"codexAccounts": [{"name": "second", "home": cx_home}, {"name": "Second", "home": cx_home + "2"}]}, host)
        with self.assertRaises(routes.Fails):
            routes.codex_home(host, "second", ext)
        # Symlinked home
        sym = os.path.join(ext, "codex-sym")
        os.symlink(ext, sym)
        self.put({"codexAccounts": [{"name": "sym", "home": sym}]}, host)
        with self.assertRaises(routes.Fails):
            routes.codex_home(host, "sym", ext)
        # Home inside HOSTDIR / DATADIR / ST
        data_dir = os.path.join(ext, "data")
        st_dir = os.path.join(ext, "state")
        for bad_home in (os.path.join(cfg_dir, "cx"), os.path.join(data_dir, "cx"), os.path.join(st_dir, "cx")):
            self.put({"codexAccounts": [{"name": "bad", "home": bad_home}]}, host)
            with self.assertRaises(routes.Fails):
                routes.codex_home(host, "bad", ext, data=data_dir, st=st_dir)
        # Non-list codexAccounts
        self.put({"codexAccounts": {"name": "second", "home": cx_home}}, host)
        with self.assertRaises(routes.Fails):
            routes.codex_home(host, "second", ext)
        # Bug caught (E4): trailing slash bypassed symlink rejection in codex_check_path().
        self.put({"codexAccounts": [{"name": "sym", "home": sym + "/"}]}, host)
        with self.assertRaises(routes.Fails):
            routes.codex_home(host, "sym", ext)
        self.put({"codexAuthHome": sym + "/"}, host)
        with self.assertRaises(routes.Fails):
            routes.codex_auth_home(host, ext)
        # Bug caught (E5): account-order codex omitted home/data/st, bypassing symlink and DATADIR/ST validation.
        self.put({"codexAccounts": [{"name": "sym", "home": "~/.codex-sym"}]}, host)
        sym_home = os.path.join(ext, ".codex-sym")
        os.symlink(cx_home, sym_home)
        with self.assertRaises(routes.Refused):
            routes.account_order({}, "account-order", ["codex", "sym"], {"host": host, "home": ext, "data": data_dir, "st": st_dir})
        self.put({"codexAccounts": [{"name": "indata", "home": os.path.join(data_dir, "cx")}]}, host)
        with self.assertRaises(routes.Refused):
            routes.account_order({}, "account-order", ["codex", "indata"], {"host": host, "home": ext, "data": data_dir, "st": st_dir})


def control_ask(*args):
    out, err = io.StringIO(), io.StringIO()
    with mock.patch.object(sys, "stdout", out), mock.patch.object(sys, "stderr", err):
        rc = control.main(["pylib.control", ".", "ask", *args])
    return rc, out.getvalue(), err.getvalue()


HARNESS = r'''
R=$1 S=$2
HERE=$R CODE=$R STATE=$S/cards.jsonl CONTROL=$S/control.json HOLDLOG=$S/holds HOST=$S/host.json
eval "$(sed -n "/^PYMOD='/,/^import runpy/p" "$R/lib/records.sh")"
for v in CAP0 CLINAMES MODELCAT MISSING; do eval "$(awk -v v="$v" 'index($0, v "=") == 1 { on = 1 } on { print } on && (/^CAP0=/ || /'"'"'$/) { exit }' "$R/lib/paths.sh")"; done
EFFORTS=$(jq -ce . "$R/lib/efforts.json") || exit 99
eval "$(awk '/^acctdir\(\) \{/ { on = 1 } /^acctnames\(\)/ { on = 0 } /^acctenv\(\) \{/ { on = 1 } /^# <folder from acctenv>/ { on = 0 } on' "$R/lib/paths.sh")"
. "$R/lib/control.sh" || exit 99
names() { :; }; endedrecs() { :; }; turncards() { :; }; movedlocked() { :; }; blockclear() { :; }; signinback() { :; }
splitunnote() { :; }; wakeloop() { :; }; stdb() { [ "$1" = sync ]; }
hostclis() { HOST_R=$(< "$S/clis"); printf '%s\n' "$HOST_R"; }
packget() { printf -v "$2" %s 'area:'; }
python3() {
  local a=("$@") i=6
  if [ "${a[5]:-}" = ask ]; then echo "ask ${a[6]:-}"; else while [ "$i" -lt "$#" ] && [ "${a[i]}" != -- ]; do i=$((i + 1)); done; echo "${a[5]:-} ${a[i+1]:-}"; fi >> "$S/py"
  command python3 "$@"
}
paste() { [ "${!#}" = - ] || { echo "usage: paste [-s] [-d delimiters] file ..." >&2; return 1; }; command paste "$@"; }
while IFS= read -r l; do
  : > "$S/py"
  ( export CONVEYOR_PY_VERIFY=1 CONVEYOR_NOW=1767225600; eval "set -- $l"; control "$@" ) > /dev/null 2> "$S/err"; rc=$?
  printf '%s\t%s\t%s\t%s\n' "$l" "$rc" "$(grep -m1 CONVEYOR_PY_VERIFY "$S/err")" "$(sort -u "$S/py" | paste -sd, -)"
done < "$S/actions"
'''

HELPERS = HARNESS.split("while IFS=")[0] + r'''
declare -gA CLIBIN=([antigravity]=agy)
. "$R/lib/preset.sh" || exit 98
packget() { case $1 in models.claudeProxy) printf -v "$2" %s "$(< "$S/proxy")" ;; *) printf -v "$2" %s 'area:' ;; esac; }
envof() { :; }; CLAUDE_SETTINGS=$S/settings.json; mkdir -p "$S/bin"; PATH=$S/bin:/usr/bin:/bin
# stub: presetnewest() runs gh under timeout without network here.
printf '#!/bin/sh\nn=$(cat "%s/ghn" 2>/dev/null || echo 76); n=$((n + 1)); echo "$n" > "%s/ghn"; echo "[{\\"number\\":$n}]"\n' "$S" "$S" > "$S/bin/gh"
chmod +x "$S/bin/gh"
cd "$S" || exit 97
while IFS= read -r l; do
  : > "$S/py"
  ( export CONVEYOR_PY_VERIFY=1 CONVEYOR_NOW=1767225600; eval "$l" ) > /dev/null 2> "$S/err"; rc=$?
  printf '%s\t%s\t%s\t%s\n' "$l" "$rc" "$(grep -m1 CONVEYOR_PY_VERIFY "$S/err")" "$(sort -u "$S/py" | paste -sd, -)"
done < "$S/lines"
'''


class Parity(Base):
    def test_each_seat_and_account_action_is_made_by_pylib_control(self):
        """Bug caught: control() skipped pylib.control for a seat, card, heals or account action, or failed."""
        self.put({"cards": {"9": {"reviewer": {"model": "gpt-x"}}}, "newer": {"t": "café"}})
        self.put('{"claude":null,"codex":["gpt-x"],"opencode":["p/m"],"antigravity":["gem-1"]}', os.path.join(self.dir, "clis"))
        self.put({"accounts": [{"name": "work", "configDir": "~/w"}]}, self.host)
        actions = ["model claude claude-x high", "model opencode p/m", "reviewer codex gpt-x", "judge antigravity gem-1",
                   "tests claude claude-a low", "judge off", "judge on", "judge always b a b", "judge rare P3 P2 P3",
                   "judge rare none", "judge light claude-a low", "judge light default", "reviewer default",
                   "card 12 builder claude-b medium", "card 12 reviewer gpt-x", "card 12 judge opencode:p/m",
                   "card 12 builder clear", "card 13 judge codex custom-j low", "card 13 clear", "card 9 reviewer clear",
                   "heals fix.fixer claude-unlisted high", "heals fix.fixer default",
                   "account work", "review-account work", "account", "review-account"]
        with open(os.path.join(self.dir, "actions"), "w", encoding="utf-8") as f:
            f.write("\n".join(actions) + "\n")
        env = dict(os.environ, HOME=self.dir)
        for k in ("CONVEYOR_RELEASEBY", "CONVEYOR_UNLABELED", "CTLSYNC", "CONVEYOR_SETUP_KEYS", "CONVEYOR_STDB_SOCK"):
            env.pop(k, None)
        p = subprocess.run(["bash", "-c", HARNESS, "harness", CONVEYOR, self.dir], env=env, capture_output=True, text=True, check=False)
        self.assertEqual(p.returncode, 0, p.stderr)
        got = [tuple(x.split("\t")) for x in p.stdout.splitlines()]
        self.assertEqual([(*x[:3], "apply " + x[0].split()[0] in x[3].split(",")) for x in got],
                         [(x, "0", "", True) for x in actions], p.stdout)

    def test_each_seat_route_account_and_preset_helper_is_made_by_pylib_control(self):
        """Bug caught: seat(), modelcatalog(), proxyroute(), routekey(), codexargs(), acctdir(), acctenv() or a
        preset action diverged between shell and pylib.control."""
        self.put({"model": {"cli": "codex", "model": "gpt-x", "effort": "low"}, "cards": {"12": {"builder": {"model": "claude-b"}}},
                  "fix": {"model": "claude-a"}, "start": "held", "startHeld": [{"from": 3, "to": None}]})
        self.put('{"claude":null,"codex":["gpt-x"],"opencode":null,"antigravity":["gem-1-low","gem-1-high"]}', os.path.join(self.dir, "clis"))
        self.put({"baseUrl": "https://p.example.com", "keyEnv": "PK", "roles": {"builder": "fallback"}}, os.path.join(self.dir, "proxy"))
        self.put({"accounts": [{"name": "work", "configDir": ""}, {"name": "work", "configDir": "~/w"}],
                  "codexProxy": {"kind": "proxy", "baseUrl": "https://c.example.com", "keyEnv": "CK", "keyFile": "key"}}, self.host)
        self.put({"conveyorPreset": 1, "presets": [{"id": "mine", "name": "Mine", "version": 2, "set": {"cap": 3, "start": "queue",
                  "bogus": 1, "rules": {"push": False}}}]}, os.path.join(self.dir, "presets.json"))
        self.put({"env": {"PK": "sk-set"}}, os.path.join(self.dir, "settings.json"))
        self.put("sk-file\n", os.path.join(self.dir, "key"))
        os.chmod(os.path.join(self.dir, "key"), 0o600)
        want = {"seat builder": "ask seats", "SEATCARD=12 seat builder": "ask seats",
                "SEATCARD=12 PICKSEAT='{\"model\":\"claude-a\"}' seat judge": "ask seats", "seat fix": "ask seats",
                "proxyroute": "ask route", "PROXY_NOW=1 proxyroute": "ask route",
                "PROXY_ROLE=reviewer proxyroute codex": "ask route", "routekey \"$(< \"$S/proxy\")\"": "ask routekey",
                "routekey '{\"keyFile\":\"key\"}' service": "ask routekey", "codexargs": "ask codexroute",
                "acctdir work": "ask acctdir", "acctenv work": "ask acctenv", "acctenv nobody": "ask acctenv",
                "presetlist": "preset list", "presetget mine": "preset show", "presetget nope": "preset show",
                "presetread diff factory-default": "preset diff", "presetapply mine": "preset apply",
                "presetapply mine --version 1": "preset apply", "presetputback push": "preset putback", "presetundo": "preset undo"}
        lines = list(want)
        with open(os.path.join(self.dir, "lines"), "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")
        env = dict(os.environ, HOME=self.dir)
        for k in ("CONVEYOR_STDB_SOCK", "CTLSYNC", "PROXY_ROLE", "PROXY_NOW", "SEATCARD", "PICKSEAT", "PICKSEATS"):
            env.pop(k, None)
        p = subprocess.run(["bash", "-c", HELPERS, "helpers", CONVEYOR, self.dir], env=env, capture_output=True, text=True, check=False)
        self.assertEqual(p.returncode, 0, p.stderr)
        got = [x.split("\t") for x in p.stdout.splitlines()]
        self.assertEqual([(x[0], x[2], want[x[0]] in x[3].split(",")) for x in got], [(x, "", True) for x in lines], p.stdout)
        self.assertEqual([x[0] for x in got if x[1] != "0"], ["acctenv nobody", "presetget nope", "presetapply mine --version 1"])

    def test_default_seats_and_models_seed_use_claude_5_6(self):
        """Bug caught: new control records started on Claude 5.5 instead of 5.6."""
        core = importlib.import_module("pylib.control.core")
        rec, _ = core.read(os.path.join(self.dir, "missing.json"), core.defaults(DEFAULTS), FACTS)
        self.assertEqual((rec["model"]["model"], rec["judge"]["model"]), ("claude-opus-5-6", "claude-opus-5-6"))

    def test_audits_saves_chain_supports_colon_opencode_default_and_resets(self):
        """Bug caught (#4680): control audits dropped fallbacks, failed on colon-containing OpenCode default specs, accepted >2 fallbacks, or left entries after --reset."""
        with open(os.path.join(CONVEYOR, "lib", "efforts.json"), encoding="utf-8") as f:
            efforts = json.dumps(json.load(f))
        clis = json.dumps({"claude": {"models": ["claude-opus-5-6"]}, "codex": {"models": ["gpt-6.1-sol"]}, "opencode": {"models": ["ollama/qwen3-coder"]}})
        keys = ["clinames=claude codex opencode antigravity", f"efforts={efforts}", f"clis={clis}"]
        rc, out, err = self.act("audits", "ssot", "--model", "claude:claude-opus-5-6:medium",
                                "--fallback", "codex:gpt-6.1-sol:medium",
                                "--fallback", "opencode:ollama/deepseek-r1:32b:default", keys=keys)
        self.assertEqual(rc, 0, err)
        saved = json.loads(out)["audits"]["ssot"]
        self.assertEqual(saved["model"], {"cli": "claude", "model": "claude-opus-5-6", "effort": "medium"})
        self.assertEqual(saved["fallbacks"][1], {"cli": "opencode", "model": "ollama/deepseek-r1:32b", "effort": "default"})
        # Reject 3 fallbacks, missing --model, and invalid effort.
        for bad_args in (
            ("audits", "ssot", "--model", "claude:claude-opus-5-6:medium",
             "--fallback", "codex:gpt-6.1-sol:low", "--fallback", "codex:gpt-6.1-sol:medium", "--fallback", "codex:gpt-6.1-sol:high"),
            ("audits", "ssot", "--fallback", "codex:gpt-6.1-sol:low"),
            ("audits", "ssot", "--model", "claude:claude-opus-5-6:bogus"),
            ("audits", "BADKEY", "--reset"),
        ):
            rc, _, _ = self.act(*bad_args, keys=keys)
            self.assertEqual(rc, 2, f"expected refusal for {bad_args!r}")
        rc, out, err = self.act("audits", "ssot", "--reset", keys=keys)
        self.assertEqual(rc, 0, err)
        self.assertNotIn("ssot", json.loads(out)["audits"])


if __name__ == "__main__":
    unittest.main()
