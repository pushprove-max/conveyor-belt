# SPDX-License-Identifier: Apache-2.0
"""The Foreman's ported scripts stay at their paths as wrappers that exec their module (issue 2681): each wrapper,
copied as it is into a tree of its own where its module is a stand-in that prints what it was given, passes an argument
with spaces and quotes, its stdin, its stderr and the module's exit code through unchanged, and runs the module of its
own name. Bug it catches: a wrapper that splits or drops an argument ("$*", $@ unquoted), reads stdin itself, ends
with the shell's status in place of the module's, or runs another script's module; one that runs the module with no
exec (a bash left waiting on it, which a kill of the watcher's pid does not stop); and one that runs it with -m, which
puts the caller's folder first on the path, so a pylib/ there runs in place of the engine's (lib/records.sh PYMOD).
A process a wrapper: the wrapper's exec is the behaviour under test, which no call in this process can show.
Run by conveyor/unit/unit.sh when a wrapper or the PYMOD launcher they read (lib/records.sh, copied below) changes:
PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/lib/records.sh
# unit: conveyor/foreman/watch-alerts.sh
# unit: conveyor/foreman/flaky-fresh.sh
# unit: conveyor/foreman/watch-idle.sh
# unit: conveyor/foreman/idle-fresh.sh
# unit: conveyor/foreman/watch-limit.sh
# unit: conveyor/foreman/note.sh
# unit: conveyor/foreman/tell.sh
# unit: conveyor/foreman/stop.sh
# unit: conveyor/foreman/filing-cause.sh
# unit: conveyor/foreman/filing-target.sh
# unit: conveyor/foreman/filing-exceptions.sh
# unit: conveyor/foreman/filing-donewhen.sh
# unit: conveyor/foreman/check-issue.sh
# unit: conveyor/foreman/watch-conveyor.sh
# unit: conveyor/foreman/foreman.sh
# unit: conveyor/pylib/foreman/common_claim.py
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

from pylib.foreman import common, common_claim
from pylib.tests.foreman.common_fixture import Base
from pylib.tests.foreman.interactive_fixture import limit

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
WRAPPERS = ("watch-alerts", "flaky-fresh", "watch-idle", "watch-limit", "note", "tell", "idle-fresh", "stop",
            "filing-cause", "filing-target", "filing-exceptions", "filing-donewhen", "check-issue", "watch-conveyor",
            "foreman")
# The module of a wrapper whose name is not its script's: foreman.sh, the entry, runs pylib/foreman/main.py.
MODULE = {"foreman": "main"}


def mod(w):
    """The file name of the module wrapper w runs."""
    return MODULE.get(w, w.replace("-", "_")) + ".py"

# The stand-in module: what it was given and its pid as JSON on stdout, a line on stderr, and the exit code it was told.
STAND_IN = """import json, sys, os
print(json.dumps({"module": os.path.basename(__file__), "argv": sys.argv[1:], "stdin": sys.stdin.read(), "pid": os.getpid()}))
print("err of " + os.path.basename(__file__), file=sys.stderr)
sys.exit(int(os.environ["STAND_IN_EXIT"]))
"""


class AntigravityLauncher(Base):
    def test_unpinned_checkout_hook(self):
        """The global wrapper used to execute checkout code when the pack had no engine pin."""
        os.environ["XDG_DATA_HOME"] = self.t
        main = Path(common.CONVEYOR_MAIN)
        (main / ".conveyor").mkdir()
        (main / ".conveyor/project.json").write_text("{}")
        hook = main / "hooks/agy-hook.sh"
        hook.parent.mkdir()
        hook.write_text('#!/bin/sh\ntouch "$0.ran"\necho \'{}\'\n')
        hook.chmod(0o755)
        launcher, error = common_claim.agy_hook_launcher()
        self.assertFalse(error)
        # Only the installed wrapper selects a script from the checkout named on stdin.
        payload = json.dumps({"cwd": str(main), "conversationId": "s1"})
        out = subprocess.check_output([launcher, "SessionStart"], cwd=self.t, input=payload, text=True, timeout=limit(10))
        self.assertFalse(Path(f"{hook}.ran").exists())
        self.assertEqual(json.loads(out), {})


class Wrappers(unittest.TestCase):
    def test_wrappers_pass_through(self):
        t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, t, True)
        # A path with a space: a wrapper that does not quote its own folder runs nothing.
        tree = os.path.join(t, "eng ine", "conveyor")
        for d in (tree + "/foreman", tree + "/lib", tree + "/pylib/foreman", t + "/pylib/foreman"):
            os.makedirs(d)
        # The engine's PYMOD, which each wrapper reads from lib/records.sh, and the packages the module is run in.
        shutil.copy(f"{CODE}/lib/records.sh", f"{tree}/lib/records.sh")
        for p in (tree + "/pylib", tree + "/pylib/foreman", t + "/pylib", t + "/pylib/foreman"):
            with open(p + "/__init__.py", "w", encoding="utf-8"):
                pass
        args = ["it's a \"quoted\"  arg", "", "*", "--once", "two\nlines"]
        for w in WRAPPERS:
            shutil.copy(f"{CODE}/foreman/{w}.sh", f"{tree}/foreman/{w}.sh")
            # Bug caught: a script left in bash, or grown past a wrapper's size (issue: at most 5 lines).
            with open(f"{CODE}/foreman/{w}.sh", encoding="utf-8") as f:
                n = len(f.read().splitlines())
            self.assertLessEqual(n, 5, f"conveyor/foreman/{w}.sh has {n} lines, not a wrapper of at most 5")
            with open(f"{tree}/pylib/foreman/{mod(w)}", "w", encoding="utf-8") as f:
                f.write(STAND_IN)
            # A pylib/ in the caller's folder (a project checkout, the watch's cwd): it must never run.
            with open(f"{t}/pylib/foreman/{mod(w)}", "w", encoding="utf-8") as f:
                f.write('print("the caller\'s pylib ran")\n')
        for i, w in enumerate(WRAPPERS):
            with self.subTest(wrapper=w):
                code = 3 + i
                p = subprocess.Popen(["bash", f"{tree}/foreman/{w}.sh", *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, text=True, cwd=t, env=dict(os.environ, STAND_IN_EXIT=str(code)))
                out, err = p.communicate("in put\n\nlast", timeout=60)
                given = f"bash {w}.sh {args!r} with stdin 'in put\\n\\nlast', run from a folder that holds a pylib/"
                self.assertEqual(p.returncode, code, f"{given}: the module's exit {code} came back as {p.returncode}: {out} {err}")
                self.assertEqual(json.loads(out), {"module": mod(w), "argv": args, "stdin": "in put\n\nlast", "pid": p.pid},
                                 f"{given}: the module was given another script's name, other arguments or stdin, or ran in a"
                                 " process of its own (no exec: the pid is not the wrapper's)")
                self.assertEqual(err, f"err of {mod(w)}\n", f"{given}: stderr not passed through")
        # Bug caught: a lib/records.sh with no PYMOD (an empty file) ran `python3 -c ""`, which exits 0 having run nothing.
        with open(f"{tree}/lib/records.sh", "w", encoding="utf-8"):
            pass
        for w in WRAPPERS:
            with self.subTest(wrapper=w, records="empty"):
                r = subprocess.run(["bash", f"{tree}/foreman/{w}.sh", "x"], capture_output=True, text=True, cwd=t,
                                   env=dict(os.environ, STAND_IN_EXIT="0"), check=False)
                self.assertEqual((r.returncode, r.stdout, r.stderr), (1, "", f"{w}.sh: no PYMOD in lib/records.sh\n"),
                                 f"bash {w}.sh x with an empty lib/records.sh")


if __name__ == "__main__":
    unittest.main()
