# SPDX-License-Identifier: Apache-2.0
"""pylib.control's seat and account actions (pylib/control/seats.py and routes.py): model, reviewer, judge, tests,
card, account and review-account, their refusals, their CLI and daemon calls, and their parity with lib/control.sh's
control() under CONVEYOR_PY_VERIFY. Run by conveyor/unit/unit.sh when a module named below changes, or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_control_seats.py."""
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
# The engine's facts as ctlpy() gives them (lib/control.sh; EFFORTS and CLINAMES of lib/paths.sh).
FACTS = ["cap0=6", "nowmax=3", "lanesmax=100", 'lanekinds=["issue"]', "cardidre=^c[0-9]{8}T[0-9]{6}-[A-Za-z0-9._-]+-[0-9]+$",
         "serena=build|review"]
EFFORTS = {"claude": ["low", "medium", "high"], "codex": ["low", "medium"], "opencode": ["low"], "antigravity": ["high"]}
SEATKEYS = ["clinames=claude codex opencode antigravity", "efforts=" + json.dumps(EFFORTS),
            'clis={"claude": null, "codex": ["gpt-x"], "opencode": null}']
# models.allowed with odd entries: a number, a slug agy does not take, OpenCode names with no provider or a space.
ALLOWED = {"claude": ["claude-a", 5, "claude-b"], "codex": ["gpt-x", "opencode:p/m"], "claude-reviewer": ["claude-a"],
           "opencode": ["opencode:p/m", "opencode:x", "opencode:p/ m"], "antigravity": ["gem-1", "bad slug"]}
CARDKEYS = ["efforts=" + json.dumps(EFFORTS), "allowed=" + json.dumps(ALLOWED)]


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
        """pylib.control's main() on args, in-process: (exit, stdout, stderr)."""
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(sys, "stdout", out), mock.patch.object(sys, "stderr", err):
            rc = control.main(self.argv(args, keys))
        return rc, out.getvalue(), err.getvalue()

    def rec(self, *args, keys=()):
        rc, out, err = self.act(*args, keys=keys)
        self.assertEqual(rc, 0, f"control {' '.join(args)}: {err}")
        return json.loads(out)

    def refused(self, *args, keys=(), said=""):
        """args refused with exit 2, said on stderr, and the record not written."""
        before = self.file()
        rc, out, err = self.act(*args, keys=keys)
        self.assertEqual((rc, out), (2, ""), f"control {' '.join(args)}: {err}")
        self.assertIn(said, err, f"control {' '.join(args)}")
        self.assertEqual(self.file(), before, f"control {' '.join(args)} wrote the record")

    def file(self):
        """The record's bytes; None when it has no file."""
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
        """Bug caught: `control fix` and `control test-fix` were no actions, so an OpenCode fix or test-fix seat could
        not be given an effort; or test-fix wrote a key the record does not have (test-fix, not testFix)."""
        self.assertEqual(self.rec("fix", "opencode", "p/m", "low", keys=SEATKEYS)["fix"], {"cli": "opencode", "model": "p/m", "effort": "low"})
        r = self.rec("test-fix", "opencode", "p/m", "low", keys=SEATKEYS)
        self.assertEqual((r["testFix"], "test-fix" in r), ({"cli": "opencode", "model": "p/m", "effort": "low"}, False))
        self.refused("test-fix", "opencode", "p/m", "high", keys=SEATKEYS, said="opencode takes no effort high (it takes low)")
        self.assertEqual(self.rec("test-fix", "default")["testFix"], None)

    def test_a_cli_not_installed_or_an_effort_it_does_not_take_is_refused(self):
        """Bug caught: a seat was saved on a CLI the host's report (clis) does not have, at an effort its CLI does not
        take, or the OpenCode builder refused an effort OpenCode takes, which the Board offers it (issue 3066)."""
        self.refused("judge", "antigravity", "gem-1", keys=SEATKEYS, said="antigravity (agy) is not installed on this host")
        self.refused("reviewer", "codex", "gpt-x", "high", keys=SEATKEYS, said="codex takes no effort high (it takes low, medium)")
        self.refused("model", "opencode", "p/m", "high", keys=SEATKEYS, said="opencode takes no effort high (it takes low)")
        self.assertEqual(self.rec("model", "opencode", "p/m", "low", keys=SEATKEYS)["model"], {"cli": "opencode", "model": "p/m", "effort": "low"})
        self.refused("model", "cursor", "m", keys=SEATKEYS)
        self.refused("model", "claude", "-x", keys=SEATKEYS)
        self.refused("model", "claude", "m", keys=SEATKEYS[:2], said="needs clis=")

    def test_an_antigravity_seat_takes_the_efforts_agy_lists_its_model_with(self):
        """Bug caught: an Antigravity seat took every effort agy takes, though agy lists gem-2 at high alone and
        refuses another (max for Neon); a model it lists no effort for (gem-1) keeps agy's."""
        keys = [SEATKEYS[0], "efforts=" + json.dumps({**EFFORTS, "antigravity": ["low", "high"]}), 'clis={"antigravity": ["gem-1", "gem-2-high"]}']
        self.refused("model", "antigravity", "gem-2", "low", keys=keys, said="gem-2 takes no effort low (it takes high)")
        self.assertEqual(self.rec("judge", "antigravity", "gem-1", "low", keys=keys)["judge"], {"cli": "antigravity", "model": "gem-1", "effort": "low"})

    def test_the_judge_on_always_and_rare(self):
        """Bug caught: judge always kept a kind twice or out of order, judge rare kept a level twice or unsorted, or
        none did not clear it."""
        self.assertFalse(self.rec("judge", "off")["judgeOn"])
        self.assertEqual(self.rec("judge", "always", "b", "a", "b")["judgeAlways"], ["b", "a"])
        self.assertEqual(self.rec("judge", "always")["judgeAlways"], [])
        self.assertEqual(self.rec("judge", "rare", "P2", "P0", "P2")["judgeRare"], ["P0", "P2"])
        self.assertEqual(self.rec("judge", "rare", "none")["judgeRare"], [])
        for args in (["rare"], ["rare", "none", "P1"], ["on", "x"], ["always", "-a"]):
            self.refused("judge", *args)

    def test_the_light_judge_is_a_model_the_pack_allows_the_review(self):
        """Bug caught: judge light took a model the pack's models.allowed does not list for the review (a builder's
        model, so the light judge could never run), or an effort its CLI does not take, or default did not clear it."""
        self.assertEqual(self.rec("judge", "light", "claude-a", "low", keys=CARDKEYS)["judgeLight"], {"model": "claude-a", "effort": "low"})
        self.assertEqual(self.rec("judge", "light", "gpt-x", keys=CARDKEYS)["judgeLight"], {"model": "gpt-x"})
        self.assertIsNone(self.rec("judge", "light", "default")["judgeLight"])
        self.refused("judge", "light", "claude-b", keys=CARDKEYS, said="lets the judge run: it allows gpt-x, claude-a, opencode:p/m, gem-1")
        self.refused("judge", "light", "claude-a", "max", keys=CARDKEYS, said="claude takes no effort max (it takes low, medium, high)")
        self.refused("judge", "light", "claude-a", keys=CARDKEYS[:1], said="needs allowed=")
        for args in (["light"], ["light", "claude-a", "low", "x"], ["light", "default", "x"]):
            self.refused("judge", *args, keys=CARDKEYS)


class Card(Base):
    def test_a_card_seat_is_set_cleared_and_its_empty_entry_dropped(self):
        """Bug caught: a card's seat lost its order or took an effort key with none named, a seat cleared left an
        empty entry behind, or clear left the issue's other seats."""
        self.put({"cards": {"9": {"judge": {"model": "gpt-x"}}}})
        c = self.rec("card", "12", "builder", "claude-b", "high", keys=CARDKEYS)
        self.assertEqual(c["cards"], {"9": {"judge": {"model": "gpt-x"}}, "12": {"builder": {"model": "claude-b", "effort": "high"}}})
        c = self.rec("card", "12", "reviewer", "opencode:p/m", keys=CARDKEYS)
        self.assertEqual(c["cards"]["12"]["reviewer"], {"model": "opencode:p/m"})
        self.rec("card", "12", "builder", "clear")
        self.assertEqual(self.rec("card", "12", "reviewer", "clear")["cards"], {"9": {"judge": {"model": "gpt-x"}}})
        self.assertEqual(self.rec("card", "13", "judge", "clear")["cards"], {"9": {"judge": {"model": "gpt-x"}}})
        self.assertEqual(self.rec("card", "9", "clear")["cards"], {})

    def test_a_model_the_pack_does_not_allow_the_seat_is_refused_with_the_list(self):
        """Bug caught: cardok()'s port let a model the seat's list lacks pass (a builder on a review model, a number
        or a name of a shape the list drops), or named another list than okmodels() gives."""
        self.refused("card", "5", "builder", "gpt-x", keys=CARDKEYS,
                     said="gpt-x is not one of the models the pack's models.allowed lets the builder run: it allows "
                          "claude-a, claude-b, opencode:p/m, opencode:p/ m, gem-1")
        self.refused("card", "5", "reviewer", "opencode:p/ m", keys=CARDKEYS,
                     said="with the Codex models that Codex reports when it sets no list or its codex list has a model "
                          "in it, lets the reviewer run: it allows gpt-x, claude-a, opencode:p/m, gem-1")
        self.refused("card", "5", "judge", "bad slug", keys=CARDKEYS)
        self.refused("card", "5", "judge", "m", keys=["efforts={}", "allowed={}"], said="it lists none")
        # Issue 3066: a card's OpenCode builder takes OpenCode's efforts, as the project's does.
        self.refused("card", "5", "builder", "opencode:p/m", "high", keys=CARDKEYS, said="opencode takes no effort high (it takes low)")
        self.assertEqual(self.rec("card", "5", "builder", "opencode:p/m", "low", keys=CARDKEYS)["cards"]["5"]["builder"], {"model": "opencode:p/m", "effort": "low"})
        self.refused("card", "5", "judge", "gem-1", "low", keys=CARDKEYS, said="antigravity takes no effort low (it takes high)")
        self.refused("card", "0", "clear")
        self.refused("card", "5", "fix", "claude-a", keys=CARDKEYS)

    def test_a_models_allowed_that_is_not_lists_fails_as_jq_does(self):
        """Bug caught: a models.allowed of a shape jq's okmodels() fails on (a list where it reads keys, a text
        where it reads a list) was read as none, so the seat was refused with 2 in place of control()'s 1."""
        for allowed in ("[]", '{"claude": "claude-a"}', "{"):
            with self.subTest(allowed=allowed):
                rc, _, _ = self.act("card", "5", "builder", "claude-a", keys=["efforts={}", f"allowed={allowed}"])
                self.assertEqual(rc, 1)


class Account(Base):
    def test_an_account_the_host_file_lists_is_set_and_none_clears_it(self):
        """Bug caught: account or review-account took a name the host file does not list (or lists with no
        folder), set the other key, or no name did not clear it."""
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


MODELS = {"claude": ["claude-a", "claude-b"], "claude-reviewer": ["claude-r"], "codex": ["gpt-x"], "codex-builder": ["gpt-b"],
          "opencode": ["opencode:p/m"], "antigravity": ["gem-1"]}


def seatsof(c, n="", models=MODELS, pick="", picks=""):
    """seats() of the record c: {seat: {model, effort, agent} or None}."""
    got = seats.seats(json.dumps(models), json.dumps(c), n, json.dumps(EFFORTS), pick, picks)
    return dict(zip(("builder", "reviewer", "judge", "fix", "testFix"), got))


class SeatsInForce(unittest.TestCase):
    def test_the_pack_seeds_each_seat_and_the_judge_runs_on_another_cli(self):
        """Bug caught: with no seat set, the builder was not the pack's first builder model, the reviewer not the
        first review model, or the judge ran on the reviewer's own CLI."""
        s = seatsof(None)
        self.assertEqual(s["builder"], {"model": "claude-a", "effort": "medium", "agent": "claude"})
        self.assertEqual(s["reviewer"], {"model": "gpt-x", "effort": "medium", "agent": "codex"})
        self.assertEqual(s["judge"], {"model": "claude-r", "effort": "medium", "agent": "claude"})
        self.assertEqual(s["fix"], s["builder"])

    def test_a_card_seat_takes_the_project_effort_only_when_its_cli_takes_it(self):
        """Bug caught: a card's own seat with no effort kept the project's xhigh on a CLI that does not take it
        (cardfit()), an OpenCode fix seat lost the effort it was set to (issue 3066), or the record's fix seat was not used."""
        c = {"model": {"cli": "claude", "model": "claude-b", "effort": "high"},
             "cards": {"7": {"builder": {"model": "gpt-b"}, "reviewer": {"model": "opencode:p/m"}}},
             "fix": {"cli": "opencode", "model": "p/m", "effort": "low"}}
        s = seatsof(c, "7")
        self.assertEqual(s["builder"], {"model": "gpt-b", "effort": "medium", "agent": "codex"})
        self.assertEqual(s["reviewer"], {"model": "opencode:p/m", "effort": "medium", "agent": "opencode"})
        self.assertEqual(s["fix"], {"model": "opencode:p/m", "effort": "low", "agent": "opencode"})
        # An OpenCode builder set with no effort runs with no variant (""), not the seed's medium.
        self.assertEqual(seatsof({"model": {"cli": "opencode", "model": "p/m", "effort": None}})["builder"],
                         {"model": "opencode:p/m", "effort": "", "agent": "opencode"})
        self.assertEqual(seatsof(c, "8")["builder"], {"model": "claude-b", "effort": "high", "agent": "claude"})

    def test_a_card_opencode_builder_takes_no_effort_of_the_project(self):
        """Bug caught: a card's OpenCode builder set with no effort took the project's Claude builder's effort ("low",
        one EFFORTS.opencode names), so the build sent a variant its model may refuse (issue 3066)."""
        c = {"model": {"cli": "claude", "model": "claude-b", "effort": "low"},
             "cards": {"7": {"builder": {"model": "opencode:p/m"}}, "8": {"builder": {"model": "opencode:p/m", "effort": "low"}}}}
        self.assertEqual(seatsof(c, "7")["builder"], {"model": "opencode:p/m", "effort": "", "agent": "opencode"})
        self.assertEqual(seatsof(c, "8")["builder"], {"model": "opencode:p/m", "effort": "low", "agent": "opencode"})

    def test_a_pick_seat_gives_way_only_to_the_owner_seat_the_pack_allows(self):
        """Bug caught: PICKSEAT replaced an owner's card seat the pack allows, or kept one the pack no longer allows."""
        pick = json.dumps({"model": "claude-b", "effort": "low"})
        self.assertEqual(seatsof({"cards": {"7": {"builder": {"model": "claude-a"}}}}, "7", pick=pick)["builder"]["model"], "claude-a")
        self.assertEqual(seatsof({"cards": {"7": {"builder": {"model": "gone"}}}}, "7", pick=pick)["builder"],
                         {"model": "claude-b", "effort": "low", "agent": "claude"})
        self.assertEqual(seatsof(None, "7", pick=pick)["builder"]["model"], "claude-b")

    def test_a_models_allowed_jq_fails_on_fails_whole(self):
        """Bug caught: a models.allowed that is not an object gave seats of none, where seat()'s jq fails: the
        question exits 1 and prints nothing, so seat() fails as it did."""
        self.assertEqual(control_ask("seats", "a=[]", "c=null", "n=", "e={}", "pick=", "picks=")[:2], (1, ""))

    def test_allowed_adds_the_codex_report_to_the_pack_list_once(self):
        """Bug caught: modelsallowed()'s port replaced the pack's codex list with the report's, kept a model twice,
        added the report to an empty list, or set none when no pack list and no Codex report."""
        self.assertEqual(json.loads(seats.allowed('{"claude": [], "codex": ["a", "b"]}', '{"codex": ["b", "c"]}', "{}")),
                         {"claude": [], "codex": ["a", "b", "c"]})
        self.assertEqual(json.loads(seats.allowed('{"codex": []}', '{"codex": ["c"]}', "{}")), {"codex": []})
        self.assertEqual(seats.allowed('{"codex": ["a"]}', "[]", "{}"), "")
        m0 = '{"claude": ["c"], "codex": ["d"]}'
        self.assertEqual(json.loads(seats.allowed("", '{"claude": null}', m0)), {"claude": ["c"], "codex": []})
        self.assertEqual(json.loads(seats.allowed("", '{"codex": ["e"]}', m0)), {"claude": ["c"], "codex": ["e"]})
        self.assertEqual(json.loads(seats.allowed("", "", m0)), {"claude": ["c"], "codex": ["d"]})

    def test_settings_say_where_each_seat_comes_from_and_what_is_missing(self):
        """Bug caught: the seats' settings (once modelsettings() of lib/control.sh, now hostcli.modelsettings() of the
        snapshot) named a seed seat as the record's, offered the OpenCode builder none of OpenCode's
        efforts (issue 3066), missed a CLI that is not installed, or gave the judge another default than the first model of
        another CLI; one it cannot work out was not null."""
        c = {"model": {"cli": "opencode", "model": "p/m", "effort": None}}
        s = json.loads(seats.settings(json.dumps(MODELS), json.dumps(c), json.dumps(EFFORTS), '{"claude": null, "codex": ["gpt-x"]}'))
        self.assertEqual((s["builder"]["modelFrom"], s["builder"]["efforts"], s["builder"]["missing"]),
                         ("control", ["low"], "opencode is not installed on this host (not on PATH)"))
        self.assertEqual((s["reviewer"]["modelFrom"], s["reviewer"]["agent"], s["judge"]["default"]), ("seed", "codex", "claude-r"))
        self.assertEqual(control.settings({"a": "{}", "c": "{", "e": "{}", "h": "{}"}), "null\n")

    def test_an_antigravity_model_takes_the_efforts_agy_lists_it_with(self):
        """Bug caught: the Board offered every effort agy's CLI takes for each Antigravity model (max for Neon, which
        agy refuses): modelEfforts names a model's own efforts, those `agy models` lists a slug for (gemini-4-neon-low
        and -xhigh for gemini-4-neon-high), and agy's EFFORTS for one with none listed, or with no report or list."""
        e = {**EFFORTS, "antigravity": ["low", "high", "xhigh", "max"]}
        a = {**MODELS, "antigravity": ["gemini-4-neon-high", "gemini-9-x"]}
        rep = {"antigravity": ["gemini-4-neon-low", "gemini-4-neon-xhigh", "gemini-4-carbon-low"]}
        s = json.loads(seats.settings(json.dumps(a), "null", json.dumps(e), json.dumps(rep)))
        # Each listed slug's name with no effort at its end too, which the Board's Other… takes (gemini-4-neon).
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
        self.assertEqual(routes.routekey('{"keyEnv": "QK"}', st, "service", self.dir),
                         ("", f"no QK in the env of {st}, and no key file named (keyFile)", ""))

    def test_codex_runs_through_its_proxy_only_with_a_base_url(self):
        """Bug caught: codexargs()'s route gave a provider with no base URL, a key variable of a shape the shell
        cannot export, or the kind of another route."""
        h = self.put_host({"codexProxy": {"kind": "api", "baseUrl": "https://o.example.com", "keyEnv": "bad-name"}})
        b, k, kind, p = routes.codexroute(h, "builder", "")
        self.assertEqual((b, k, kind, json.loads(p)["baseUrl"]), ("https://o.example.com", "", "api", "https://o.example.com"))
        self.put_host({"codexProxy": {"keyEnv": "OK"}})
        self.assertIsNone(routes.codexroute(h, "builder", ""))

    def test_an_account_folder_is_its_first_object_with_a_folder(self):
        """Bug caught: acctdir()'s port took the first object with the name even when its configDir is empty (jq
        passes it over), or did not put ~/ and a relative folder under home."""
        h = self.put_host({"accounts": [{"name": "w", "configDir": ""}, {"name": "w", "configDir": "~/w"}, {"name": "r", "configDir": "r/d"}]})
        self.assertEqual((routes.folder(h, "w", "/home/dev"), routes.folder(h, "r", "/home/dev"), routes.folder(h, "x", "/home/dev")),
                         ("/home/dev/w", "/home/dev/r/d", None))
        rc, out, _ = control_ask("acctenv", f"host={h}", "name=x", "home=/home/dev")
        self.assertEqual((rc, out), (1, f"the account x this card started on is not in the host file's accounts ({h})\n"))


def control_ask(*args):
    """pylib.control's main() on ask <args>, in-process: (exit, stdout, stderr)."""
    out, err = io.StringIO(), io.StringIO()
    with mock.patch.object(sys, "stdout", out), mock.patch.object(sys, "stderr", err):
        rc = control.main(["pylib.control", tempfile.gettempdir(), "ask", *args])
    return rc, out.getvalue(), err.getvalue()


class Entry(Base):
    def test_the_cli_and_the_daemon_serve_the_seat_actions(self):
        """Bug caught: the seat actions ran in-process only: python3 -S -m pylib.control (the fallback with no
        daemon) or the daemon's module control (daemon.controlrun()) did not take them."""
        env = dict(os.environ, PYTHONPATH=CONVEYOR)
        p = subprocess.run(["python3", "-S", "-m", "pylib.control", *self.argv(["card", "4", "judge", "gpt-x"], CARDKEYS)[1:]],
                           env=env, capture_output=True, text=True, check=False)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(json.loads(p.stdout)["cards"], {"4": {"judge": {"model": "gpt-x"}}})
        out = io.StringIO()
        with mock.patch.object(sys, "stdout", out), mock.patch.object(sys, "stderr", io.StringIO()):
            rc = daemon.controlrun(self.dir, self.argv(["model", "codex", "gpt-x", "low"], SEATKEYS)[2:])
        self.assertEqual((rc, json.loads(out.getvalue())["model"]), (0, {"cli": "codex", "model": "gpt-x", "effort": "low"}))


# The engine's own control(), sourced with the engine's facts (lib/control.sh; PYMOD of lib/records.sh; CAP0, EFFORTS,
# CLINAMES, OKMODELS, MISSING and acctdir() of lib/paths.sh), its GitHub reads and side effects stubbed, the host's report
# (hostclis) and the pack's models.allowed (packget) read from S/clis and S/allowed. Each line of S/actions runs under
# CONVEYOR_PY_VERIFY=1, which checks a helper of lib/paths.sh or lib/preset.sh the action calls against its shell (the
# action itself has no shell to check against); each line prints the action, its exit, verify's complaint and what
# pylib.control made (each kind once, by a comma).
HARNESS = r'''
R=$1 S=$2
HERE=$R CODE=$R STATE=$S/cards.jsonl CONTROL=$S/control.json HOLDLOG=$S/holds HOST=$S/host.json
eval "$(sed -n "/^PYMOD='/,/^import runpy/p" "$R/lib/records.sh")"
for v in CAP0 CLINAMES OKMODELS MISSING; do eval "$(awk -v v="$v" 'index($0, v "=") == 1 { on = 1 } on { print } on && /'"'"'$/ { exit }' "$R/lib/paths.sh")"; done
EFFORTS=$(jq -ce . "$R/lib/efforts.json") || exit 99
eval "$(awk '/^acctdir\(\) \{/ { on = 1 } /^acctnames\(\)/ { on = 0 } /^acctenv\(\) \{/ { on = 1 } /^# <folder from acctenv>/ { on = 0 } on' "$R/lib/paths.sh")"
. "$R/lib/control.sh" || exit 99
names() { :; }; endedrecs() { :; }; turncards() { :; }; movedlocked() { :; }; blockclear() { :; }; signinback() { :; }
splitunnote() { :; }; wakeloop() { :; }; stdb() { [ "$1" = sync ]; }
hostclis() { HOST_R=$(< "$S/clis"); printf '%s\n' "$HOST_R"; }
packget() { if [ "$1" = models.allowed ]; then printf -v "$2" %s "$(< "$S/allowed")"; else printf -v "$2" %s 'area:'; fi; }
# Each run of pylib.control (ctlrun(): python3 -S -c PYMOD pylib.control.__main__ <state> <kind> ...) logs what it
# made: ask's question, or the action after apply's or preset's "--".
python3() {
  local a=("$@") i=6
  if [ "${a[5]:-}" = ask ]; then echo "ask ${a[6]:-}"; else while [ "$i" -lt "$#" ] && [ "${a[i]}" != -- ]; do i=$((i + 1)); done; echo "${a[5]:-} ${a[i+1]:-}"; fi >> "$S/py"
  command python3 "$@"
}
# macOS's paste (BSD) prints its usage and fails with no file operand; GNU's reads stdin. This stand-in fails as BSD's
# does, so a harness line that calls paste with no `-` (its action log then lost on macOS) fails on Linux too.
paste() { [ "${!#}" = - ] || { echo "usage: paste [-s] [-d delimiters] file ..." >&2; return 1; }; command paste "$@"; }
while IFS= read -r l; do
  : > "$S/py"
  ( export CONVEYOR_PY_VERIFY=1 CONVEYOR_NOW=1767225600; eval "set -- $l"; control "$@" ) > /dev/null 2> "$S/err"; rc=$?
  printf '%s\t%s\t%s\t%s\n' "$l" "$rc" "$(grep -m1 CONVEYOR_PY_VERIFY "$S/err")" "$(sort -u "$S/py" | paste -sd, -)"
done < "$S/actions"
'''


# The same engine, with lib/preset.sh too, the pack's models.claudeProxy read from S/proxy, envof() (conveyor.sh)
# stubbed, GitHub's newest issue one higher at each read, and the settings file S/settings.json. Each line of S/lines
# is a call of a helper run under CONVEYOR_PY_VERIFY=1 (pysame() and pyboth(), lib/pyverify.sh), in a subshell of its
# own (no seat kept from a line before); each prints the line, its exit, verify's complaint and what pylib.control made.
HELPERS = HARNESS.split("while IFS=")[0] + r'''
eval "$(grep '^MODELS0=' "$R/lib/paths.sh")"; declare -gA CLIBIN=([antigravity]=agy)
. "$R/lib/preset.sh" || exit 98
packget() { case $1 in models.allowed) printf -v "$2" %s "$(< "$S/allowed")" ;; models.claudeProxy) printf -v "$2" %s "$(< "$S/proxy")" ;; *) printf -v "$2" %s 'area:' ;; esac; }
envof() { :; }; CLAUDE_SETTINGS=$S/settings.json; mkdir -p "$S/bin"; PATH=$S/bin:/usr/bin:/bin
# stub: presetnewest() runs gh under timeout, so a function cannot stand in for it; it reads no network here. Each
# read finds an issue newer than the last (77 first), as when one opens between pylib.control's read and the shell's.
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
        """Bug caught: control() made a seat, card or account action with jq alone (not in CTLPY, so pylib.control
        never made it, even when it asked pylib.control a lookup on the way), or the action failed. One bash for all
        the lines: control() is lib/control.sh's own, which only a bash runs."""
        self.put({"cards": {"9": {"reviewer": {"model": "gpt-x"}}}, "newer": {"t": "café"}})
        self.put('{"claude":null,"codex":["gpt-x"],"opencode":null,"antigravity":null}', os.path.join(self.dir, "clis"))
        self.put(ALLOWED, os.path.join(self.dir, "allowed"))
        self.put({"accounts": [{"name": "work", "configDir": "~/w"}]}, self.host)
        actions = ["model claude claude-x high", "model opencode p/m", "reviewer codex gpt-x", "judge antigravity gem-1",
                   "tests claude claude-a low", "judge off", "judge on", "judge always b a b", "judge rare P2 P0 P2",
                   "judge rare none", "judge light claude-a low", "judge light default", "reviewer default", "card 12 builder claude-b medium", "card 12 reviewer gpt-x",
                   "card 12 judge opencode:p/m", "card 12 builder clear", "card 13 judge gpt-x low", "card 13 clear",
                   "card 9 reviewer clear", "account work", "review-account work", "account", "review-account"]
        with open(os.path.join(self.dir, "actions"), "w", encoding="utf-8") as f:
            f.write("\n".join(actions) + "\n")
        env = dict(os.environ, HOME=self.dir)
        for k in ("CONVEYOR_RELEASEBY", "CONVEYOR_UNLABELED", "CTLSYNC", "CONVEYOR_SETUP_KEYS", "CONVEYOR_STDB_SOCK"):
            env.pop(k, None)
        p = subprocess.run(["bash", "-c", HARNESS, "harness", CONVEYOR, self.dir], env=env, capture_output=True, text=True, check=False)
        self.assertEqual(p.returncode, 0, p.stderr)
        got = [tuple(x.split("\t")) for x in p.stdout.splitlines()]
        # pylib.control wrote each action itself (apply <action>), not only a lookup it asks on the way (ask allowed of
        # modelsallowed() for a card's seat, ask acctdir for an account's name).
        self.assertEqual([(*x[:3], "apply " + x[0].split()[0] in x[3].split(",")) for x in got],
                         [(x, "0", "", True) for x in actions], p.stdout)

    def test_each_seat_route_account_and_preset_helper_is_made_by_pylib_control(self):
        """Bug caught: seat(), modelsallowed(), proxyroute(), routekey(), codexargs(), acctdir(), acctenv() or a
        preset action stayed on the shell's jq alone (pylib.control never made it, even when it asked pylib.control a
        lookup on the way), or, for acctenv() (lib/paths.sh) and the preset actions (lib/preset.sh), which keep their
        shell to check against, pylib.control's answer differs from the shell's own in its exit, its bytes or
        control.json's, as when each side of a preset write read its own newest issue (pyonce(), lib/pyverify.sh). One
        bash for all the lines: the helpers are the engine's own shell functions, which only a bash runs."""
        self.put({"model": {"cli": "codex", "model": "gpt-x", "effort": "low"}, "cards": {"12": {"builder": {"model": "claude-b"}}},
                  "fix": {"model": "claude-a"}, "start": "held", "startHeld": [{"from": 3, "to": None}]})
        # agy lists gem-1 at two efforts: modelsettings()'s modelEfforts gives gem-1 those alone, on both sides.
        self.put('{"claude":null,"codex":["gpt-x"],"opencode":null,"antigravity":["gem-1-low","gem-1-high"]}', os.path.join(self.dir, "clis"))
        self.put(ALLOWED, os.path.join(self.dir, "allowed"))
        self.put({"baseUrl": "https://p.example.com", "keyEnv": "PK", "roles": {"builder": "fallback"}}, os.path.join(self.dir, "proxy"))
        self.put({"accounts": [{"name": "work", "configDir": ""}, {"name": "work", "configDir": "~/w"}],
                  "codexProxy": {"kind": "proxy", "baseUrl": "https://c.example.com", "keyEnv": "CK", "keyFile": "key"}}, self.host)
        self.put({"conveyorPreset": 1, "presets": [{"id": "mine", "name": "Mine", "version": 2, "set": {"cap": 3, "start": "queue",
                  "bogus": 1, "rules": {"push": False}}}]}, os.path.join(self.dir, "presets.json"))
        self.put({"env": {"PK": "sk-set"}}, os.path.join(self.dir, "settings.json"))
        self.put("sk-file\n", os.path.join(self.dir, "key"))
        os.chmod(os.path.join(self.dir, "key"), 0o600)
        # Each line, and what pylib.control must make for it: the helper's own answer, not only a lookup it asks on the
        # way (seat() asks allowed first, codexargs() asks routekey after its route).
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
        # The lines that change nothing exit 0, but for a name or preset there is none of, or a version not in force.
        self.assertEqual([x[0] for x in got if x[1] != "0"], ["acctenv nobody", "presetget nope", "presetapply mine --version 1"])

    def test_default_seats_and_models_seed_use_claude_5_6(self):
        """Bug caught: a new control record or a new pack's MODELS0 seed (or repo pack models) starts on
        Claude 5.5 instead of 5.6, or drops 5.5 from the allowed list."""
        core = importlib.import_module("pylib.control.core")
        rec, _ = core.read(os.path.join(self.dir, "missing.json"), core.defaults(DEFAULTS), FACTS)
        self.assertEqual((rec["model"]["model"], rec["judge"]["model"]), ("claude-opus-5-6", "claude-opus-5-6"))
        with open(os.path.join(CONVEYOR, "lib", "paths.sh"), encoding="utf-8") as f:
            line = next(x.strip() for x in f if x.startswith("MODELS0='"))
        models0 = line[len("MODELS0='"):-1]
        seeded = json.loads(seats.allowed("", "", models0))
        with open(os.path.join(os.path.dirname(CONVEYOR), ".conveyor", "project.json"), encoding="utf-8") as f:
            pack = json.load(f)
        for label, allowed in (("MODELS0", seeded), ("project.json", pack["models"]["allowed"])):
            for key in ("claude", "claude-reviewer"):
                lst = allowed[key]
                self.assertEqual(lst[0], "claude-opus-5-6", f"{label} {key} seed")
                self.assertIn("claude-opus-5-5", lst, f"{label} {key} must keep opus 5.5")
                self.assertLess(lst.index("claude-sonnet-5-6"), lst.index("claude-sonnet-5-5"),
                                f"{label} {key} sonnet order")


if __name__ == "__main__":
    unittest.main()
