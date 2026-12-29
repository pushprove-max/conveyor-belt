# SPDX-License-Identifier: Apache-2.0
"""What the snapshot's port reads beside the card lines (pylib/snapshot/): the benefit approvals of the open issues and
the release fix lines, against the jq of lib/benefit.sh and lib/fulltest.sh run on the same fixtures; and, on fixtures
with GitHub and the pack stood in for, the open issues and their far dependencies, the pick list's follow-ups, the pack
check, the report a test command gives, a running card's live part, the Claude routes and the Rules presets. Run by
conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_reads.py."""
# unit: conveyor/pylib/snapshot/benefit.py
# unit: conveyor/pylib/snapshot/rellimit.py
# unit: conveyor/pylib/snapshot/issues.py
# unit: conveyor/pylib/snapshot/upnext/__init__.py
# unit: conveyor/pylib/snapshot/facts.py
# unit: conveyor/pylib/snapshot/timesplan.py
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/snapshot/hostcli.py
# unit: conveyor/pylib/snapshot/parts.py
import importlib
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
benefit = importlib.import_module("pylib.snapshot.benefit")
rellimit = importlib.import_module("pylib.snapshot.rellimit")
cards = importlib.import_module("pylib.snapshot.cards")
issues = importlib.import_module("pylib.snapshot.issues")
upnext = importlib.import_module("pylib.snapshot.upnext")
facts = importlib.import_module("pylib.snapshot.facts")
timesplan = importlib.import_module("pylib.snapshot.timesplan")
rowsio = importlib.import_module("pylib.snapshot.rowsio")
hostcli = importlib.import_module("pylib.snapshot.hostcli")
healthin = importlib.import_module("pylib.snapshot.healthin")
parts = importlib.import_module("pylib.snapshot.parts")
panels = importlib.import_module("pylib.snapshot.panels")
enc = importlib.import_module("pylib.snapshot.jqv").enc



snapfix = importlib.import_module("pylib.tests.snapfix")
jq, source, quoted, NOW = snapfix.jq, snapfix.source, snapfix.quoted, snapfix.NOW


def edit(by, text, at, deleted=None):
    return {"editor": {"login": by}, "diff": text, "editedAt": at, "deletedAt": deleted}


A = "Some text.\nBenefit: Not measured."
B = A + "\nBenefit approved: 2026-12-02"
T = [A + "\nBenefit approved: cachee e timings measured.", A + "\nBenefit approved: cache timings measured."]


def issue(n, body=B, author="col", edits=(), total=None, comments=(), labels=()):
    return {"number": n, "body": body, "author": {"login": author} if author else None,
            "userContentEdits": {"totalCount": len(edits) if total is None else total, "nodes": list(edits)},
            "comments": {"nodes": list(comments)}, "timelineItems": {"nodes": list(labels)}}


def say(by, body, edited=None):
    return {"author": {"login": by}, "body": body, "lastEditedAt": edited}


def tag(by, kind="LabeledEvent", name="benefit-approved"):
    return {"__typename": kind, "actor": {"login": by}, "label": {"name": name}}


# GitHub's answer for the held issues, one shape each (viewer me, repository owner boss, pack owner pk, collaborator
# col): the owner's own text (#1); the owner's line added to a collaborator's text (#2); a line a stranger added (#3);
# a history with a deleted version (#4) or not read whole (#5); the owner's typo fix of a collaborator's approval line
# (#6); a collaborator's save after the owner's line (#7); comments of the owner, the viewer, the pack owner, a
# collaborator, an edited one, an empty line and one over 500 characters (#8 to #14); the label by the owner, by a
# collaborator, taken off and of another name (#15 to #18); no author and no history (#19); the owner's fix of a
# collaborator's line whose letters do not start `benefit` (`Benfeit approved:`, #21); a later owner edit that changes
# a line and adds a second approval line, which must not cancel the first owner line (#22); an owner line taken out
# that comes back by the owner's typo fix of a collaborator's `Benfeit approved:` line, which must stay held (#23).
ANSWER = {"data": {"viewer": {"login": "me"}, "repository": {"owner": {"login": "boss"}, **{f"i{x['number']}": x for x in [
    issue(1, author="boss"),
    issue(2, edits=[edit("me", B, "2026-11-02T00:00:00Z"), edit("col", A, "2026-11-01T00:00:00Z")]),
    issue(3, edits=[edit("col", A, "2026-11-01T00:00:00Z"), edit("eve", B, "2026-11-02T00:00:00Z")]),
    issue(4, edits=[edit("col", A, "2026-11-01T00:00:00Z", "2026-11-03T00:00:00Z"), edit("boss", B, "2026-11-02T00:00:00Z")]),
    issue(5, edits=[edit("col", A, "2026-11-01T00:00:00Z"), edit("boss", B, "2026-11-02T00:00:00Z")], total=3),
    issue(6, body=T[1], edits=[edit("col", T[0], "2026-11-01T00:00:00Z"), edit("boss", T[1], "2026-11-02T00:00:00Z")]),
    issue(7, body=B + "\nMore.", edits=[edit("col", A, "2026-11-01T00:00:00Z"), edit("boss", B, "2026-11-02T00:00:00Z"),
                                        edit("col", B + "\nMore.", "2026-11-03T00:00:00Z")]),
    issue(8, body=A, comments=[say("boss", "Approve.\nBenefit approved: 2026-12-02")]),
    issue(9, body=A, comments=[say("me", "Benefit approved: 2026-12-02")]),
    issue(10, body=A, comments=[say("pk", "Benefit approved: 2026-12-02")]),
    issue(11, body=A, comments=[say("col", "Benefit approved: 2026-12-02")]),
    issue(12, body=A, comments=[say("boss", "Benefit approved: 2026-12-02", "2026-12-03T00:00:00Z")]),
    issue(13, body=A, comments=[say("boss", "Benefit approved:  ")]),
    issue(14, body=A, comments=[say("boss", "Benefit approved: " + "x" * 483)]),
    issue(15, body=A, labels=[tag("boss")]),
    issue(16, body=A, labels=[tag("col")]),
    issue(17, body=A, labels=[tag("boss"), tag("col", "UnlabeledEvent")]),
    issue(18, body=A, labels=[tag("boss", name="approved")]),
    issue(19, body=A, author=None, edits=[]),
    issue(21, body=A + "\nBenefit approved: cache timings measured.",
          edits=[edit("col", A + "\nBenfeit approved: cache timings measured.", "2026-11-01T00:00:00Z"),
                 edit("boss", A + "\nBenefit approved: cache timings measured.", "2026-11-02T00:00:00Z")]),
    issue(22, body="Keys.\n" + B + "\nBenefit approved: verified.",
          edits=[edit("col", A, "2026-11-01T00:00:00Z"), edit("boss", B, "2026-11-02T00:00:00Z"),
                 edit("boss", "Keys.\n" + B + "\nBenefit approved: verified.", "2026-11-03T00:00:00Z")]),
    issue(23, body=B, edits=[edit("col", A, "2026-11-01T00:00:00Z"), edit("boss", B, "2026-11-02T00:00:00Z"),
                             edit("boss", A, "2026-11-03T00:00:00Z"),
                             edit("col", B.replace("Benefit approved", "Benfeit approved"), "2026-11-04T00:00:00Z"),
                             edit("boss", B, "2026-11-05T00:00:00Z")]),
    issue(24, body=A, comments=[say("boss", "The form:\n```\nBenefit approved: example reason\n```")]),
    issue(25, body=A + "\n```\nBenefit approved: example reason\n```",
          edits=[edit("col", A, "2026-11-01T00:00:00Z"), edit("boss", A + "\n```\nBenefit approved: example reason\n```", "2026-11-02T00:00:00Z")]),
    issue(26, body=A, comments=[say("boss", "```\nBenefit approved: example reason\n```\nBenefit approved: 2026-12-02")]),
    issue(27, body=T[1] + "\n```\n" + T[1].split("\n")[-1] + "\n```",
          edits=[edit("col", A + "\nBenfeit approved: cache timings measured.", "2026-11-01T00:00:00Z"), edit("boss", T[1], "2026-11-02T00:00:00Z"),
                 edit("boss", T[1] + "\n```\n" + T[1].split("\n")[-1] + "\n```", "2026-11-03T00:00:00Z")]),
    issue(28, body=A + "\n```\n```\nBenefit approved: example reason\n```\n```",
          edits=[edit("col", A, "2026-11-01T00:00:00Z"), edit("boss", A + "\n```\nBenefit approved: example reason\n```", "2026-11-02T00:00:00Z"),
                 edit("boss", A + "\n```\n```\nBenefit approved: example reason\n```\n```", "2026-11-03T00:00:00Z")]),
    issue(29, body=A + "\n```\nBenefit approved: example reason\n```\n\nBenefit approved: 2026-12-02",
          edits=[edit("col", A, "2026-11-01T00:00:00Z"), edit("boss", A + "\n```\nBenefit approved: example reason\n```", "2026-11-02T00:00:00Z"),
                 edit("boss", A + "\n```\nBenefit approved: example reason\n```\n\nBenefit approved: 2026-12-02", "2026-11-03T00:00:00Z")]),
    issue(30, body=A + "\n```\nBenefit approved: example reason\n\n```\n\nBenefit approved: 2026-12-02",
          edits=[edit("col", A, "2026-11-01T00:00:00Z"), edit("boss", A + "\n```\nBenefit approved: example reason\n```", "2026-11-02T00:00:00Z"),
                 edit("boss", A + "\n```\nBenefit approved: example reason\n\n```\n\nBenefit approved: 2026-12-02", "2026-11-03T00:00:00Z")]),
    issue(31, body=A, comments=[say("boss", "<!--\n~~~\n-->\n\n~~~\nBenefit approved: example reason\n~~~")]),
    issue(32, body=A + "\n<!--\n~~~\n-->\n\n~~~\nBenefit approved: example reason\n~~~", author="boss"),
    issue(33, body=A, comments=[say("boss", "Runs in <5 s now.\nBenefit approved: 2026-12-02")]),
    issue(34, body=A, comments=[say("boss", "Runs\rfaster now.\nBenefit approved: 2026-12-02")]),
]}}}}
OPEN = ([{"number": n, "title": f"t{n}", "body": A} for n in range(1, 20)] + [{"number": 20, "title": "t20", "body": "Benefit: Saves 2 s."}]
        + [{"number": n, "title": f"t{n}", "body": A} for n in range(21, 35)])
YES = [1, 2, 8, 9, 10, 15, 22, 26, 29, 30, 33]
# The owner's example of the approval line in a code fence, of a comment (#24) or added to the text (#25), is no yes;
# a comment with such an example and an approval line outside the fence is one (#26); after the owner's typo fix of a
# collaborator's `Benfeit approved:` line, an owner edit that adds a fenced copy of the line is none (#27: the copy
# raised the line's count, though no line outside a fence was added); an owner edit that splits the fence of #25
# round the example is none (#28: the line shows outside a fence, but the edit put in fence lines and no approval
# line); after such an example, an owner edit that adds an approval line outside the fence is one (#29), also when
# it adds an empty line in the fence too (#30: the empty line's fence mark made it read as a changed line).
# A fence line hidden in an HTML comment before the owner's fenced example, in a comment (#31) or the owner's own text
# (#32), is no yes: GitHub shows the example in a fence, but unfenced() read the hidden line as the opener and the real
# opener as a closer, so the example read as outside a fence. Odd data: a `<` before a digit is no HTML (#33 is a yes).
# A comment the fence reader refuses (pylib/fences.py: a CR, which GitHub reads as a line end and the reader does not)
# is no yes either, and its refusal names the line (#34); before, the reader read such a text by guess.


class Benefit(unittest.TestCase):
    def test_benefityes_is_jq(self):
        # Whether the owner gave a held issue a yes (benefityes(), lib/benefit.sh): a yes a stranger gave must not
        # release the benefit hold of the pick, and the owner's must.
        m = re.search(r"--slurpfile r <\(printf '%s\\n' \"\$r\"\) \"\$BENEFIT\"'([^']*)'", source("lib/benefit.sh"))
        if m is None:
            self.fail("no jq of benefityes() in lib/benefit.sh")
        # $fe, as benefitfences() of lib/benefit.sh reads it from the answer: each text that has an approval line, with
        # all of its lines as the fence reader marks them.
        r = subprocess.run(["bash", "-c", '. "$1" && benefitfences', "_", os.path.join(CONVEYOR, "lib", "benefit.sh")],
                           input=json.dumps(ANSWER), capture_output=True, text=True, check=True)
        fe = r.stdout
        # Bug it catches: a text the fence reader refuses (#34) failed the whole read, or was refused with no line named.
        self.assertIn("line 1: a carriage return", r.stderr)
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f, \
                tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as g:
            json.dump(ANSWER, f)
            g.write(fe)
        try:
            want = jq(quoted("lib/benefit.sh", "BENEFIT") + m[1], OPEN, "--argjson", "ow", '["pk"]', "--argjson", "hist", "true",
                      "--slurpfile", "fe", g.name, "--slurpfile", "r", f.name)
        finally:
            os.unlink(f.name)
            os.unlink(g.name)
        got = benefit.benefityes(OPEN, ANSWER, ["pk"])
        self.assertEqual(enc(got), want)
        # Bug it catches: a yes read from the wrong account, a typo fix (in any word of the line: #21), an edited
        # comment, a removed label or an owner's example in a code fence (#24, #25).
        self.assertEqual([i["number"] for i in got if i.get("benefitYes")], YES, enc(got))
        # Only the issues with a claim are asked about: #20 has a Benefit: line with no unmeasured token.
        self.assertEqual(benefit.wanted(OPEN), list(range(1, 20)) + list(range(21, 35)))

    def test_benefityes_asks_400(self):
        # Bug: the approval question went to gh as one argument, about 450 characters an issue with a claim; with 400
        # such issues it passed Linux's limit for one argument (128 KiB), gh could not start (execve: E2BIG) and the
        # open issues could not be read. This gh fails as execve does there, and answers the question gh reads.
        def gh(f, args, timeout=None, failed_out=False, stdin=None):
            if any(len(a) > 131072 for a in args):
                raise issues.GhFailed("[Errno 7] Argument list too long: 'gh'")
            # As gh: only a typed field (-F) of `@-` is read from stdin; a raw one (-f) sends `@-` itself.
            q = " ".join((stdin or "") if a == "query=@-" and k and args[k - 1] in ("-F", "--field") else a for k, a in enumerate(args))
            ns = [int(n) for n in re.findall(r"issue\(number: (\d+)", q)]
            return json.dumps({"data": {"viewer": {"login": "me"}, "repository": {"owner": {"login": "boss"}, **{
                f"i{n}": issue(n, body=A, comments=[say("boss", "Benefit approved: 2026-12-02")] if n == 400 else []) for n in ns}}}})
        many = [{"number": n, "title": f"t{n}", "body": A} for n in range(1, 401)]
        with mock.patch.object(issues, "gh", gh):
            got = issues.benefityes({"owners": []}, many)
        self.assertEqual([i["number"] for i in got if i.get("benefitYes") is not None], list(range(1, 401)), "an issue was not asked about")
        self.assertEqual([i["number"] for i in got if i["benefitYes"]], [400], "the owner's comment on #400 was not read")


class ReleaseFix(unittest.TestCase):
    def test_relfixre_is_jq(self):
        # A `Release fix: <version>` line in an issue's or a card's text (relfixre(), lib/fulltest.sh): the dot is a
        # dot, the line may be any line of the text, and only a whole line counts.
        m = re.search(r"^RELFIXJQ='([^']*)'", source("lib/fulltest.sh"), re.MULTILINE)
        if m is None:
            self.fail("no RELFIXJQ in lib/fulltest.sh")
        bodies = ["Release fix: 1.2.3", "Intro\n  Release fix: 1.2.3 \r\nmore", "Release fix: 1x2x3", "Release fix: 1.2.30",
                  "x Release fix: 1.2.3", "Intro\nRelease fix: 1.2.3\n", ""]
        want = jq(quoted("lib/splithelpers.sh", "PICKEDBYENTRY") + quoted("lib/splithelpers.sh", "SPLITIDS") + m[1] + ' map(test(relfixre("1.2.3")))', bodies)
        rx = re.compile(rellimit.relfixre("1.2.3"))
        self.assertEqual(enc([rx.search(b) is not None for b in bodies]), want)

    def test_fixlist_matches_jq_during_run(self):
        # Bug it catches (#3985): relfixlist() and rellimit.fixlist() filtered by ended instead of since and dropped
        # open fixes created before the cutoff, pre-start fixes landed after since, and fixes filed during the run.
        m = re.search(r"^RELFIXJQ='([^']*)'", source("lib/fulltest.sh"), re.MULTILINE)
        if m is None:
            self.fail("no RELFIXJQ in lib/fulltest.sh")
        s = "2026-11-19T09:00:00Z"
        issues = [
            {"number": 10, "body": "Release fix: 1.1.0", "createdAt": "2026-11-19T08:00:00Z", "state": "CLOSED"},
            {"number": 11, "body": "Release fix: 1.1.0", "createdAt": "2026-11-19T08:10:00Z", "state": "OPEN"},
            {"number": 12, "body": "Release fix: 1.1.0", "createdAt": "2026-11-19T07:00:00Z", "state": "OPEN"},
            {"number": 13, "body": "Release fix: 1.1.0", "createdAt": "2026-11-19T07:30:00Z", "state": "CLOSED"},
            {"number": 14, "body": "Release fix: 1.1.0", "createdAt": "2026-11-19T07:40:00Z", "state": "CLOSED"},
            {"number": 15, "body": "Release fix: 1.1.0", "createdAt": "2026-11-19T09:20:00Z", "state": "OPEN"},
        ]
        lines = [
            {"card": "c10", "issue": 10, "step": "landed", "time": "2026-11-19T08:20:00Z"},
            {"card": "c11", "issue": 11, "step": "landed", "time": "2026-11-19T08:25:00Z"},
            {"card": "c13", "issue": 13, "step": "landed", "time": "2026-11-19T10:10:00Z"},
            {"card": "c14", "issue": 14, "step": "closed", "time": "2026-11-19T10:15:00Z"},
            {"card": "c20r", "issue": 0, "step": "landed", "time": "2026-11-19T08:30:00Z"},
            {"card": "c21r", "issue": 0, "step": "landed", "time": "2026-11-19T10:20:00Z"},
        ]
        ta = [
            {"id": "c20", "card": "c20r", "time": "2026-11-19T08:00:00Z", "body": "Release fix: 1.1.0"},
            {"id": "c21", "card": "c21r", "time": "2026-11-19T07:50:00Z", "body": "Release fix: 1.1.0"},
            {"id": "c22", "card": None, "time": "2026-11-19T07:45:00Z", "body": "Release fix: 1.1.0"},
            {"id": "c23", "card": None, "time": "2026-11-19T09:30:00Z", "body": "Release fix: 1.1.0"},
        ]
        want = jq(
            quoted("lib/splithelpers.sh", "PICKEDBYENTRY") + quoted("lib/splithelpers.sh", "SPLITIDS") + m[1] + ' relfixlist("1.1.0"; $s; ""; $c; $t; [])',
            issues,
            "--arg", "s", s, "--argjson", "c", enc(lines), "--argjson", "t", enc(ta),
        )
        got = rellimit.fixlist(issues, "1.1.0", s, "", lines, ta, [])
        self.assertEqual(enc(got), want)
        self.assertEqual(
            [(o["issue"], o.get("card"), o["state"]) for o in got],
            [(12, None, "open"), (13, None, "landed"), (14, None, "closed"), (15, None, "open"),
             (None, "c21", "landed"), (None, "c22", "open"), (None, "c23", "open")],
        )

    def _facts(self, d):
        f = mock.Mock(st=d, cards=os.path.join(d, "cards"), o={"owner": "boss"}, repo="repo", main=d)
        f.get.side_effect = lambda k: [] if k == "owners" else None
        f.text.side_effect = lambda k: "conveyor-followup" if k == "labels.followup" else ""
        return f

    def test_fixes_keeps_open_unheld_followups_of_landed_fixes(self):
        # Bug it catches (#3685): after every fix card of a failed release landed, rellimit.fixes() skipped grow and
        # returned "wait", marking open unheld review follow-up issues and TACARDS follow-ups with release: <version>.
        with tempfile.TemporaryDirectory() as d:
            f = self._facts(d)
            r = {"version": "1.1.0", "ended": "2026-11-19T10:00:00Z", "state": "failed", "restarted": None,
                 "waitStopped": None, "fixes": [{"issue": 20, "state": "landed"}], "fixesOwn": []}
            fu = [{"name": "conveyor-followup"}]
            iss = [{"number": 5, "body": "unrelated", "authorAssociation": "OWNER", "labels": []},
                   {"number": 30, "body": "Follow-up to #20", "authorAssociation": "OWNER", "labels": fu}]
            lines = [{"card": "c0-20", "issue": 20, "step": "landed", "followups": [30]}]
            got = rellimit.fixes(f, r, iss, lines, [], {})
            self.assertEqual(got, {"issues": [20, 30], "cards": []})
            rw = {**got, "version": "1.1.0"}
            self.assertNotIn("release", cards.relwait({"issue": 30}, rw))
            self.assertEqual(cards.relwait({"issue": 5}, rw)["release"], "1.1.0")
            # TACARDS review follow-up of landed TACARDS fix card (via follow-up label + Depends on:) and via parent.
            ta = [{"id": "c20261119T090000-p-0", "card": "c20261119T100100-p-0", "time": "2026-11-19T11:00:00Z",
                   "body": "Release fix: 1.1.0", "labels": [], "parent": None, "held": False},
                  {"id": "c20261119T110200-p-0", "card": None, "time": "2026-11-19T11:02:00Z",
                   "body": "Fix it.\nDepends on: c20261119T100100-p-0", "labels": ["conveyor-followup"], "parent": None, "held": False},
                  {"id": "c20261119T110300-p-0", "card": None, "time": "2026-11-19T11:03:00Z",
                   "body": "Ordinary.\nDepends on: c20261119T100100-p-0", "labels": [], "parent": None, "held": False},
                  {"id": "c20261119T110400-p-0", "card": None, "time": "2026-11-19T11:04:00Z",
                   "body": "Follow-up via parent.", "labels": ["conveyor-followup"], "parent": 20, "held": False}]
            tlines = [{"card": "c20261119T100100-p-0", "issue": 0, "step": "landed"}]
            got_ta = rellimit.fixes(f, {**r, "fixes": []}, [{"number": 5, "body": "x", "authorAssociation": "OWNER", "labels": []}], tlines, ta[:3], {})
            self.assertEqual(got_ta, {"issues": [], "cards": ["c20261119T090000-p-0", "c20261119T100100-p-0", "c20261119T110200-p-0"]})
            qcards = cards.queuecards(
                [{"card": "c20261119T110200-p-0", "kind": "followup", "pins": ["c20261119T110200-p-0"]},
                 {"card": "c20261119T110300-p-0", "kind": "issue", "pins": ["c20261119T110300-p-0"]}],
                {**got_ta, "version": "1.1.0"}, {})
            self.assertEqual([o.get("release") for o in qcards], [None, "1.1.0"])
            got_parent = rellimit.fixes(f, r, [{"number": 5, "body": "x", "authorAssociation": "OWNER", "labels": []}], lines, [ta[3]], {})
            self.assertEqual(got_parent, {"issues": [20, 30], "cards": ["c20261119T110400-p-0"]})
            # A landed fix issue still open on GitHub (e.g. landAs: pr) with no open follow-up transitions to "wait".
            open_landed = [{"number": 20, "body": "Release fix: 1.1.0", "createdAt": "2026-11-19T11:00:00Z", "authorAssociation": "OWNER", "labels": []}]
            self.assertEqual(rellimit.fixes(f, {**r, "fixes": []}, open_landed, [{"card": "c0-20", "issue": 20, "step": "landed"}], [], {}), "wait")

    def test_fixes_wait_when_followups_held_closed_landed_or_blocked(self):
        # Bug it catches (#3685): held, closed, landed, or blocked review follow-ups kept rellimit in fix mode instead
        # of entering "wait", or a new in-flight card after an earlier closed card was treated as ended.
        with tempfile.TemporaryDirectory() as d:
            f = self._facts(d)
            r = {"version": "1.1.0", "ended": "2026-11-19T10:00:00Z", "state": "failed", "restarted": None,
                 "waitStopped": None, "fixes": [{"issue": 20, "state": "landed"}], "fixesOwn": []}
            fu = [{"name": "conveyor-followup"}]
            iss30 = [{"number": 30, "body": "Follow-up to #20", "authorAssociation": "OWNER", "labels": fu}]
            base_lines = [{"card": "c0-20", "issue": 20, "step": "landed", "followups": [30]}]
            self.assertEqual(rellimit.fixes(f, r, iss30, base_lines, [], {"held": [30]}), "wait")
            self.assertEqual(rellimit.fixes(f, r, [], base_lines, [], {}), "wait")
            for step in ("landed", "closed", "blocked"):
                self.assertEqual(rellimit.fixes(f, r, iss30, base_lines + [{"card": "c30", "issue": 30, "step": step}], [], {}), "wait", step)
            # Newer in-flight card after an earlier closed card keeps fix mode active.
            self.assertEqual(rellimit.fixes(
                f, r, iss30, base_lines + [{"card": "c30a", "issue": 30, "step": "closed"}, {"card": "c30b", "issue": 30, "step": "picked"}], [], {}),
                {"issues": [20, 30], "cards": []})
            # Held or ended TACARDS follow-ups allow transition to "wait".
            tfix = {"id": "c20261119T090000-p-0", "card": "c20261119T100100-p-0", "time": "2026-11-19T11:00:00Z",
                    "body": "Release fix: 1.1.0", "labels": [], "parent": None, "held": False}
            tfu = {"id": "c20261119T110200-p-0", "card": None, "time": "2026-11-19T11:02:00Z",
                   "body": "Fix it.\nDepends on: c20261119T100100-p-0", "labels": ["conveyor-followup"], "parent": None, "held": True}
            tlines = [{"card": "c20261119T100100-p-0", "issue": 0, "step": "landed"}]
            self.assertEqual(rellimit.fixes(f, {**r, "fixes": []}, [], tlines, [tfix, tfu], {}), "wait")
            for step in ("landed", "closed", "blocked"):
                done_fu = {**tfu, "held": False, "card": "c20261119T110500-p-0"}
                self.assertEqual(rellimit.fixes(f, {**r, "fixes": []}, [], tlines + [{"card": "c20261119T110500-p-0", "issue": 0, "step": step}], [tfix, done_fu], {}), "wait", step)
            # Outsider's closed fix never started and not in fixesOwn leaves limit off (None).
            self.assertIsNone(rellimit.fixes(f, {**r, "fixes": [{"issue": 22, "state": "closed"}]}, [], [], [], {}))
            # End-to-end rellimit.rellimit() reads run.json and testactions/cards.json.
            snapfix.write(os.path.join(f.cards, "release", "run.json"), enc(r))
            snapfix.write(os.path.join(f.st, "testactions", "cards.json"), enc({"cards": [tfix, {**tfu, "held": False}]}))
            self.assertEqual(rellimit.rellimit(f, iss30, {}, [enc(base_lines[0]), enc(tlines[0])], ""),
                             {"issues": [20, 30], "cards": ["c20261119T090000-p-0", "c20261119T100100-p-0", "c20261119T110200-p-0"]})
            snapfix.write(os.path.join(f.st, "testactions", "cards.json"), enc({"cards": [tfix, tfu]}))
            self.assertEqual(rellimit.rellimit(f, iss30, {"held": [30]}, [enc(base_lines[0]), enc(tlines[0])], ""), rellimit.NONE)

    def test_unreadable_fix_set_does_not_show_ordinary_issues_as_ready(self):
        assemble = importlib.import_module("pylib.snapshot.assemble")
        with tempfile.TemporaryDirectory() as d:
            f = self._facts(d)
            run = {"step": "release", "version": "1.1.0", "ended": "2026-11-19T10:00:00Z"}
            issues = [{"number": 5, "title": "Ordinary", "body": "", "labels": [], "waits": []}]
            # A bad fixesOwn fails in fixes(). A non-string landing time fails the refused run's cutoff comparison.
            for fields, lines in [({"state": "failed", "fixesOwn": ["bad"]}, []),
                                  ({"state": "failed", "fixesOwn": {}}, []),
                                  ({"state": "refused"}, [enc({"step": "landed", "time": 1})])]:
                with self.subTest(fields=fields):
                    snapfix.write(os.path.join(f.cards, "release", "run.json"), enc({**run, **fields}))
                    rw = assemble.relwait(f, issues, {"mode": "pause"}, mock.Mock(cards=lines, ended=""))
                    self.assertEqual(rw, {"issues": [], "cards": [], "version": "1.1.0"})
                    self.assertEqual(cards.nextup(issues, rw)[0]["release"], "1.1.0")

    def test_refused_release_limit_under_pause_and_running(self):
        # Bug it catches (#3992 E1): snapshot rellimit.kind() did not recognize step=release state=refused under pause,
        # so queue.releaseLimit was null and ordinary queued cards lost "waits for release <version>". Also verifies
        # pausefixes parity: running belt stays off, follow-ups/land-branch/held/other-version/landed are excluded, and
        # an active release hold returns NONE.
        with tempfile.TemporaryDirectory() as d:
            f = self._facts(d)
            r = {"kind": "release", "step": "release", "version": "1.64.0", "since": "2026-12-23T06:00:00Z",
                 "ended": "2026-12-23T07:00:00Z", "state": "refused", "restarted": None, "waitStopped": None}
            snapfix.write(os.path.join(f.cards, "release", "run.json"), enc(r))
            fu = [{"name": "conveyor-followup"}]
            iss = [{"number": 5, "body": "ordinary", "authorAssociation": "OWNER", "labels": []},
                   {"number": 20, "body": "Release fix: 1.64.0", "authorAssociation": "OWNER", "labels": [], "state": "CLOSED"},
                   {"number": 21, "body": "Fix.\n\nRelease fix: 1.64.0", "authorAssociation": "OWNER", "labels": [], "state": "OPEN"},
                   {"number": 22, "body": "Fix.\n\nRelease fix: 1.63.0", "authorAssociation": "OWNER", "labels": [], "state": "OPEN"},
                   {"number": 23, "body": "Held.\n\nRelease fix: 1.64.0", "authorAssociation": "OWNER", "labels": [], "state": "OPEN"},
                   {"number": 30, "body": "Follow-up to #20", "authorAssociation": "OWNER", "labels": fu, "state": "OPEN"}]
            ta = [{"id": "c20261223T074500-p-0", "time": "2026-12-23T07:45:00Z", "body": "Release fix: 1.64.0", "held": False},
                  {"id": "c20261223T074501-p-0", "time": "2026-12-23T07:45:01Z", "body": "Release fix: 1.64.0", "label": "Branch: fix", "held": False},
                  {"id": "c20261223T074502-p-0", "time": "2026-12-23T07:45:02Z", "body": "Release fix: 1.64.0", "held": True},
                  {"id": "c20261223T074503-p-0", "time": "2026-12-23T07:45:03Z", "body": "Release fix: 1.63.0", "held": False}]
            snapfix.write(os.path.join(f.st, "testactions", "cards.json"), enc({"cards": ta}))
            lines = [enc({"card": "c0-20", "issue": 20, "step": "landed", "followups": [30]})]
            # Paused: only open unheld kind-release fixes of 1.64.0 (#21 and c20261223T074500-p-0).
            self.assertEqual(rellimit.rellimit(f, iss, {"mode": "pause", "held": [23]}, lines, ""),
                             {"issues": [21], "cards": ["c20261223T074500-p-0"]})
            # Running: refused release sets no limit.
            self.assertIsNone(rellimit.rellimit(f, iss, {"mode": "run", "held": [23]}, lines, ""))
            # Sign-in pause (including empty string, not null): refused release sets no limit (#3992 E3).
            self.assertIsNone(rellimit.rellimit(f, iss, {"mode": "pause", "signin": "build: failed", "held": [23]}, lines, ""))
            self.assertIsNone(rellimit.rellimit(f, iss, {"mode": "pause", "signin": "", "held": [23]}, lines, ""))
            # No open eligible fix (even with landed #20 and open follow-up #30): returns None, not "wait" or follow-up.
            snapfix.write(os.path.join(f.st, "testactions", "cards.json"), enc({"cards": ta[1:]}))
            self.assertIsNone(rellimit.rellimit(f, [x for x in iss if x["number"] != 21], {"mode": "pause", "held": [23]}, lines, ""))
            snapfix.write(os.path.join(f.st, "testactions", "cards.json"), enc({"cards": ta}))
            # Non-release step refused stays off.
            snapfix.write(os.path.join(f.cards, "release", "run.json"), enc({**r, "step": "release-prep"}))
            self.assertIsNone(rellimit.rellimit(f, iss, {"mode": "pause", "held": [23]}, lines, ""))
            # Active release hold returns NONE even when run.json says refused.
            snapfix.write(os.path.join(f.cards, "release", "run.json"), enc(r))
            with mock.patch.object(rellimit, "held", return_value=True):
                snapfix.write(os.path.join(f.st, "release.hold"), "")
                self.assertEqual(rellimit.rellimit(f, iss, {"mode": "pause", "held": [23]}, lines, ""), rellimit.NONE)


class Gh:
    """gh as GitHub would answer the snapshot's asks, each ask kept."""

    def __init__(self, answers):
        self.answers, self.asked = answers, []

    def __call__(self, f, args, timeout=None):
        self.asked.append(args)
        for k, v in self.answers.items():
            if k in " ".join(args):
                if isinstance(v, Exception):
                    raise v
                return v
        raise issues.GhFailed(f"no answer for {args}")


class F:
    """The facts the readers take: the GitHub folder (none) and the clock."""

    def __init__(self, github="", main=""):
        self.github, self.main = github, main

    def path(self, name):
        return os.path.join(os.sep, "nonexistent", name)  # no control record: no hold stamp for readstart() to wait past

    def clock(self):
        return NOW

    def get(self, key):
        return ""


class OpenIssues(unittest.TestCase):
    def test_far_dependencies(self):
        # Each `Depends on:` line naming another repository's issue gets that issue's state; the owner of this
        # repository is asked once however many lines name it, and a failed ask says why in the issue's far.
        body = "Depends on: other/repo#4\nDepends on: repo #5\nDepends on: gone/x#6\nDepends on: kit #7"
        gh = Gh({"repo view": "boss\n", "view 4 --repo other/repo": '{"state":"CLOSED"}', "view 5 --repo boss/repo": '{"state":"OPEN"}',
                 "view 6": issues.GhFailed("Could not resolve\nto a repository"), "view 7 --repo boss/kit": '{"state":"MERGED"}'})
        with mock.patch.object(issues, "gh", gh):
            out = issues.farstates(F(), [{"number": 1, "body": body}, {"number": 2, "body": "none"}])
        self.assertEqual(out, [{"number": 1, "body": body, "far": {
            "gone/x#6": {"open": True, "error": "Could not resolve to a repository"}, "kit #7": {"open": False},
            "other/repo#4": {"open": False}, "repo #5": {"open": True}}}, {"number": 2, "body": "none"}])
        self.assertEqual(sum(1 for a in gh.asked if a[:2] == ["repo", "view"]), 1, gh.asked)

    def test_owner_unread(self):
        # This repository's owner unread: a line naming `repo#n` is open, with why, and no issue view is asked.
        gh = Gh({"repo view": issues.GhFailed("HTTP 502")})
        with mock.patch.object(issues, "gh", gh):
            out = issues.farstates(F(), [{"number": 1, "body": "Depends on: repo #5, kit #6"}])
        self.assertEqual(out[0]["far"]["repo #5"], out[0]["far"]["kit #6"])
        self.assertEqual(out[0]["far"], {"kit #6": out[0]["far"]["repo #5"], "repo #5": {"open": True, "error": "this repository's owner could not be read (gh repo view): HTTP 502"}})
        self.assertEqual(len(gh.asked), 1, gh.asked)

    def test_openissues_with_authors(self):
        # The list grows its limit while it comes back full, then each issue gets who opened it, its editor, umbrella
        # and parts (OPENQ); readAt is the read's start. A GraphQL answer that does not read fails the whole read.
        listed = [{"number": n, "title": f"t{n}", "body": ""} for n in (1, 2)]
        page = {"data": {"repository": {"nameWithOwner": "boss/repo", "issues": {"nodes": [
            {"number": 1, "authorAssociation": "OWNER", "author": {"login": "boss"}, "editor": {"login": "col"},
             "parent": {"number": 9, "repository": {"nameWithOwner": "boss/repo"}},
             "subIssues": {"nodes": [{"number": 3, "state": "OPEN", "repository": {"nameWithOwner": "boss/repo"}},
                                     {"number": 4, "state": "CLOSED", "repository": {"nameWithOwner": "x/y"}}]}},
            {"number": 2, "authorAssociation": "NONE", "author": None, "parent": {"number": 8, "repository": {"nameWithOwner": "x/y"}}}]}}}}
        gh = Gh({"issue list": json.dumps(listed), "graphql --paginate": json.dumps(page)})
        with mock.patch.object(issues, "gh", gh):
            out = issues.openissues(F(), "number,title,body,authorAssociation")
        self.assertEqual(out[0], {"number": 1, "title": "t1", "body": "", "authorAssociation": "OWNER", "author": {"login": "boss"},
                                  "editor": "col", "umbrella": 9, "parts": [{"ref": "#3", "number": 3, "open": True},
                                                                            {"ref": "x/y#4", "number": None, "open": False}],
                                  "readAt": "2026-11-10T12:00:00Z"})
        self.assertEqual(out[1], {"number": 2, "title": "t2", "body": "", "authorAssociation": "NONE", "author": None, "readAt": "2026-11-10T12:00:00Z"})
        self.assertNotIn("authorAssociation", gh.asked[0][-1], "gh issue list cannot give authorAssociation")
        with mock.patch.object(issues, "gh", Gh({"issue list": json.dumps(listed), "graphql --paginate": '{"data": {}}'})):
            self.assertRaises(issues.GhFailed, issues.openissues, F(), "number,authorAssociation")

    def test_openissues_kept(self):
        # With a GitHub folder (`watch`), its copy is read and gh is never asked; an empty or broken copy fails.
        with tempfile.TemporaryDirectory() as d, mock.patch.object(issues, "gh", Gh({})) as gh:
            with open(os.path.join(d, "issues"), "w", encoding="utf-8") as f:
                f.write('[{"number": 1}]')
            self.assertEqual(issues.openissues(F(github=d), "number"), [{"number": 1}])
            for text in ("", "  \n", "[{"):
                with open(os.path.join(d, "issues"), "w", encoding="utf-8") as f:
                    f.write(text)
                self.assertRaises(issues.GhFailed, issues.openissues, F(github=d), "number")
            self.assertEqual(gh.asked, [])


O = {"mode": "", "all": "all", "ctl": {}, "sh": 99, "ow": [], "fu": "follow-up", "prio": ["P0", "P1", "P2"], "area": "area:", "np": [],
     "guarded": [], "nobenefit": "benefit", "built": "built", "now": NOW, "shuts": ["closed by hand", "shut by the owner", "shut by the engine"]}


class PickList(unittest.TestCase):
    def test_filed_clears_issue_wait_and_issue_close_keeps_card_landed(self):
        card = "c20261110T010000-ex-7"
        base = {"card": card, "issue": 7}
        lines = [dict(base, step="picked"), dict(base, step="landed", filing=True)]
        entries = [{"id": "part", "body": "Depends on: #7"},
                   {"id": "review", "body": f"Depends on: {card}"}]
        opts = {**O, "issues": [issue(7)], "entries": entries, "parents": {}, "off": [], "far": {},
                "cap0": 3, "lmax": 100, "release": None}
        priority = {"held": set(), "urgent": [], "repair": None, "building": 0}
        picks = upnext.pickanswer(lines, [], opts, [], priority)
        self.assertIn("part", [x["id"] for x in picks["waiting"]])

        lines.append(dict(base, step="filed", followups=[]))
        lines.extend(dict(base, step=step) for step in ("relnotes", "pushed"))
        picks = upnext.pickanswer(lines, [], opts, [], priority)
        self.assertIn("part", [x["id"] for x in picks["ready"]])

        lines.append(dict(base, step="issue"))
        picks = upnext.pickanswer(lines, [], opts, [], priority)
        self.assertIn("review", [x["id"] for x in picks["ready"]])

    def test_followup_line_first_only(self):
        # A follow-up issue whose text starts `Follow-up to #<n> (Conveyor card ` waits for that card's landing; one
        # whose such line is only further down is a plain follow-up (jq's ^ is the start of the text).
        fu = [{"name": "follow-up"}]
        xs = [{"number": 1, "title": "a", "body": "Follow-up to #9 (Conveyor card c1)", "labels": fu},
              {"number": 2, "title": "b", "body": "Intro\nFollow-up to #9 (Conveyor card c1)", "labels": fu}]
        self.assertEqual([x["number"] for x in upnext.upnext(xs, [], [], O)], [2])

    def test_filed_held(self):
        # Bug it catches (#3196 F3): the snapshot's hold rule left out filedheld, so the Board showed a follow-up filed
        # held (its body's HELDLINE line, lib/paths.sh) as free while the pick (snapshot/upnext/) held it. Held until the
        # owner's release (startSeen); the line without the follow-up label holds nothing. Both are the owner's, so
        # heldnew (an outside author's issue) holds neither.
        body = "Split it\n\nFiled held: it names the path conveyor/lib/. It starts once the owner releases it."
        xs = [{"number": 1, "title": "a", "body": body, "labels": [{"name": "follow-up"}], "authorAssociation": "OWNER"},
              {"number": 2, "title": "b", "body": body, "labels": [], "authorAssociation": "OWNER"}]
        self.assertEqual([[x["number"], x["hold"]] for x in upnext.upnext(xs, [], [], O)], [[1, True], [2, False]])
        got = upnext.upnext(xs, [], [], {**O, "ctl": {"startSeen": [1]}})
        self.assertEqual([[x["number"], x["hold"]] for x in got], [[1, False], [2, False]])

    def test_filed_held_quoted(self):
        # Bug it catches (self-heals list hf5a089b89a28): filedheld read the HELDLINE line anywhere in the body, so an
        # owner's follow-up that quotes it in a fenced example was held as filed held. askfiled() writes it as the
        # body's last line: only there (white space after it allowed) does it hold.
        line = "Filed held: it names the path conveyor/lib/. It starts once the owner releases it."
        fu = [{"name": "follow-up"}]
        xs = [{"number": 1, "title": "a", "body": f"Example:\n```\n{line}\n```\nDone.", "labels": fu, "authorAssociation": "OWNER"},
              {"number": 2, "title": "b", "body": f"Split it\n\n{line}\r\n", "labels": fu, "authorAssociation": "OWNER"}]
        self.assertEqual([[x["number"], x["hold"]] for x in upnext.upnext(xs, [], [], O)], [[1, False], [2, True]])

    def test_card_project(self):
        # The Board showed a wait on an id with no project, which control rejects.
        bad = "Depends on: c20261130T124128--0"
        good = "c20261130T124128-x-0"
        row, = upnext.upnext([{"number": 1, "title": "a", "body": f"{bad}\nDepends on: {good}", "labels": []}], [], [], O)
        self.assertEqual(row["waits"], [good])
        self.assertIn(bad, row["rule"])

    def test_card_wait(self):
        # Bug it catches (#2621), as snapshot/upnext/: an issue whose `Depends on:` line names a card given back by retry (its
        # picked line among the retried ones) read as done or as a bad line; it waits on that card, with no rule, until a
        # later card picked with the same entry lands. A card shut by hand is not done; one with no lines waits.
        a, a2, s = "c20261101T000000-ex-0", "c20261101T000003-ex-0", "c20261101T000004-ex-0"
        xs = [{"number": 1, "title": "a", "body": f"Depends on: {a}", "labels": []},
              {"number": 2, "title": "b", "body": f"Depends on: {s}\nDepends on: c20261101T000005-ex-0", "labels": []}]
        back = [{"card": a, "issue": 0, "step": "picked", "entry": a}]
        shut = [{"card": s, "issue": 0, "step": "closed", "reason": "shut by the owner"}]
        got = upnext.upnext(xs, shut, back, O)
        self.assertEqual([[x["number"], x["waits"], x["rule"]] for x in got],
                         [[1, [a], None], [2, [s, "c20261101T000005-ex-0"], None]])
        done = shut + [{"card": a2, "issue": 0, "step": "picked", "entry": a}, {"card": a2, "issue": 0, "step": "landed"}]
        self.assertEqual([x["waits"] for x in upnext.upnext(xs, done, back, O)], [[], [s, "c20261101T000005-ex-0"]])

    def test_ownlines_fence_kind(self):
        # Bug it catches (self-heals list hdc0a3095dccb, its review E1): ownlines (snapshot/upnext/, the snapshot's twin of
        # snapshot/upnext/) and bodylines (BODYLINES, lib/splithelpers.sh) read fences with a parser of their own, so a ~~~ line inside a
        # ``` block ended it, and a fence after a list marker (`- ~~~`) opened none: the slice note in that block was
        # read as the issue's own. Both now read the one fence reader (pylib/fences.py), the shell through ownbodied().
        # A body that reader refuses (HTML) is read whole; a body with no slice note has no lines read; an empty or
        # missing body has none. All go through one ownbodied() call: one shell start for the file's jq side.
        # Bug it catches too (self-heals list had4e8cd8bea6): a note pasted as indented code (four spaces, or a tab, after
        # a blank line), which GitHub shows as code, was read as the issue's own, and the pick held the issue as a slice.
        note = "Follow-up of #2: slice 1 of 2. Conveyor card c1 split #2."
        bodies = ["a\n```\n~~~\n" + note + "\n```\nb", "a\n~~~~\n~~~\n```\n" + note + "\n~~~~\nb",
                  "a\n````\n```\n" + note + "\n````\nb", "a\n```x\n" + note + "\n``` x\n```\nb",
                  "a\n```js`x\n" + note, "a\n> " + note + "\nb", "a\n- ~~~\n  " + note + "\n  ~~~\nb",
                  "a\n<!-- x -->\n> q\n" + note + "\r\n", "a\n\n    " + note + "\n\t" + note + "\nb", "a\nb", "", None,
                  "- Work for this slice:\n\n    " + note, "a\n## Pasted\n    " + note + "\nb",
                  "<!-- template -->\n\n    " + note, "Work for this slice includes <<EOF\n    " + note,
                  "<!-- template -->\n\n## Pasted\n    " + note, "<!-- template -->\n\n- Work for this slice:\n\n    " + note,
                  "<details>\n    " + note + "\n\n    x", "Work for this slice includes <<EOF\n    More work follows.\n    " + note,
                  "- ## Pasted\n      " + note, "- Work for this slice:\n\n  \t " + note]
        # Bug they catch (the review of the indented-code fix): a reader of its own, which knew no list items and no
        # headings, dropped the note indented after a blank line in a list item (GitHub shows it as the item's text)
        # and kept the note pasted as code right after a heading. Then a body the fence reader refuses (HTML) was read
        # whole, so a note pasted as code after it was the issue's; and a `<<EOF` line ended the paragraph, so the note
        # indented under it was dropped.
        # Bugs they catch (the review of that fix): a body the fence reader refuses was read by a copy of the old reader,
        # which knew no headings and no list items, so after `<!-- template -->` a note pasted as code under a heading was
        # kept and one in a list item dropped (now the loose read: the HTML block ends at its end mark or a blank line,
        # and a `<details>` block's lines are its text, not code); the second indented line under `<<EOF` was read as
        # code; a heading after a list marker (`- ## Pasted`) did not end the paragraph, so code under it was kept; and
        # a tab across a list item's indent was counted again from column 0, so a note three columns in was dropped.
        want = [["a", "b"], ["a", "b"], ["a", "b"], ["a", "b"], ["a", "```js`x", note], ["a", "b"], ["a", "b"],
                ["a", "<!-- x -->", note], ["a", "", "b"], [], [], [],
                ["- Work for this slice:", "", "    " + note], ["a", "## Pasted", "b"],
                ["<!-- template -->"], ["Work for this slice includes <<EOF", "    " + note],
                ["<!-- template -->", "", "## Pasted"], ["<!-- template -->", "", "- Work for this slice:", "", "    " + note],
                ["<details>", "    " + note], ["Work for this slice includes <<EOF", "    More work follows.", "    " + note],
                ["- ## Pasted"], ["- Work for this slice:", "", "  \t " + note]]
        self.assertEqual([upnext.ownlines(b) for b in bodies], want)
        prog = '. conveyor/lib/splithelpers.sh && ownbodied "$1" | jq -c "$BODYLINES map(bodylines)"'
        r = subprocess.run(["bash", "-c", prog, "_", json.dumps([{"number": i + 1, "body": b} for i, b in enumerate(bodies)])],
                           cwd=os.path.dirname(CONVEYOR), capture_output=True, check=False)
        self.assertEqual((r.returncode, json.loads(r.stdout or "null")), (0, want), r.stderr.decode()[:600])
        # A reader that did not go through ownbodied() stops rather than read the note as the issue's own.
        with self.assertRaises(AssertionError):
            jq(quoted("lib/splithelpers.sh", "BODYLINES") + " map(bodylines)", [{"number": 1, "body": bodies[0]}])

    def test_split_hold_note(self):
        # Bugs it catches, as t_picksplitnote, through the snapshot's split hold (splitwait): a slice whose note is
        # indented in a list item (#7) or under a `<<EOF` line (#9) lost its hold, though GitHub shows the note as text;
        # an issue that pasted the note as code after a heading (#8) or after HTML the fence reader refuses (#10) was held.
        n = "Follow-up of #2: slice 1 of 2. Conveyor card c1 split #2."
        bodies = {2: "", 5: "Work for this slice:\n    " + n, 6: "Pasted:\n\n    " + n, 7: "- Work for this slice:\n\n    " + n,
                  8: "## Pasted\n    " + n, 9: "Work for this slice includes <<EOF\n    " + n, 10: "<!-- template -->\n\n    " + n}
        xs = [{"number": k, "title": "t", "body": b, "labels": []} for k, b in bodies.items()]
        cards = [{"card": "c1", "issue": 2, "step": "start", "of": "file", "time": "2026-11-01T00:00:00Z", "result": "ok"}]
        held = "the split of #2, whose slices are being filed now"
        self.assertEqual([[x["number"], x["rule"]] for x in upnext.upnext(xs, cards, [], O) if x["number"] > 2],
                         [[5, held], [6, None], [7, held], [8, None], [9, held], [10, None]])

    def test_card_wait_offmain(self):
        # Bug it catches, as t_pwissueoffmain: a landed line whose commit main does not hold (off, offlanded()) read as
        # done, so an issue that depends on that card went ahead while the Board's split cards showed it waiting. Another
        # landed commit off main (h2) changes nothing; with off empty (main holds it) the wait ends.
        a, a2, h = "c20261101T000000-ex-0", "c20261101T000003-ex-0", "a" * 40
        xs = [{"number": 1, "title": "a", "body": f"Depends on: {a}", "labels": []}]
        back = [{"card": a, "issue": 0, "step": "picked", "entry": a}]
        done = [{"card": a2, "issue": 0, "step": "picked", "entry": a}, {"card": a2, "issue": 0, "step": "landed", "sha": h}]
        self.assertEqual([x["waits"] for x in upnext.upnext(xs, done, back, {**O, "off": [h, "b" * 40]})], [[a]])
        self.assertEqual([x["waits"] for x in upnext.upnext(xs, done, back, {**O, "off": ["b" * 40]})], [[]])
        self.assertEqual([x["waits"] for x in upnext.upnext(xs, done, back, {**O, "off": []})], [[]])

    def test_soff_reads_the_ended_list(self):
        # Bug it catches (self-heals list): soff, the landed commits of issue 0 main lacks, came from the live rows
        # alone, while testpick() reads the ended list too (offlanded() of the records and endedrecs). A split part
        # archived with its commit off main read as landed, and the queue named the part that depends on it ready.
        with tempfile.TemporaryDirectory() as d:
            def g(*a):
                return subprocess.run(["git", "-C", d, "-c", "user.name=t", "-c", "user.email=t@example.com", *a],
                                      capture_output=True, text=True, check=True).stdout.strip()
            g("init", "-q", "-b", "main")
            g("commit", "-q", "--allow-empty", "-m", "base")
            g("checkout", "-q", "-b", "side")
            g("commit", "-q", "--allow-empty", "-m", "part A")
            off = g("rev-parse", "HEAD")
            f = mock.Mock(main=d, o={"branch": "main"})
            ended = [{"card": "c20261101T000000-ex-0", "issue": 0, "step": "landed", "sha": off},
                     {"card": "c20261101T000001-ex-4", "issue": 4, "step": "landed", "sha": off}]
            self.assertEqual(parts.onmain(f, [], ended), ([], [off]))
            self.assertEqual(parts.onmain(f, [], []), ([], []))

    def test_issue_card_wait(self):
        # Bug it catches (#2621, review E1 and E2), as t_pwissuecard: a card of a GitHub issue has no entry, so one given
        # back (x, of #3) stayed a wait after the next card of #3 (y) landed; a split card (s, of #4) read as done by its
        # closed line while #4's slices were open. Each is done once a later card of its issue is, or its issue closes.
        x, y, s = "c20261101T000002-ex-3", "c20261101T000005-ex-3", "c20261101T000004-ex-4"
        xs = [{"number": n, "title": "t", "body": b, "labels": []} for n, b in ((3, ""), (4, ""), (9, f"Depends on: {x}"), (11, f"Depends on: {s}"))]
        back = [{"card": x, "issue": 3, "step": "picked"}]
        split = [{"card": s, "issue": 4, "step": "picked"}, {"card": s, "issue": 4, "step": "split", "result": "split"},
                 {"card": s, "issue": 4, "step": "closed", "reason": "split into #20, #21", "followups": [20, 21]}]
        waits = lambda iss, cards: [[z["number"], z["waits"]] for z in upnext.upnext(iss, cards, back, O) if z["number"] > 8]
        self.assertEqual(waits(xs, split), [[9, [x]], [11, [s]]])
        landed = split + [{"card": y, "issue": 3, "step": "picked"}, {"card": y, "issue": 3, "step": "landed"}]
        self.assertEqual(waits(xs, landed), [[9, []], [11, [s]]])
        self.assertEqual(waits([z for z in xs if z["number"] != 4], landed), [[9, []], [11, []]])


SCHEMA = {"type": "object", "required": ["a"], "additionalProperties": False, "properties": {
        "a": {"type": "integer", "minimum": 1}, "s": {"type": "string", "pattern": "^x", "minLength": 2},
        "l": {"type": "array", "items": {"type": "string", "enum": ["p", "q"]}, "maxItems": 1, "minItems": 1},
        "m": {"type": "object", "additionalProperties": {"type": "boolean"}},
        "plugin": {"type": "object"}, "lint": {"type": "object"}, "judge": {"type": "object"},
        "pick": {"type": "object", "properties": {"builder": {"type": "object", "additionalProperties": {"type": "object", "properties": {
            "min": {"enum": ["low", "medium", "high"]}, "max": {"enum": ["low", "medium", "high"]}}}}}}}}


class Pack(unittest.TestCase):
    def test_unknown_field_keeps_settings_and_reports_engine(self):
        with tempfile.TemporaryDirectory() as d:
            f = facts.Facts.for_project(d, d, "project")
            os.mkdir(os.path.dirname(f.pack))
            with open(os.path.join(CONVEYOR, "lib", "test-pack.json"), encoding="utf-8") as src:
                pack = json.load(src)
            pack["review"] = {"minReviews": 1, "future": True}
            pack["plugin"] = {"commit": "a" * 40}
            with open(f.pack, "w", encoding="utf-8") as out:
                json.dump(pack, out)
            snap = {"needsYou": {"engine": parts.engrefused(f)}}
            notice = panels._needs_extras([{"repo": f.repo, "snap": snap}])[1][0]
            self.assertTrue(notice["packNotice"])
            self.assertIn(".review.future", notice["reason"])
            self.assertIn(pack["plugin"]["commit"], notice["reason"])
            self.assertEqual(f.get("review"), {"minReviews": 1})
            # Health used the strict check and marked a serving engine as too old.
            service = "b" * 40
            f.o.update(versions=d, own=pack["plugin"]["commit"])
            os.mkdir(os.path.join(d, service))
            os.symlink(CONVEYOR, os.path.join(d, service, "conveyor"))
            with mock.patch.object(healthin, "machinecommit", return_value=service):
                self.assertIsNone(healthin.machinerefuses(f))
                pack["review"] = {"minReviews": False}
                with open(f.pack, "w", encoding="utf-8") as out:
                    json.dump(pack, out)
                self.assertIn(".review.minReviews", healthin.machinerefuses(f)["refused"])

    def test_empty_product_paths_require_no_tests(self):
        with open(os.path.join(CONVEYOR, "schema", "pack.schema.json"), encoding="utf-8") as f:
            schema = json.load(f)
        with open(os.path.join(CONVEYOR, "lib", "test-pack.json"), encoding="utf-8") as f:
            pack = json.load(f)
        pack["productPaths"] = []
        self.assertIn(".productPaths: fewer than 1 items", facts.packcheck(pack, schema))
        pack["test"]["command"] = ""
        self.assertEqual(facts.packcheck(pack, schema), [])

    def test_packcheck(self):
        # Each mismatch of the pack against the schema, as jq/packcheck.jq words it: a pack read with one is
        # refused, so a wrong word or a missed check changes what a project may run.
        v = {"a": 0.5, "s": "y", "l": ["p", "z"], "m": {"k": 1}, "x": 1, "judge": {}, "plugin": {"commit": "c", "follow": "main"},
             "lint": {"commands": [{"run": "a", "size": 1}, {}]}, "pick": {"builder": {"opus": {"min": "high", "max": "low"}}}}
        self.assertEqual(facts.packcheck(v, SCHEMA), [
            ".a: number, not integer", ".s: shorter than 2", ".s: \"y\" does not match ^x", ".l: more than 1 items", '.l[1]: "z" is not one of ["p","q"]',
            ".m.k: number, not boolean", ".x: not a field of the schema", (".plugin: both commit and follow are set: set one, commit (a full commit id: "
            "the project runs that commit) or follow: \"releases\" (the project runs the plugin's newest release) or \"main\" (the plugin's main as it moves)"),
            ".lint.commands[0]: both run and size are set: set one", ".lint.commands[1]: neither run nor size is set: set one",
            ".pick.builder.opus: min high comes after max low (the efforts in order: low, medium, high)"])
        self.assertEqual(facts.packcheck({"s": "xy"}, SCHEMA), [".a: missing (required)"])
        self.assertEqual(facts.packcheck([], SCHEMA), [": array, not object"])
        self.assertEqual(facts.packcheck({}, {"type": "object", "if": {}, "then": {"else": {}}}),
                         [": the schema uses else, which pack.sh does not check"])
        self.assertRaises(facts.PackError, facts.packcheck, {"s": "x"}, {"properties": {"s": {"pattern": "("}}})

    def test_packcheck_gone(self):
        # landBatch, which no Conveyor reads now, is taken at the top as pack.sh takes it (PACKGONE). Bug: the Board
        # calls a pack that still holds it invalid while the engine runs it; or a landBatch under another field passes.
        self.assertEqual(facts.packcheck({"a": 1, "landBatch": 8}, SCHEMA), [])
        self.assertEqual(facts.packcheck({"a": 1, "m": {"landBatch": 8}}, SCHEMA), [".m.landBatch: number, not boolean"])

    def test_packgone_refuses_what_it_does_not_know(self):
        # The list is read from lib/pack.sh's PACKGONE line (packgone()). Bug it catches: a line of another shape read
        # as some list, so the Board's check and the engine's take different fields.
        with tempfile.TemporaryDirectory() as d:
            for text, said in (("X=1\n", "set 0 times"), ("PACKGONE='[\"a\"]'\nPACKGONE='[]'\n", "set 2 times, not once (lines [1, 2])"),
                               ("A=1\nPACKGONE=[\"a\"]\n", "pack.sh:2: PACKGONE=[\"a\"] is not"), ("PACKGONE='[1]'\n", "pack.sh:1:")):
                p = os.path.join(d, "pack.sh")
                with open(p, "w", encoding="utf-8") as f:
                    f.write(text)
                with self.subTest(text=text), self.assertRaises(facts.PackError) as e:
                    facts.packgone.__wrapped__(p)
                self.assertIn(said, str(e.exception))

    def test_packcheck_reviews(self):
        # A maximum, and review.minReviews over review.maxReviews (each its default when left out), as jq/packcheck.jq
        # words them. Bugs: the schema's maximum is refused as a keyword pack.sh does not check, so no snapshot
        # reads the pack; or a pack with a review limit over 50, or a least over a most, is read as passing.
        n = {"type": "integer", "minimum": 1, "maximum": 50}
        s = {"type": "object", "properties": {"review": {"type": "object", "properties": {
            "maxReviews": dict(n, default=3), "minReviews": dict(n, default=1)}}}}
        self.assertEqual(facts.packcheck({"review": {"maxReviews": 51, "minReviews": 51}}, s),
                         [".review.maxReviews: 51 is above 50", ".review.minReviews: 51 is above 50"])
        self.assertEqual(facts.packcheck({"review": {"minReviews": 4}}, s), [".review.minReviews: 4 is more than review.maxReviews 3"])
        self.assertEqual(facts.packcheck({"review": {"minReviews": 3, "maxReviews": 2}}, s), [".review.minReviews: 3 is more than review.maxReviews 2"])
        self.assertEqual(facts.packcheck({"review": {"minReviews": 50, "maxReviews": 50}}, s), [])
        self.assertEqual(facts.packcheck({}, s), [])

    def test_packcheck_tracker_secrets(self):
        # Bug it catches: Python facts.packcheck() drifting from packcheck.jq and reporting a generic unknown-field
        # error (or passing) for secret keys under tracker instead of the tracker.authRef message.
        schema = {"type": "object", "properties": {"tracker": {"type": "object", "additionalProperties": False,
                                                               "properties": {"type": {"type": "string"}}}}}
        for key in ("token", "apiKey", "pat", "password"):
            with self.subTest(key=key):
                errs = facts.packcheck({"tracker": {"type": "github", key: "redacted"}}, schema)
                self.assertEqual(errs, [f".tracker.{key}: {facts.TRACKER_SECRETS[f'.tracker.{key}']}"])

    def test_packcheck_shots_before(self):
        # Bug it catches: review.screenshots {before: true} with no command passed the check, and the Before capture
        # then ran nothing and said nothing. With a command, or before false, it passes.
        s = {"type": "object", "properties": {"review": {"type": "object", "properties": {"screenshots": {
            "type": ["string", "object"], "properties": {"dir": {"type": "string"}, "command": {"type": "string"},
                                                       "before": {"type": "boolean"}}}}}}}
        self.assertEqual(facts.packcheck({"review": {"screenshots": {"dir": "shots", "before": True}}}, s), [(
            ".review.screenshots: before is true but no command is set: set command, which writes main's screenshots "
            "into dir, or set before to false")])
        self.assertEqual(facts.packcheck({"review": {"screenshots": {"dir": "shots", "before": True, "command": "x"}}}, s), [])
        self.assertEqual(facts.packcheck({"review": {"screenshots": {"dir": "shots", "before": False}}}, s), [])


class Report(unittest.TestCase):
    def test_reportguess(self):
        # The report a test command gives (path and format), or how to ask its runner for one (args or env): the plan
        # of Record test times shows it, and a wrong one asks the owner to change a command that already reports.
        cases = {
            "pytest -q": {"runner": "pytest", "format": "junit", "env": {"PYTEST_ADDOPTS": "--junitxml=<file>"}},
            "pytest --junitxml=out/r.xml": {"runner": "pytest", "format": "junit", "path": "out/r.xml"},
            "pytest --junitxml=$OUT": {"runner": "pytest", "option": "--junitxml=<file>"},
            "go test -json ./...": {"runner": "go test", "format": "go-json"},
            "go test ./...": {"runner": "go test", "format": "go-text", "env": {"GOFLAGS": "-v"}},
            "cargo test": {"runner": "cargo test", "format": "cargo"},
            "mocha --reporter xunit --reporter-option output=x.xml": {"runner": "mocha", "format": "junit", "path": "x.xml"},
            "mocha": {"runner": "mocha", "format": "mocha-times", "env": {"NODE_OPTIONS": "--require <mochatimes>", "CONVEYOR_MOCHA_REPORT": "<file>"}},
            "node --test --test-reporter=junit --test-reporter-destination=out.xml t/": {"runner": "node --test", "format": "junit", "path": "out.xml"},
            "rspec": {"runner": "rspec", "format": "rspec-json", "env": {"SPEC_OPTS": "--format progress --format json --out <file>"}},
            "rspec -f json -o ./r.json": {"runner": "rspec", "format": "rspec-json", "path": "r.json"},
            "vitest run --reporter=junit --outputFile=j.xml": {"runner": "vitest", "format": "junit", "path": "j.xml"},
            "npm test": {"runner": "jest", "format": "jest-json", "path": "r.json"},
            "npm run unit": {"runner": "vitest", "format": "jest-json", "args": "-- --reporter=default --reporter=json --outputFile.json=<file>"},
            "npm run nope": None, "make test": None,
        }
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "package.json"), "w", encoding="utf-8") as f:
                json.dump({"scripts": {"test": "jest --json --outputFile=./r.json", "unit": "vitest run"}}, f)
            for cmd, want in cases.items():
                self.assertEqual(timesplan.reportguess(F(main=d), cmd), want, cmd)


class Live(unittest.TestCase):
    def test_withlive(self):
        # A running card gets its live part from its live record only while its last line starts that step (or it
        # waits for its CLI); a proof run only between steps; the card it gave way to by name; retried rows marked.
        rows = [{"card": "a", "result": "", "title": "A", "x": {"log": [{"step": "start", "of": "build"}]}},
                {"card": "b", "result": "", "title": "B", "x": {"log": [{"step": "build"}]}},
                {"card": "c", "result": "landed", "title": "C", "x": {"log": [{"step": "start", "of": "review"}]}}]
        old = [{"card": "o", "name": "Main is red (abc)", "x": {}}]
        live = {"a": {"step": "build", "at": "t", "turns": 2, "zero": True, "model": "m", "effort": "", "stalled": "s", "stats": {"byModel": {"m": 1}}, "x": 9},
                "b": {"step": "fix", "cli": "codex"}, "c": {"step": "review"}}
        out = rowsio.withlive(rows, old, ["m"], live, {"b": {"at": "p", "files": 1, "x": 2}}, {"a": {"to": 0, "toCard": "o", "fixing": True}},
                              {"b": True}, {"c": "Red title"})
        a, b, c, o = out
        self.assertEqual(a["live"], {**{k: None for k in rowsio.LIVEKEYS}, "step": "build", "at": "t", "turns": 2, "zero": True, "model": "m",
                                     "stalled": "s", "stats": {"byModel": {"m": 1}}})
        self.assertEqual([a["gaveWay"], a["gaveWayFixing"], b["offCap"], c["title"]], ["Main is red (abc)", True, True, "Red title"])
        self.assertEqual(b["live"]["cli"], "codex")
        self.assertEqual(b["proof"], {"at": "p", "files": 1, "tests": None, "list": None, "action": None})
        self.assertNotIn("live", c)
        self.assertEqual([o["x"], o["models"]], [{"retried": True}, ["m"]])


class CallerPath(unittest.TestCase):
    def test_claude_probe_uses_control_account_and_bounds_the_wait(self):
        """A daemon login must not replace the seat's account or leave the Board waiting on a hung CLI."""
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, {"CLAUDE_CONFIG_DIR": d}):
            args = snapfix.snapargs(d, d, {"fd": 7, "tam": 1, "tdx": 1, "tdl": 1})
            f = facts.Facts(d, facts.parse(args))
            snapfix.write(f.host, '{"accounts":[{"name":"work","configDir":"work"}]}')
            timeout = hostcli.subprocess.TimeoutExpired("claude", 20)
            with mock.patch.object(hostcli.subprocess, "run", side_effect=timeout) as run, self.assertRaisesRegex(ValueError, "timed out"):
                hostcli.climodels(f, "claude", "work")
            self.assertEqual(run.call_args.kwargs["env"]["CLAUDE_CONFIG_DIR"], os.path.join(d, "work"))
            self.assertEqual(run.call_args.kwargs["timeout"], 20)
            self.assertFalse(os.path.exists(run.call_args.kwargs["cwd"]))

    def test_clis_on_callers_path(self):
        """Bug: the daemon's build (conveyor.sh snapshot through the state daemon) looked for and ran the CLIs on the
        daemon's own PATH, so a CLI the caller took off PATH was still offered, and one it put on was not (clis.test.sh
        clislist, clisseat). The caller's PATH comes as the fact path: the build looks a CLI up there and runs it from
        there; with the fact left out, the build's own PATH."""
        with tempfile.TemporaryDirectory() as d:
            for who in ("daemon", "caller", "other"):
                os.mkdir(os.path.join(d, who))
            for who, model in (("daemon", "dmn/m-1"), ("caller", "clr/m-1")):
                snapfix.write(os.path.join(d, who, "opencode"), f"#!/bin/sh\necho {model}\n")
                os.chmod(os.path.join(d, who, "opencode"), 0o755)
            base = [a if a != "clinames=" else "clinames=opencode"
                    for a in snapfix.snapargs("/nonexistent/main", d, {"fd": 7, "tam": 1, "tdx": 1, "tdl": 1})]
            two = f"{d}/other:{d}/caller"
            with mock.patch.dict(os.environ, {"PATH": f"{d}/daemon:{os.environ.get('PATH', '')}"}):
                for path, installed, models in (([f"path={two}"], ["opencode"], ["clr/m-1"]),
                                                (["path="], [], None),
                                                ([f"path={d}/other"], [], None),
                                                ([], ["opencode"], ["dmn/m-1"])):
                    f = facts.Facts(d, facts.parse(base + path))
                    self.assertEqual(hostcli.Host(f, None).installed(), installed, path)
                    if models:
                        self.assertEqual(hostcli.climodels(f, "opencode"), models, path)


class Routes(unittest.TestCase):
    def test_guard_outage_does_not_hide_a_hold_or_pause_after_reset(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(hostcli.time, "time", return_value=NOW), \
                mock.patch.dict(os.environ, XDG_CACHE_HOME=d), mock.patch.object(hostcli, "subaccts") as seats:
            f = mock.Mock(st=d, home=d, code=CONVEYOR, github=d, o={})
            f.tun.return_value = 600
            c = {"guard": 80}
            h = hostcli.Host(f, c)
            usage = healthin.dashboard(f)
            folder = os.path.join(d, "conveyor", "accounts")
            os.makedirs(folder)
            cache, _ = usage.account_cache(folder, hostcli.acctdir(f, ""))
            script = snapfix.shfn("state", "lib/control.sh") + """
packget() { return 1; }
machinedaywhy() { return 1; }
for pct in '' '' 80 80 '' ''; do state "$1" "$pct" ''; done"""
            rc, out, err = snapfix.bash(script, "bash", enc(c))
            self.assertEqual(rc, 0, err)
            states = []
            for want, age, reset in [("never-read", None, None), ("backoff", None, None), ("fresh", 0, 60),
                                     ("stale-held", 601, 60), ("reset-pending", 601, 0), ("no-subscription", 0, 60)]:
                seats.return_value = [] if want == "no-subscription" else [("build", "")]
                if age is not None and reset is not None:
                    hostcli.records.append(d, "limit", enc({"time": hostcli.todate(NOW - age), "pct": 80,
                        "resetsAt": hostcli.todate(NOW + reset), "fiveHourPct": 0}))
                until = NOW + 60 if want in ("backoff", "stale-held") else NOW
                snapfix.write(cache, enc({"error": usage.RATE_LIMITED, "next": until}))
                rd = hostcli.guardread(h, ask=True) or {}
                with self.subTest(state=want):
                    self.assertEqual(rd.get("state"), want)
                    self.assertEqual(rd.get("fiveHourAvailable", False), want in ("fresh", "stale-held"))
                states.append(healthin.statenow(f, c, rd.get("pct"), None, lambda: None, lambda: None))
            self.assertEqual(states, out.splitlines())

    def test_routesnow(self):
        # The Claude routes: with no proxy set, the subscription serves both seats; with one, each seat's role.
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(st=d)
            with open(os.path.join(d, "routes.json"), "w", encoding="utf-8") as fh:
                json.dump({"subscription": {"state": "ok"}, "proxy": {"state": "up"}}, fh)
            with mock.patch.object(hostcli, "proxyset", return_value=None):
                self.assertEqual(hostcli.routesnow(f), {"subscription": {"state": "ok", "roles": ["builder", "reviewer"]}, "proxy": {"state": "not set"}})
            with mock.patch.object(hostcli, "proxyset", return_value={"baseUrl": "http://p", "roles": {"reviewer": "fallback"}}):
                self.assertEqual(hostcli.routesnow(f), {"subscription": {"state": "ok", "roles": ["reviewer"]}, "proxy": {
                    "state": "up", "baseUrl": "http://p", "roles": {"builder": "proxy", "reviewer": "fallback"}, "route": "fallback"}})
            with mock.patch.object(hostcli, "proxyset", return_value={"baseUrl": "http://p"}):
                self.assertEqual(hostcli.routesnow(f)["subscription"], {"state": "not used", "roles": []})

    def test_proxy_only_cannot_pause_on_cached_subscription_usage(self):
        with tempfile.TemporaryDirectory() as d, mock.patch.object(hostcli.time, "time", return_value=NOW):
            f = mock.Mock(st=d, home=d, host=os.path.join(d, "host.json"), github=d, efforts=["medium"])
            f.text.return_value = enc({"baseUrl": "https://example.com"})
            f.tun.return_value = 600
            c = {"guard": 80}
            h = hostcli.Host(f, c)
            h.catalog = enc({"claude": ["claude-a"]})
            hostcli.records.append(d, "limit", enc({"time": hostcli.todate(NOW), "pct": 90}))
            self.assertEqual(hostcli.lastread(f, "")["pct"], 90)
            with self.subTest("subscription seats"):
                self.assertEqual(hostcli.subaccts(h), [])
            with self.subTest("Board accounts"):
                self.assertEqual(hostcli.guardaccts(h), [])
            guard = hostcli.guardread(h, ask=True)
            self.assertEqual(healthin.statenow(f, c, (guard or {}).get("pct"), None, lambda: None, lambda: None), "running")

    def test_guard_keeps_subscription_and_fallback_seats_but_excludes_judge_only(self):
        with tempfile.TemporaryDirectory() as d:
            f = mock.Mock(st=d, host=os.path.join(d, "host.json"), efforts=["medium"])
            c = {"account": "a", "reviewAccount": "b", "reviewer": {"model": "claude-a"}}
            h = hostcli.Host(f, c)
            h.catalog = enc({"claude": ["claude-a"], "codex": ["gpt-x"]})
            for role, route, want in (("reviewer", "subscription", ("review", "b")), ("builder", "fallback", ("build", "a"))):
                f.text.return_value = enc({"baseUrl": "https://example.com", "roles": {role: route}})
                self.assertEqual(hostcli.subaccts(h), [want], route)

            f.text.return_value = ""
            other = {"model": "gpt-x", "cli": "codex"}
            for seat in ("fix", "testFix", "judge"):
                host = hostcli.Host(f, {**c, "model": other, "reviewer": other, seat: {"model": "claude-a"}})
                host.catalog = h.catalog
                self.assertEqual(hostcli.seat(host, seat)["agent"], "claude")
                self.assertEqual(hostcli.subaccts(host), [] if seat == "judge" else [("fix", "a")], seat)


class Presets(unittest.TestCase):
    def test_presetlist_asks_top_once(self):
        # A refusal with code 3 (the presets' top is needed) reads the list once more with the newest top; a second
        # such refusal, or any other, gives no list. Bug caught: the newest issue looked up again before a retry (each
        # lookup is a gh call), or a read with no top or a third read.
        ctl = importlib.import_module("pylib.control")
        f = mock.Mock(o={"presets0": "p0"}, clinames="", clibin={}, nowmax=1, lanesmax=1, lanekinds=[], cardidre="x", efforts=[], now="1",
                      st="/nonexistent", code=CONVEYOR)
        f.path.return_value = "/nonexistent/control.json"
        seen = []

        def opts(words, needed):
            seen.append([w for w in words if w.startswith("top=")])
            return {}
        for runs, want, reads in (([ctl.Refused("top", 3), '{"presets": []}'], {"presets": []}, [[], ["top=v9"]]),
                                  ([ctl.Refused("top", 3)] * 2, None, [[], ["top=v9"]]), ([ctl.Refused("no", 2)], None, [[]])):
            seen.clear()
            with mock.patch.object(ctl, "options", opts), mock.patch.object(ctl.core, "defaults", return_value={}), \
                    mock.patch.object(parts.presetmod, "run", side_effect=runs), mock.patch.object(parts, "newest", return_value="v9") as nw:
                self.assertEqual(parts.presetlist(f), want, runs)
            self.assertEqual(seen, reads, runs)
            self.assertEqual(nw.call_count, len(reads) - 1, runs)


if __name__ == "__main__":
    unittest.main()
