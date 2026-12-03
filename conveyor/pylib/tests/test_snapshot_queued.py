# SPDX-License-Identifier: Apache-2.0
"""The dependency reads of the cards with no GitHub issue that wait to be picked, made in Python
(pylib/snapshot/queued.py), against the values the bash snapshot gave (queuedparents() and queuedfar(),
lib/snapshot.sh, with parentlines() and parentbodies(), lib/partwait.sh, and farstates(), lib/issues.sh) on the same
state folder with no GitHub folder: cf and cp, which the snapshot reads into its queue.cards, the same JSON text key
for key. gh is a stub on PATH. Run by conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_queued.py."""
# unit: conveyor/pylib/snapshot/queued.py
# unit: conveyor/pylib/snapshot/assemble.py
import contextlib
import importlib
import io
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
assemble = importlib.import_module("pylib.snapshot.assemble")
facts = importlib.import_module("pylib.snapshot.facts")
jqv = importlib.import_module("pylib.snapshot.jqv")
queued = importlib.import_module("pylib.snapshot.queued")
snapfix = importlib.import_module("pylib.tests.snapfix")
enc = jqv.enc
write, gitdo = snapfix.write, snapfix.gitdo

PACK = {"owner": {"name": "Dana"}, "remote": "origin", "defaultBranch": "main", "productPaths": ["src/"], "linkFromMain": [],
        "labels": {"built": "built", "followup": "follow-up", "type": "bug", "priorities": ["P0", "P1", "P2"], "areaPrefix": "area:",
                   "nonProductAreas": []},
        "test": {"command": "true"}, "push": {"env": {}}, "models": {}}
LANDED = "c20261110T010000-ex-0"
# The parents' bodies GitHub gives (by number); a parent not here GitHub cannot give (null, and gh exits 1).
# #12's line of one card id is read with its other lines (#2621, review E4: it read as a bad line, so its follow-up waited for good).
BODIES = {"12": "Fix it.\nDepends on: #3\nDepends on: other/x#5\nDepends on: c20261110T020000-ex-0", "14": "Depends on: soon", "15": "Depends on: #8", "16": "Depends on: #9"}
# stub: gh as GitHub would answer the parents' bodies, the owner and the far issues' states: no network in a test.
GH = r"""#!/bin/sh
case "$1 $2" in
"repo view") echo ex-owner ;;
"issue view")
  case "$*" in
  *"--repo ex-owner/tools"*) echo '{"state":"OPEN"}' ;;
  *"--repo other/x"*) echo '{"state":"CLOSED"}' ;;
  *) echo "GraphQL: Could not resolve to a Repository" >&2; exit 1 ;;
  esac ;;
"api graphql")
  q=''
  for a in "$@"; do case $a in "query="*"{ body }"*) q=$a ;; esac; done
  [ -n "$q" ] || exit 1
  printf '%s\n' "$q" >> "$GHLOG"
  out=$(printf '%s' "$q" | grep -o 'i[0-9]*: issue' | jq -cRn --slurpfile b "$GHBODIES" \
    '{data: {repository: ([inputs | .[1:-7] | {key: "i\(.)", value: ($b[0][.] | if . == null then null else {body: .} end)}] | from_entries)}}')
  printf '%s\n' "$out"
  case $out in *':null'*) exit 1 ;; esac ;;
*) exit 1 ;;
esac
"""


def entry(i, **kw):
    return {"id": f"e{i}", "title": f"t{i}", "time": "2026-11-10T00:00:00Z", **kw}


def follow(i, parent, **kw):
    return entry(i, label=f"Review follow-up of #{parent}", parent=parent, **kw)


# A follow-up whose parent names #3 and a closed far issue; one whose parent GitHub cannot give, one whose parent has a
# line that is no list of #N; a far issue of the owner's repo by "repo #N" and one gh cannot read; a follow-up whose
# card landed (stale: its parent is not asked); a held one (its parent is not asked, its body still read).
CARDS = [follow(1, 12, body="Depends on: c20261110T000000-ex-0"), follow(2, 13), follow(3, 14),
         entry(4, body="Depends on: tools #7\nDepends on: gone/y#9"), follow(5, 15, card=LANDED), follow(6, 16, held=True)]


def fixture(d):
    """Main's checkout (the state folder inside it, as the shell finds it with no host file's record), a landed card
    of no issue in the card records, and the gh stub."""
    main = os.path.join(d, "main")
    st = os.path.join(main, "conveyor", "state")
    write(os.path.join(main, ".conveyor", "project.json"), json.dumps(PACK))
    write(os.path.join(main, ".gitignore"), "conveyor/\n")
    gitdo(d, "init", "-q", "-b", "main", main)
    gitdo(main, "add", "-A")
    gitdo(main, "commit", "-qm", "pack")
    line = {"card": LANDED, "issue": 0, "step": "landed", "time": "2026-11-10T01:00:00Z", "result": "ok", "sha": "a" * 40, "reason": "",
            "repo": "ex", "tokens": {"claude": 0, "codex": 0}, "product": False}
    write(os.path.join(st, "cards.jsonl"), json.dumps(line) + "\n")
    write(os.path.join(st, "control.json"), "{}\n")
    os.makedirs(os.path.join(d, "cards"))
    write(os.path.join(d, "bin", "gh"), GH)
    os.chmod(os.path.join(d, "bin", "gh"), 0o755)
    write(os.path.join(d, "bodies.json"), json.dumps(BODIES))
    return main, st


# The engine's limits the snapshot is asked with (FLAKY_DAYS, lib/flaky.sh; TAMAX, lib/testaction.sh; TADEBUGMAX and
# TADEBUGLIMIT, lib/testdebug.sh).
LIMITS = {"fd": 7, "tam": 3, "tdx": 3, "tdl": 2700}


def ask(*ns):
    """The question of the parents' bodies the bash snapshot asked gh (api graphql) for the issues ns."""
    return ("query=query($owner: String!, $repo: String!) { repository(owner: $owner, name: $repo) { "
            + " ".join(f"i{n}: issue(number: {n}) {{ body }}" for n in ns) + " } }")


class Same(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.addCleanup(self.d.cleanup)
        d = self.d.name
        self.main, self.st = fixture(d)
        # The stub first on PATH, before any gh of this machine.
        self.env = {"PATH": f"{d}/bin:{os.environ.get('PATH', '')}", "GHBODIES": os.path.join(d, "bodies.json"), "GHLOG": os.path.join(d, "ghlog")}

    def asks(self):
        """The questions of the parents' bodies gh was asked since the last call."""
        p = self.env["GHLOG"]
        if not os.path.exists(p):
            return []
        with open(p, encoding="utf-8") as f:
            out = f.read().splitlines()
        os.remove(p)
        return out

    def snapshot(self, consts):
        """(the Python snapshot's record, its (cf, cp)) with no GitHub folder."""
        seen, real = [], assemble.far
        pout, perr = io.StringIO(), io.StringIO()
        with mock.patch.dict(os.environ, self.env), mock.patch.object(assemble, "far", lambda f: seen.append(real(f)) or seen[-1]), \
                contextlib.redirect_stdout(pout), contextlib.redirect_stderr(perr):
            rc = assemble.run(self.st, snapfix.snapargs(self.main, self.d.name, consts))
        self.assertEqual(rc, 0, perr.getvalue()[-2000:])
        self.assertEqual(len(seen), 1)
        return jqv.loads(pout.getvalue()), seen[0]

    def test_fields(self):
        """Bug caught: with no GitHub folder the Python snapshot gives cf and cp as null (left to this part of the
        port), or reads them otherwise than the bash snapshot did on the same folder (the values below are its own):
        a parent's lines joined, one GitHub cannot give or with a line that is no list of #N nor one card id as null,
        a landed or held follow-up's parent asked, the far states of the parents' lines and the cards' own (closed,
        open, one gh cannot read with its error), or the bodies lost when gh exits 1 beside an answer."""
        rec = json.dumps({"cards": CARDS})
        write(os.path.join(self.st, "testactions", "cards.json"), rec)
        r, (cf, cp) = self.snapshot(LIMITS)
        self.assertEqual(self.asks(), [ask(12, 13, 14)], "the Python snapshot asked GitHub for other parents than the bash snapshot")
        self.assertEqual(enc(cp), '{"12":"Depends on: #3\\nDepends on: other/x#5\\nDepends on: c20261110T020000-ex-0","13":null,"14":null}')
        self.assertEqual(enc(cf), '{"other/x#5":{"open":false},"gone/y#9":{"open":true,"error":"GraphQL: Could not resolve to a Repository"},'
                                  '"tools #7":{"open":true}}')
        qc = {c["card"]: c for c in r["queue"]["cards"]}
        # #12's card id line holds its follow-up too: that card has no landed line (else it started before it landed).
        self.assertEqual(qc["e1"]["fromParent"], {"parent": 12, "waitsFor": [3, "c20261110T020000-ex-0"]})
        self.assertEqual([qc[k]["fromParent"]["unread"] for k in ("e2", "e3")], [True, True])
        self.assertEqual(qc["e4"]["waitsFor"], ["gone/y#9", "tools #7"])

    def test_no_source_state(self):
        """Bug caught: with no record of the cards (no file), or an empty one, the Python snapshot gives cf or cp
        otherwise than the bash snapshot did (null both), or asks GitHub."""
        rec = os.path.join(self.st, "testactions", "cards.json")
        _, got = self.snapshot(LIMITS)
        self.assertEqual(got, (None, None))
        write(rec, "")
        _, got = self.snapshot(LIMITS)
        self.assertEqual(got, (None, None))
        self.assertEqual(self.asks(), [])

    def test_odd_records(self):
        """Bug caught: a record of the cards that does not read (not JSON, cards no list, an entry no object, a card id
        or a body of another type) gives cf or cp where the bash snapshot gave null, or the reverse; an empty list
        gives other than {}; and over 100 parents are not asked 100 a question as the bash snapshot asked them. The
        values are the bash snapshot's own."""
        recs = ["not json", '{"cards": {}}', '{"cards": []}', '{"cards": [3]}', json.dumps({"cards": [follow(1, 2, card=5)]}),
                json.dumps({"cards": [entry(1, body=7)]}), json.dumps({"cards": [follow(i, i) for i in range(1, 102)]})]
        f = facts.Facts(self.st, facts.parse(snapfix.snapargs(self.main, self.d.name, LIMITS)))
        got = []
        with mock.patch.dict(os.environ, self.env):
            for t in recs:
                write(os.path.join(self.st, "testactions", "cards.json"), t)
                cf, cp = queued.far(f)
                got.append({"cf": cf, "cp": cp})
        self.assertEqual(self.asks(), [ask(*range(1, 101)), ask(101)])
        self.assertEqual([enc(x) for x in got[:6]], ['{"cf":null,"cp":null}'] * 2 + ['{"cf":{},"cp":{}}'] + ['{"cf":null,"cp":null}'] * 2
                         + ['{"cf":null,"cp":{}}'])
        bodies = {"12": BODIES["12"].split("\n", 1)[1], "15": BODIES["15"], "16": BODIES["16"]}
        self.assertEqual(enc(got[6]), enc({"cf": {"other/x#5": {"open": False}}, "cp": {str(i): bodies.get(str(i)) for i in range(1, 102)}}))


if __name__ == "__main__":
    unittest.main()
