# SPDX-License-Identifier: Apache-2.0
"""What the snapshot's port reads beside the state folder: the facts its caller gives (the daemon has not the caller's
environment, as pylib.control's keys), the file names of the state folder (lib/paths.sh and the files that name each),
and the project pack as packget reads it (lib/packread.sh, lib/pack.sh: checked against the schema, a field left out
read as its default).

The keys, each <key>=<value>, as the shell has them:
  main, cards, repo, host     MAIN, CARDS, REPO and HOST (lib/paths.sh); each one needed
  home                        HOME (the projects folder of the default login: researchwt())
  github                      GITHUB: the folder `watch` keeps GitHub's reads in, empty for none
  now                         CONVEYOR_NOW, empty for the clock
  tz                          TZ the caller runs in (the days are local days), empty for the daemon's own
  notes, counts               SNAPNOTES and SNAPCOUNTS (snapkeep, commands/snapshot.sh), empty for none
  versions                    VERSIONS (lib/paths.sh)
  machineupdate               Machine policy and last check (lib/selfupdate.sh)
  remote, branch, owner       empty to read them from the pack (names(), lib/prompts.sh)
  shut, ownshut, engshut, nobenefit, cap0, lanesmax, maxreviews, efforts, snapkeep, pushkeep, flakydays, locklimit,
  tamax, tadebugmax, tadebuglimit, nodeps, lanekinds, nowmax, cardidre, clinames, clibin, clittl, limitcmd
                              the engine's constants of those names (SHUT, OWNSHUT, ENGSHUT, NOBENEFIT, CAP0, LANESMAX,
                              MAX_REVIEWS, EFFORTS, SNAPKEEP, PUSHKEEP, FLAKY_DAYS, LOCKLIMIT, TAMAX, TADEBUGMAX,
                              TADEBUGLIMIT, NODEPS, LANEKINDS, NOWMAX, CARDIDRE, CLINAMES, CLIBIN as a JSON
                              object, CLI_TTL, LIMIT_CMD), read from their one source by the caller
  bwhy                        the reasons blockedSpend sorts a blocked card by, as blockwhy() (lib/snapshot.sh) prints
                              them: {ownshut: a text, gone: [texts], stall: a text, asks: [texts]}, each text not empty
  claudesettings, codexhome   CLAUDE_SETTINGS and CODEX_HOME (empty: ~/.codex)
  agydata                     ANTIGRAVITY_APP_DATA_DIR (empty: ~/.gemini/antigravity-cli)
  cache                       XDG_CACHE_HOME (empty: ~/.cache)
  testpool                    CONVEYOR_TEST_POOL (slot_pool())
  benchsource                 CONVEYOR_BENCH_SOURCE (swe_src(), bench/swe.sh), empty for this checkout's origin
  presets0, presets, presettop, presetrules, suitetag
                              PRESETS0, PRESETS, PRESETTOP and PRESETRULES (lib/preset.sh) and this project's devbox
                              tag (suitetag(), lib/control.sh) for the Rules presets (presetlist(), parts.py); presets0
                              empty: no presets (null); presets0 given: each of the others needed
  snaphook                    CONVEYOR_SNAP_HOOK, the program the build's pause points run (procs.snaphook()), empty
                              for none: a fact, as the daemon's build has not the caller's environment
  path                        PATH of the caller, where the CLIs of CLINAMES are looked for and run (hostcli.py): a
                              fact, as the daemon's build has not the caller's environment; left out,
                              the build's own PATH
  quiet                      SNAPQUIET (snapkeep, commands/snapshot.sh): 1 when the caller's stderr is /dev/null, so
                              records.qsay() marks no note said, as the build's own stderr (a pipe to KEPT.err) cannot
                              tell; empty for no
  times                       1 when the build gives its stage times on its snaptimes line of stderr (assemble.run(),
                              snappy, commands/snapshot.sh); empty or left out for no
  stages                      the file the build's stages so far go to as each one ends (procs.stage()), as one line
                              {<stage>: seconds}: the live feed reads it for a build it kills (killed_line); empty or
                              left out for none
  nightlyoff                  NIGHTLYOFF (lib/control.sh), the nightly run's notice: the words of tests.nightlyOff
                              (snaptail.testsin()); empty or left out for none
  releasestale                RELEASESTALE (lib/spine.sh), the days after which the last whole-suite run is old: the
                              staleDays of tests.releaseTier (tests.releasetier()); left out: null there
  healsdefault                The default model of each Self-heals step from control-defaults.json: {check.first,
                              check.second, fix.fixer, fix.judge, fix.second}, each a model name; left out: selfheals'
                              stepModels is null (heals.stepmodels())
  privshut                    PRIVSHUT (lib/paths.sh), the start of the reason of a card blocked to be shut at once for a
                              privacy hit (privshut(), lib/cardland.sh): no blocked list of health or Needs you has it;
                              empty or left out: none is left out
  movedout                    MOVEDOUT (lib/paths.sh), the reason of the closed line of a split part the owner dropped
                              as moved out (rowsio.withlive() marks its row movedOut, which metrics.landed() reads as
                              not landed and snapopen.slicecards() reads as ended); empty or left out: none
  healsfixre                 HEALSFIXRE (lib/control.sh), what a finding `heals fix` takes holds one of, case
                              ignored; left out: selfheals' fixable gives no ids (heals.fixable())
  healsfixest                 HEALSFIXEST (lib/control.sh), the usd an entry of `heals fix` when the pack sets no
                              heals.fix.estimate; left out: selfheals' fixable gives no estimate then
  pushbatchwait pushbatchfix  PUSHBATCHWAIT and PUSHBATCHFIX (lib/paths.sh), why the rule Push after a combined test run
                              holds a push (its run is not due, or a check of its last run failed), as the push worker
                              records it (healthrun.latehold()); empty or left out: no push is known to be held so"""
import json
import os
import re
import shutil
import sys
import time

from .. import pack as _pack
from ..local_checkout import find_record as _find_host_record
from .jqv import JqError, enc, isnum, loads, rx

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
NEEDED = ("main", "cards", "repo", "host", "shut", "ownshut", "engshut", "nobenefit", "cap0", "lanesmax", "maxreviews",
          "efforts", "snapkeep", "pushkeep", "flakydays", "locklimit", "tamax", "tadebugmax", "tadebuglimit", "nodeps",
          "lanekinds", "nowmax", "cardidre", "clinames", "clibin", "clittl", "limitcmd", "bwhy")
KEYS = (*NEEDED, "home", "github", "now", "tz", "notes", "counts", "versions", "machineupdate", "remote", "branch", "owner",
        "claudesettings", "codexhome", "agydata", "cache", "testpool", "benchsource", "presets0", "presets", "presettop", "presetrules",
        "suitetag", "snaphook", "path", "quiet", "times", "stages", "nightlyoff", "releasestale", "healsdefault", "privshut",
        "movedout", "healsfixre", "healsfixest", "pushbatchwait", "pushbatchfix", "panel")
# What the Rules presets need beside presets0 (presetlist(), parts.py): with presets0 given, each one of these.
PRESETKEYS = ("presets", "presettop", "presetrules", "suitetag")
NUMBERS = ("cap0", "lanesmax", "maxreviews", "snapkeep", "pushkeep", "flakydays", "locklimit", "tamax", "tadebugmax",
           "tadebuglimit", "nowmax", "clittl")
JSONS = ("efforts", "lanekinds", "clibin", "bwhy", "healsdefault", "machineupdate")
# The steps of healsdefault, each a model name (control-defaults.json).
HEALSSTEPS = ("check.first", "check.second", "fix.fixer", "fix.judge", "fix.second")
# The one shape of bwhy: each of its keys a text or a list of texts, as blockwhy() (lib/snapshot.sh) prints it.
BWHY = {"ownshut": str, "gone": list, "stall": str, "asks": list}
# The state folder's files the snapshot reads or writes, by the shell's name (lib/paths.sh and the files beside it).
FILES = {"STATE": "cards.jsonl", "RETRIED": "retried.jsonl", "QUARANTINE": "quarantined.jsonl", "ISSUES": "issues.json", "ISSUESREAD": "issuesread.json",
         "MAINRED": "mainred.json", "REPLAYS": "replays.jsonl", "MAINTEST": "maintest.json", "FLAKY": "flaky.json",
         "TESTRULES": "testrules.json", "NOPRICE": "noprice.json", "FULLTEST": "fulltest.jsonl", "DECLINED": "declined.jsonl",
         "HISTORY": "history.json", "MOVED": "moved.json", "SAYS": "loop.json", "PUSHING": "pushing", "PUSHLAST": "pushlast",
         "ROOMF": "room.json", "LANDPR": "landingpr.json", "CONTROL": "control.json", "ENDED": "ended.jsonl"}


class Refused(ValueError):
    """A call the snapshot cannot be made on: its message, exit 2."""


PackError = _pack.PackError


def bwhyok(v):
    """Whether v has the one shape of bwhy (BWHY): those keys, no other, each text not empty (a text "" would match
    every reason)."""
    if not isinstance(v, dict) or sorted(v) != sorted(BWHY):
        return False
    for k, t in BWHY.items():
        xs = [v[k]] if t is str else v[k]
        if not isinstance(v[k], t) or not all(isinstance(x, str) and x != "" for x in xs):
            return False
    return True


def value(k, v, a):
    """The value v of key k (from the arg a) in its shape: a number, JSON or the text; Refused for one not of it."""
    if k in NUMBERS:
        if not re.fullmatch("[0-9]{1,9}", v):
            raise Refused(f"pylib.snapshot: {k} is not a whole number: {v}")
        return int(v)
    if k in ("quiet", "times") and v not in ("", "1"):
        raise Refused(f"pylib.snapshot: {k} is not 1 or empty: {a}")
    if k in JSONS:
        try:
            v = json.loads(v)
        except ValueError:
            raise Refused(f"pylib.snapshot: {k} is not JSON: {v}") from None
        if k == "bwhy" and not bwhyok(v):
            raise Refused(f"pylib.snapshot: bwhy is not {{ownshut, gone, stall, asks}} of texts not empty (blockwhy(), lib/snapshot.sh): {a}")
        if k == "healsdefault" and not (isinstance(v, dict) and sorted(v) == sorted(HEALSSTEPS) and all(isinstance(x, str) and x for x in v.values())):
            raise Refused(f"pylib.snapshot: healsdefault is not {{{', '.join(HEALSSTEPS)}}} of model names (control-defaults.json): {a}")
    if k in ("healsfixest", "healsfixre"):
        return healsfix(k, v, a)
    return v


def healsfix(k, v, a):
    """The value v of healsfixest (a float of usd) or healsfixre (a pattern that compiles, not empty), from the arg a;
    Refused for one not of that shape."""
    if k == "healsfixest":
        if not re.fullmatch(r"[0-9]{1,9}(\.[0-9]{1,9})?", v):
            raise Refused(f"pylib.snapshot: healsfixest is not a number of usd (HEALSFIXEST, lib/control.sh): {a}")
        return float(v)
    try:
        re.compile(v)
    except re.error:
        v = ""
    if v == "":
        raise Refused(f"pylib.snapshot: healsfixre is not a pattern that reads (HEALSFIXRE, lib/control.sh): {a}")
    return v


def parse(args):
    """The facts of <key>=<value> args: a dict; Refused for a key not known, a needed one missing or a value not of
    its shape (value())."""
    o = {}
    for a in args:
        k, eq, v = a.partition("=")
        if not eq or k not in KEYS:
            raise Refused(f"pylib.snapshot: not a <key>=<value> of {', '.join(KEYS)}: {a}")
        o[k] = value(k, v, a)
    miss = [k for k in NEEDED if k not in o]
    if miss:
        raise Refused(f"pylib.snapshot: needed: {', '.join(miss)}")
    miss = [k for k in PRESETKEYS if o.get("presets0") and not o.get(k)]
    if miss:
        raise Refused(f"pylib.snapshot: presets0 is given, so each of these is needed too: {', '.join(miss)}")
    return o


class Facts:
    """The facts of one snapshot: the state folder st, the keys (as attributes), the files of FILES (f.path("STATE"))
    and the pack (get())."""

    def __init__(self, st, o):
        self.st = st
        self.o = o
        self.main, self.cards, self.repo, self.host = o["main"], o["cards"], o["repo"], o["host"]
        self.home = o.get("home") or os.environ.get("HOME", "")
        self.github = o.get("github", "")
        self.now = o.get("now", "")
        # The caller's PATH (the fact path), else the build's own: where a CLI is looked for and run (which()).
        self.binpath = o["path"] if "path" in o else os.environ.get("PATH", os.defpath)
        self.code = CODE
        self.pack = os.path.join(self.main, ".conveyor", "project.json")
        self.schemafile = os.path.join(CODE, "schema", "pack.schema.json")
        self.engine = os.path.join(self.main, ".git", "conveyor-engine.json")
        self._pack = None
        self.healsdefault = o.get("healsdefault")
        self.healsfixre, self.healsfixest = o.get("healsfixre"), o.get("healsfixest")
        for k in NEEDED[4:]:
            setattr(self, k, o[k])

    @classmethod
    def for_project(cls, st, main, repo, host="", now="", binpath=None):
        """A minimal Facts for reading one project's daily spend and pack (healthin.otherspent(), machinedaywhy CLI)."""
        f = cls.__new__(cls)
        f.st, f.o = st, {}
        f.main, f.cards, f.repo, f.host = main, "", repo, host
        f.home, f.github, f.now = os.environ.get("HOME", ""), "", now
        f.binpath = os.environ.get("PATH", os.defpath) if binpath is None else binpath
        f.code = CODE
        f.pack = os.path.join(main, ".conveyor", "project.json")
        f.schemafile = os.path.join(CODE, "schema", "pack.schema.json")
        f.engine = os.path.join(main, ".git", "conveyor-engine.json")
        f._pack = None
        return f

    def path(self, name):
        return os.path.join(self.st, FILES[name])

    def which(self, cmd):
        """The program cmd as the caller's PATH (binpath) finds it, None when it is not there."""
        return shutil.which(cmd, path=self.binpath)

    @property
    def state(self):
        return self.path("STATE")

    def clock(self):
        """Now in epoch seconds: CONVEYOR_NOW when it reads as a number, else the clock (jq's now)."""
        try:
            return float(self.now) if self.now != "" else time.time()
        except ValueError:
            return time.time()

    def clockstr(self):
        """clock(): now as an ISO time."""
        return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(int(self.clock() // 1)))

    def get(self, field):
        """packget <field>: the pack's value (a field left out: the schema's default, None with none); PackError when
        the pack fails its check or the schema does not name the field."""
        v, s = self.packread()
        p = field.split(".")
        fs = s
        for k in p:
            if fs is None:
                break
            props = fs.get("properties", {}) if isinstance(fs, dict) else {}
            ap = fs.get("additionalProperties") if isinstance(fs, dict) else None
            fs = props.get(k) or (ap if isinstance(ap, dict) else None)
        if fs is None:
            raise PackError(f"conveyor pack: {field}: not a field of the schema")
        x = v
        for k in p:
            x = x.get(k) if isinstance(x, dict) else None
        if x is None:
            return fs.get("default")
        return x

    def text(self, field, default=""):
        """packget as the shell's variable holds it: a string as it is, any other value as JSON; default when the
        pack fails or the value is empty."""
        try:
            x = self.get(field)
        except PackError:
            return default
        if x is None:
            return default
        return x if isinstance(x, str) else enc(x)

    def packread(self):
        """(the pack, the schema), checked once (packok())."""
        if self._pack is None:
            try:
                with open(self.schemafile, encoding="utf-8") as f:
                    s = json.load(f)
                with open(self.pack, encoding="utf-8") as f:
                    t = f.read()
            except (OSError, ValueError) as e:
                raise PackError(f"conveyor pack: {self.pack}: {e}") from None
            try:
                v = loads(t)
            except ValueError:
                raise PackError(f"conveyor pack: {self.pack}: not JSON") from None
            ignored = []
            bad = packcheck(v, s, ignored)
            if bad:
                raise PackError("\n".join(f"conveyor pack: {self.pack}: {b}" for b in bad))
            for obj, key, _ in ignored:
                del obj[key]
            self.ignored = [path for _, _, path in ignored]
            self._pack = (v, s)
        return self._pack

    def tun(self, name):
        """A tunable (tunables(), lib/prompts.sh): the pack's tunables.<name>, else the schema's default."""
        try:
            v, s = self.packread()
        except PackError:
            return None
        t = v.get("tunables") if isinstance(v.get("tunables"), dict) else {}
        if name in t:
            return t[name]
        return ((s.get("properties") or {}).get("tunables", {}).get("properties", {}).get(name) or {}).get("default")

    def names(self):
        """(OWNER, YES, LINTYES), as names() and yesforms() set them."""
        owner = self.o.get("owner") or self.text("owner.name")
        return owner, f"visible to customers or staff: needs {owner}'s yes: ", f"lint policy: needs {owner}'s yes: "


KNOWN = _pack.KNOWN
MOVED = _pack.MOVED
TRACKER_SECRETS = _pack.TRACKER_SECRETS
PACKSH = _pack.PACKSH
packgone = _pack.packgone


def _is(v, t):
    tp = {dict: "object", list: "array", str: "string", bool: "boolean", type(None): "null"}.get(type(v), "number")
    return t == tp or (t == "integer" and tp == "number" and v == int(v))


def _unknown(s, p, out):
    for key in ("if", "then"):
        if key in s:
            _unknown(s[key], p, out)
    k = sorted(set(s) - KNOWN)
    if k:
        out.append(f"{p}: the schema uses {', '.join(k)}, which pack.sh does not check")
    for k2, x in (s.get("properties") or {}).items():
        _unknown(x, f"{p}.{k2}", out)
    if isinstance(s.get("items"), dict):
        _unknown(s["items"], f"{p}[]", out)
    if isinstance(s.get("additionalProperties"), dict):
        _unknown(s["additionalProperties"], f"{p}.*", out)


def _typed(v, s, p, out):
    """Whether v is of the schema's type; when not, says so in out."""
    types = s.get("type")
    if types is None:
        return True
    types = types if isinstance(types, list) else [types]
    if any(_is(v, t) for t in types):
        return True
    tp = {dict: "object", list: "array", str: "string", bool: "boolean", type(None): "null"}.get(type(v), "number")
    out.append(f"{p}: {tp}, not {' or '.join(types)}")
    return False


def _pattern(v, s, p, out):
    if s.get("pattern") is None or not isinstance(v, str):
        return
    try:
        hit = rx(s["pattern"]).search(v)
    except re.error as e:
        raise PackError(f"conveyor pack: {p}: the pattern {s['pattern']} does not compile: {e}") from None
    if not hit:
        out.append(f"{p}: {enc(v)} does not match {s['pattern']}")


def _fields(v, s, p, out, ignored):
    out += [f"{p}.{k}: missing (required)" for k in s.get("required") or [] if k not in v]
    props, ap = s.get("properties") or {}, s.get("additionalProperties")
    for k, x in v.items():
        if props.get(k) is not None:
            _errs(x, props[k], f"{p}.{k}", out, ignored)
        elif p == "" and k in packgone():
            continue
        elif ap is False:
            path = f"{p}.{k}"
            if ignored is not None and path not in MOVED and path not in TRACKER_SECRETS:
                ignored.append((v, k, path))
            else:
                out.append(f"{path}: {MOVED.get(path) or TRACKER_SECRETS.get(path) or 'not a field of the schema'}")
        elif isinstance(ap, dict):
            _errs(x, ap, f"{p}.{k}", out, ignored)


def _bounds(v, s, p, out):
    if not isnum(v):
        return
    if s.get("minimum") is not None and v < s["minimum"]:
        out.append(f"{p}: {enc(v)} is below {enc(s['minimum'])}")
    if s.get("maximum") is not None and v > s["maximum"]:
        out.append(f"{p}: {enc(v)} is above {enc(s['maximum'])}")


def _conditional(v, s, p, out):
    if "if" in s and "then" in s:
        errors = []
        _errs(v, s["if"], p, errors)
        if not errors:
            _errs(v, s["then"], p, out)


def _errs(v, s, p, out, ignored=None):
    if not _typed(v, s, p, out):
        return
    _conditional(v, s, p, out)
    if s.get("enum") is not None and v not in s["enum"]:
        out.append(f"{p}: {enc(v)} is not one of {enc(s['enum'])}")
    _bounds(v, s, p, out)
    if s.get("minLength") is not None and isinstance(v, str) and len(v) < s["minLength"]:
        out.append(f"{p}: shorter than {s['minLength']}")
    _pattern(v, s, p, out)
    if s.get("minItems") is not None and isinstance(v, list) and len(v) < s["minItems"]:
        out.append(f"{p}: fewer than {s['minItems']} items")
    if s.get("maxItems") is not None and isinstance(v, list) and len(v) > s["maxItems"]:
        out.append(f"{p}: more than {s['maxItems']} items")
    if isinstance(v, list) and s.get("items") is not None:
        for i, x in enumerate(v):
            _errs(x, s["items"], f"{p}[{i}]", out, ignored)
    if isinstance(v, dict):
        _fields(v, s, p, out, ignored)


def _picks(v, s, out):
    """Each seat's min effort after its max, in the schema's order of the efforts."""
    pk = v.get("pick")
    if not isinstance(pk, dict):
        return
    for k, seat in pk.items():
        if not isinstance(seat, dict):
            continue
        o = (((s.get("properties", {}).get("pick", {}).get("properties", {}).get(k) or {}).get("additionalProperties") or {})
             .get("properties", {}).get("min", {}).get("enum")) or []
        for m, r in seat.items():
            if isinstance(r, dict) and r.get("min") in o and r.get("max") in o and o.index(r["min"]) > o.index(r["max"]):
                out.append(f".pick.{k}.{m}: min {r['min']} comes after max {r['max']} (the efforts in order: {', '.join(o)})")


def _reviews(v, s, out):
    """review.minReviews over review.maxReviews, each its schema default when left out (null or missing); and
    review.screenshots with before true and no command."""
    r = v.get("review")
    if not isinstance(r, dict):
        return
    d = ((s.get("properties", {}).get("review") or {}).get("properties")) or {}
    mn, mx = (r.get(k) if r.get(k) is not None else (d.get(k) or {}).get("default") for k in ("minReviews", "maxReviews"))
    if isnum(mn) and isnum(mx) and mn > mx:
        out.append(f".review.minReviews: {enc(mn)} is more than review.maxReviews {enc(mx)}")
    # jq/packcheck.jq's shotsbefore: the Before screenshots need review.screenshots.command.
    sh = r.get("screenshots")
    if isinstance(sh, dict) and sh.get("before") is True and "command" not in sh:
        out.append(".review.screenshots: before is true but no command is set: set command, which writes main's "
                   "screenshots into dir, or set before to false")


def packcheck(v, s, ignored=None):
    """jq/packcheck.jq's check of the pack v against the schema s: each mismatch, [] when it passes."""
    out = []
    _unknown(s, "", out)
    if out:
        return out
    _errs(v, s, "", out, ignored)
    if not isinstance(v, dict):
        return out
    pl = v.get("plugin")
    if isinstance(pl, dict) and ("commit" in pl) == ("follow" in pl):
        out.append(f".plugin: {'both commit and follow are set' if 'commit' in pl else 'neither commit nor follow is set'}: set one, "
                   "commit (a full commit id: the project runs that commit) or follow: \"releases\" (the project runs the "
                   "plugin's newest release) or \"main\" (the plugin's main as it moves)")
    lint = v.get("lint")
    if isinstance(lint, dict) and isinstance(lint.get("commands"), list):
        for i, c in enumerate(lint["commands"]):
            if isinstance(c, dict) and ("run" in c) == ("size" in c):
                out.append(f".lint.commands[{i}]: {'both run and size are set' if 'run' in c else 'neither run nor size is set'}: set one")
    _picks(v, s, out)
    _reviews(v, s, out)
    return out


def readjson(path, default=None):
    """The JSON of the file at path, default when it is missing or does not read."""
    try:
        with open(path, encoding="utf-8") as f:
            return loads(f.read())
    except (OSError, ValueError):
        return default


def readtext(path, default=None):
    try:
        with open(path, encoding="utf-8", errors="surrogateescape") as f:
            return f.read()
    except OSError:
        return default


def lastline(path):
    """tail -n 1 of the file, as JSON (None when it is missing, empty or its last line does not read)."""
    t = readtext(path)
    if not t:
        return None
    ls = t.rstrip("\n").split("\n")
    try:
        return loads(ls[-1])
    except ValueError:
        return None


def jsonlines(path):
    """Each line of the file that reads as JSON, in order ([] for none)."""
    out = []
    for l in (readtext(path) or "").split("\n"):
        if l.strip():
            try:
                out.append(loads(l))
            except ValueError:
                continue
    return out


def writeatomic(path, text, mode=None, mtime_ns=None):
    """text written beside path and renamed over it, so a reader never reads half of it; False when it cannot be.
    With mtime_ns set, dates the new file at mtime_ns (ns) before renaming it into place."""
    tmp = f"{path}.{os.getpid()}"
    try:
        if mode is None:
            with open(tmp, "w", encoding="utf-8") as f:
                f.write(text)
        else:
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0), mode)
            try:
                os.fchmod(fd, mode)
            except BaseException:
                os.close(fd)
                raise
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(text)
        if mtime_ns is not None:
            st = os.stat(tmp)
            os.utime(tmp, ns=(st.st_atime_ns, mtime_ns))
        os.replace(tmp, path)
        return True
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        return False


def times_add(state, *add):
    """Appends the lines add (each one JSON object, no newline; one or more) to snapshot.json.times in <state>
    (SNAPTIMES in commands/snapshot-times.sh). When the next line exceeds SNAPTIMESKEEP (read by snapint() from
    commands/snapshot.sh), writeatomic keeps the last SNAPTIMESKEEP lines. The caller holds
    the build lock (snapshot.json.lock): the feed's timeout record (snapshot_timed_out, pylib/watch.py) and a build's
    own line (snaptimesadd, as __main__ by PYMOD). False when there is no line, the limit or the file cannot be read, or the
    file cannot be written."""
    if not add:
        return False
    path = os.path.join(state, "snapshot.json.times")
    try:
        keep = snapint("SNAPTIMESKEEP", "a whole number of lines over 0")
    except (OSError, ValueError):
        return False
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except FileNotFoundError:
        lines = []
    except (OSError, ValueError):
        return False
    if len(lines) + len(add) > keep:
        return writeatomic(path, "\n".join((lines + list(add))[-keep:]) + "\n")
    try:
        with open(path, "a", encoding="utf-8") as f:
            f.write("".join(x + "\n" for x in add))
    except OSError:
        return False
    return True


# The builds times_p95 reads (the last TIMESLAST lines) and the fewest with a total it gives a p95 of.
TIMESLAST, TIMESMIN = 50, 5


def times_p95(state):
    """health's snapshotBuildP95: the p95 (nearest rank, as `snapshot --times` gives it: snaptimesprint) of the total
    seconds of the last TIMESLAST builds of snapshot.json.times in <state>, the Board's limit before a snapshot is Old
    (parts/health-snap.js). A line that is not an object whose s.total is a number 0 or more counts for no build. None
    with fewer than TIMESMIN totals, or no file that reads."""
    try:
        with open(os.path.join(state, "snapshot.json.times"), encoding="utf-8") as f:
            lines = f.read().splitlines()[-TIMESLAST:]
    except (OSError, ValueError):
        return None
    ts = []
    for x in lines:
        try:
            v = json.loads(x)
        except ValueError:
            continue
        t = v.get("s", {}).get("total") if isinstance(v, dict) and isinstance(v.get("s"), dict) else None
        if isnum(t) and 0 <= t < float("inf"):
            ts.append(t)
    if len(ts) < TIMESMIN:
        return None
    ts.sort()
    return ts[(len(ts) * 95 + 99) // 100 - 1]


SNAPSH = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))), "commands", "snapshot.sh")


def snapold(path=SNAPSH):
    """SNAPOLD as commands/snapshot.sh sets it: the age in seconds of the kept snapshot at which a reader of it starts a
    new build (snapwanted()). It is the period old_after() gets in `foreman status`, which reads the snapshot with no live
    feed and so has no every of its own; read from the engine's own file, so the status keeps no copy of it. Raises
    ValueError, with the file and line, unless the file sets it once (SNAPOLD=, not a "$SNAPOLD" read of it), to a whole
    number of seconds over 0; OSError when the file does not read."""
    return snapint("SNAPOLD", "a whole number of seconds over 0", path)


def snapint(name, what, path=SNAPSH):
    """The whole number over 0 that commands/snapshot.sh sets <name> to, read from the engine's own file so no reader
    keeps a copy of it; what: the words for the value in the error. Raises ValueError, with the file and line, unless the
    file sets it once (<name>=, not a "$<name>" read of it), to 1 to 6 digits; OSError when the file does not read."""
    with open(path, encoding="utf-8") as f:
        sets = [(i, m.group(1)) for i, x in enumerate(f.read().split("\n"), 1) for m in re.finditer(rf"(?<![\w$]){name}=(\S*)", x)]
    if len(sets) != 1:
        raise ValueError(f"{path}: {name}= is set {len(sets)} times, not once (lines {[i for i, _ in sets]})")
    i, v = sets[0]
    if not re.fullmatch(r"[1-9][0-9]{0,5}", v):
        raise ValueError(f"{path}:{i}: {name}={v} is not {what}")
    return int(v)


def old_after(every, p95):
    """The age in seconds past which a kept snapshot is old: oldMs(every, p95) of parts/health-snap.js (the Health
    panel's Old row) in seconds, its one twin for the engine's readers (`foreman status`: watch_conveyor.status_belt()).
    every: the seconds after snapshotAt that the next read comes; p95: health's snapshotBuildP95 (times_p95()). The next
    read allows for two builds and the rest between them, at least 30 s; never under a minute. An every or a
    p95 that is not a number of seconds over 0 counts as none: 0 s (the build time still counts), or 30 s for the build."""
    def secs(x):
        return isnum(x) and 0 < x < float("inf")
    builds = 2 * p95 + min(300, 3 * p95) if secs(p95) else 0
    return max(60, (every if secs(every) else 0) + max(30, builds))


STAGE = re.compile(r"[a-z][A-Za-z]*")


def stages_done(path):
    """The stages a killed build finished, from the one line {<stage>: seconds} its shell wrote to <path> (snaptime,
    commands/snapshot-times.sh): {} with no file, an empty one, or any other shape, which is said on stderr with its line."""
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as e:
        print(f"conveyor: {path} could not be read; the timeout's times line has total alone: {e}", file=sys.stderr)
        return {}
    if not lines:
        return {}
    try:
        got = json.loads(lines[0]) if len(lines) == 1 else None
    except ValueError:
        got = None
    if not isinstance(got, dict) or not all(STAGE.fullmatch(k) and type(v) in (int, float) and v >= 0 for k, v in got.items()):
        print(f"conveyor: {path} line {1 if len(lines) == 1 else 2} is not one line {{<stage>: seconds}}; the timeout's "
              "times line has total alone", file=sys.stderr)
        return {}
    return got


def killed_line(at, group, error, took, stages=None):
    """The times line (as snaptimesadd gives a failed build's) of a build of process group <group> killed <took> seconds
    after it began, at <at>: the stages the shell finished, in the file <stages> (snaptime), then those the Python build
    finished, in <stages>.py (procs.stage()), each read by stages_done with a total of its own left out; then total."""
    s = {}
    for path in (stages, f"{stages}.py") if stages else ():
        s.update((k, v) for k, v in stages_done(path).items() if k != "total")
    s["total"] = took
    return (f'{{"at":{json.dumps(at)},"pid":{group},"fresh":false,"ok":false,"why":{json.dumps(error)},"s":{{'
            + ",".join(f'"{k}":{v:.3f}' for k, v in s.items()) + "}}")


def times_said(state, line):
    """times_add of <line> in <state>, said on stderr when it fails. The caller holds the build lock."""
    if not times_add(state, line):
        print(f"conveyor: {state}/snapshot.json.times could not be written; the timeout has no times line", file=sys.stderr)


_RESEARCH_CLIS = ("claude", "codex", "opencode", "antigravity")


def _validate_research_obj(obj, *, allow_worktree=False):
    """Validate a lanes.research mapping; return ('ok', dict) or ('invalid', None)."""
    if not isinstance(obj, dict):
        return "invalid", None
    cli = obj.get("cli")
    if cli is not None and not (isinstance(cli, str) and cli in _RESEARCH_CLIS):
        return "invalid", None
    for k in ("model", "effort"):
        if k in obj and obj[k] is not None and not (isinstance(obj[k], str) and obj[k]):
            return "invalid", None
    if allow_worktree and "worktree" in obj and obj["worktree"] is not None and not isinstance(obj["worktree"], str):
        return "invalid", None
    return "ok", obj


def _extract_research_lane(container, *, allow_worktree=False):
    """Extract and validate container['lanes']['research']; return (obj_or_None, 'ok' | 'invalid')."""
    if not isinstance(container, dict):
        return None, "ok"
    lanes = container.get("lanes")
    if lanes is None:
        return None, "ok"
    if not isinstance(lanes, dict):
        return None, "invalid"
    res = lanes.get("research")
    if res is None:
        return None, "ok"
    st, validated = _validate_research_obj(res, allow_worktree=allow_worktree)
    return (validated, "ok") if st == "ok" else (None, "invalid")


def _merge_research_lane(host_res, pack_res):
    """Merge host_res over pack_res per field without carrying pack model/effort across CLIs."""
    merged = {}
    h_cli = host_res.get("cli") if host_res else None
    p_cli = pack_res.get("cli") if pack_res else None
    same_cli = h_cli is None or (pack_res is not None and h_cli == (p_cli or "claude"))
    if h_cli is not None or p_cli is not None:
        merged["cli"] = h_cli if h_cli is not None else p_cli
    for k in ("model", "effort"):
        hv = host_res.get(k) if host_res else None
        pv = pack_res.get(k) if (pack_res and same_cli) else None
        if hv is not None or pv is not None:
            merged[k] = hv if hv is not None else pv
    if not any(k in merged for k in ("cli", "model", "effort")):
        return None, "missing"
    if host_res and host_res.get("worktree"):
        merged["worktree"] = host_res["worktree"]
    return merged, None


def read_research_lane(host_data, pack_data, *, main=None, repo=None):
    """Read effective lanes.research from host_data record (preferred) falling back to pack_data.
    Returns (config_dict, None) when configured, or (None, 'missing' | 'invalid-host' | 'invalid-pack')."""
    pack_res, pack_st = _extract_research_lane(pack_data)
    if pack_st != "ok":
        return None, "invalid-pack"
    rec = _find_host_record(host_data, main=main, repo=repo)
    host_res, host_st = _extract_research_lane(rec, allow_worktree=True)
    if host_st != "ok":
        return None, "invalid-host"
    return _merge_research_lane(host_res, pack_res)


def research_reports():
    with open(os.path.join(CODE, "lanes", "reports.txt"), encoding="utf-8") as source:
        return source.read().strip()


def research_worktree(host, main, home, repo=None):
    """The research lane's worktree for the host record matching repo (when given) else main, "" with none."""
    r = _find_host_record(readjson(host), main=main, repo=repo)
    lanes = r.get("lanes") if isinstance(r, dict) else None
    res = lanes.get("research") if isinstance(lanes, dict) else None
    w = res.get("worktree") if isinstance(res, dict) else None
    if not (isinstance(w, str) and w and "\0" not in w):
        return ""
    return home + "/" + w[2:] if w.startswith("~/") else w


__all__ = ["CODE", "Facts", "JqError", "PackError", "Refused", "jsonlines", "killed_line", "lastline", "parse",
           "read_research_lane", "readjson", "readtext", "research_worktree", "stages_done", "times_add", "times_said",
           "writeatomic"]

if __name__ == "__main__":  # snaptimesadd (commands/snapshot-times.sh) runs it by PYMOD: times_add of <state> <line>...
    sys.exit(0 if times_add(*sys.argv[1:]) else 1)
