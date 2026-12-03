# SPDX-License-Identifier: Apache-2.0
"""The rest of common.py, kept apart for the size of a file: the twins of the lib.sh functions and defs of the wake,
the lines it puts (FRESH, the acts and the auto log's questions, read by unreported.py) and the Foreman's Conveyor
watcher's poll (watch_conveyor.py and the modules it imports). common.init() sets the globals they read (common.FD)."""
import os
import re
import shlex
import subprocess
import tempfile
import time

from ..snapshot.acts import Bad, values
from ..snapshot.facts import readtext
from ..snapshot.jqv import (
    capture,
    each,
    g,
    jcmp,
    loads,
    opt,
    startswith,
    sub,
    test,
    tostring,
)
from ..snapshot.release import cksum
from . import common
from .common import (
    CODE,
    _env,
    _errpipe,
    _field,
    _home,
    _out,
    _read,
    ask,
    ask_limit,
    askrun,
    engine_at,
    marked,
)

# FRESH (lib.sh): the forms of a wake's card line, each with its kind.
FRESH_YES = "needs the owner's yes"
FRESH_LINES = (
    ((r"^(?<r>[A-Za-z0-9._-]+): (?<ref>(?:(?! is blocked since | has been blocked for ).)+?) needs the owner's yes "
      r"since (?<t>[0-9T:-]+Z): (?<why>.*)$"), FRESH_YES),
    ((r"^(?<r>[A-Za-z0-9._-]+): (?<ref>.+?)(?: \(card (?<id>[A-Za-z0-9._-]+)\))? is blocked since (?<t>[0-9T:-]+Z): "
      r"(?<why>.*)$"), "blocked"),
    ((r"^(?<r>[A-Za-z0-9._-]+): (?<ref>.+?)(?: \(card (?<id>[A-Za-z0-9._-]+)\))? has been blocked for [0-9hm]+ "
      r"\(since (?<t>[0-9T:-]+Z)\): (?<why>.*)$"), "still blocked"),
    (r"^(?<r>[A-Za-z0-9._-]+): not yet reported: blocked (?<ref>.+?)(?: \(card (?<id>[A-Za-z0-9._-]+)\))?$", None))


def _fresh_same(c, i):
    """Whether health's entry i still holds the card of line c (FRESH's capture) as the line says."""
    if startswith(tostring(g(i, "why")), "asks: ") or jcmp(g(i, "ref"), c["ref"]):
        return False
    if c.get("id") is not None and jcmp(g(i, "card"), c["id"]) or c.get("t") is not None and jcmp(g(i, "since"), c["t"]):
        return False
    w = c.get("why")
    if w is not None and c["k"] != FRESH_YES:
        w = sub(sub(w, r"; (the review-retry of #[0-9]+ failed|review-retry left it for the owner): [\s\S]*$", ""),
                r" \(as of [0-9]{2}:[0-9]{2}Z\)$", "")
    return w is None or jcmp(w, g(i, "why")) == 0


def fresh_gone(line, now, wnow=None):
    """FRESH's card test (lib.sh): whether a wake line names a card its record no longer holds as the line says,
    by health read now (now: blocked_now's object; wnow: its waiting one, for a needs-the-yes line). A line of no card
    form, a record not read, or a review-retry line that was not logged is kept. JqError where jq stops."""
    c = next((dict(d, k=k) for p, k in FRESH_LINES if (d := capture(line, p)) is not None), None)
    if c is None or c.get("why") is not None and test(c["why"], r"; #[0-9]+ was retried \(review-retry\), but the act "
                                                               r"was not logged: "):
        return False
    cur = opt(wnow if c["k"] == FRESH_YES else now, c["r"])
    return cur is not None and not any(_fresh_same(c, i) for i in each(cur))


def act_row(v):
    """ACTROW (lib.sh): a standing act's row of a ruling log, not void, and not the engine's log of a follow-up (its
    findings can name any card)."""
    if not isinstance(v, dict) or v.get("source") != "standing" or v.get("void") is True or v.get("by") == "engine":
        return False
    a = v.get("answer")
    return not (v.get("kind") == "review-followup" and isinstance(a, str)
                and re.search(r" was not held: [^:]* only files of that card.s change: ", a))


def act_rows(text):
    """The acts (act_row) of a ruling log's text, one JSON row a line, as {utc, answer}."""
    out = []
    for x in text.split("\n"):
        try:
            v = loads(x)
        except ValueError:
            continue
        if act_row(v):
            out.append({"utc": v.get("utc"), "answer": v.get("answer")})
    return out


def hostacts(main):
    """The acts (act_rows) in the ruling log of the record's host, where ask runs, read as it is (rulings.sh
    rulings_log), so an older pinned engine's acts count too; none with no log."""
    log = ('. "${1%/conveyor/conveyor.sh}/.claude/hooks/lib/rulings.sh" && l=$(rulings_log) && [ -n "$l" ] && '
           '{ [ ! -e "$l" ] || cat -- "$l"; }')
    return act_rows(askrun(f'{engine_at(main)} && CONVEYOR_MAIN={shlex.quote(main)} bash -c {shlex.quote(log)} _ "$e"',
                           10)[1])


# AUTOWAITAWK: the "- ask-" lines an auto log (commands/auto.sh) lists under its "## Waiting for the owner" heading
# alone, the questions auto decide left for the owner; autowait() is its reading here, the awk text the host's.
AUTOWAITAWK = '/^## / { on = ($0 == "## Waiting for the owner"); next } on && /^- ask-/'


def autowait(text):
    on, out = False, []
    for x in text.split("\n"):
        if x.startswith("## "):
            on = x == "## Waiting for the owner"
        elif on and x.startswith("- ask-"):
            out.append(x)
    return "\n".join(out)


def hostautowait(main):
    """AUTOWAITAWK's lines of the auto log on the record's host, where ask runs, as the auto mode of the record's state
    folder there names it; nothing while auto is off there."""
    cmd = (f'{engine_at(main)} && s=$(CONVEYOR_MAIN={shlex.quote(main)} bash "$e" state-dir) && '
           '. "${e%/conveyor.sh}/lib/standing.sh" && l=$(automode "$s/auto/mode.json" | jq -re .log) && '
           f'awk {shlex.quote(AUTOWAITAWK)} "$l"')
    return askrun(cmd, 10)[1].rstrip("\n")


# The twins of the lib.sh functions and defs the Foreman's Conveyor watcher (watch_conveyor.py) uses.

def jq(prog, text, *args, err=None):
    """`jq <args> <prog> <<<"$text"`: (exit, its stdout less its last newlines); stderr dropped, or added to the file
    err names. 127 when jq cannot start."""
    w = subprocess.DEVNULL if err is None else _errpipe(err)[0]
    try:
        r = subprocess.run(["jq", *args, prog], input=(text + "\n").encode("utf-8", "surrogateescape"),
                           stdout=subprocess.PIPE, stderr=w, check=False)
    except OSError:
        return 127, ""
    finally:
        if w >= 0:
            os.close(w)
    return r.returncode, r.stdout.decode("utf-8", "surrogateescape").rstrip("\n")


def vals(text):
    """The values of a JSON text (snapshot.acts values()), None when one does not read."""
    try:
        return values(text)
    except Bad:
        return None


def has_object(text):
    """`jq -e objects <<<"$text"`: some value of text is an object, and each reads."""
    return any(isinstance(v, dict) for v in vals(text) or [])


def fld(row, i):
    """awk's $<i+1> of a row split at its tabs: "" past its last field."""
    return row[i] if i < len(row) else ""


def lines_of(path):
    """The lines of a file, as a set (awk's `FILENAME == ARGV[1] { s[$0] }`); none when it does not read."""
    t = readtext(path)
    return set() if t is None else set(t.split("\n"))


def last_line(text):
    """`tail -n 1` of a text, less its newline."""
    return text.removesuffix("\n").rsplit("\n", 1)[-1]


# healsdef: the jq def healsline, the Foreman status's self-heals line (watch_jq.py STATUS) of a snapshot's selfheals
# (snapshot.sh): its count, and when the sort of the queued follow-ups ran; none when the list is empty and no sort ran.
# The list is no one's work now (an area's batch card, filed from the Board, fixes it), so the line is never a "needs you".
HEALSDEF = r'''def healsline: ([.areas[]?.count | numbers] | add // 0) as $n | select($n > 0 or .sorted != null)
  | "self-heals list: \($n) finding(s) for the batch cards of their areas, filed from the Board (nothing to act on now)"
    + (if .sorted then "; the sort of the queued follow-ups ran at \(.sorted.time) and moved \(.sorted.moved) of \(.sorted.items)"
         + (if .sorted.failed then " (its judge failed: \(.sorted.failed))" else "" end)
       else "; the sort of the queued follow-ups has not run" end);'''


def healsdef():
    return HEALSDEF


# The snapshot as the status reads its problems: while it is behind the card records (recordsNow), its health's blocked
# and waiting cards are the ones the records hold blocked now (lib.sh says why).
NOWBLOCKED = r'''(if ((.recordsNow | objects | [.blocked, .waiting] | all(type == "array")) // false) and (.health | type) == "object" then
    .health.blocked = [.recordsNow.blocked[] | objects | select(.card | type == "string")]
    | .health.waiting = [.recordsNow.waiting[] | objects | select(.card | type == "string")] | .blockedNow = true
  else . end) | '''

RECHECK_NEED = r'''(.recordsNewer == true and (.health.blocked | arrays | length > 0)) or (.health.stuck | arrays | length > 0)'''
RECHECK = r'''([$h | fromjson? | objects] | first) as $h | (.recordsNewer == true) as $n | ([$h.blocked, .recordsNow.blocked? | arrays] | first) as $b | ([.recordsNow.lines? | arrays] | first) as $l
      | ([$h.stuck | arrays | map(objects | {card, step})] | first) as $s | if $n and $b and (.health.blocked | type) == "array" then .health.blocked |= map(select(.card | IN($b[] | objects | .card))) else . end
      | if (.health.stuck | type) != "array" then . elif $s then .health.stuck |= map(select({card, step} | IN($s[]))) elif $n and $l then .health.stuck |= map(select(.card | IN($l[]) | not)) else . end'''


def recheck(repo, main, rec, err):
    """The snapshot rec with its blocked and stuck cards as `conveyor.sh health`, read now, still lists them (lib.sh
    recheck says when); rec itself when health is not needed or the snapshot does not read so. Health's stderr goes to
    err, as _limited takes it: a file its notes are added to, or a function given each line as it comes."""
    if jq(RECHECK_NEED, rec, "-e")[0] != 0:
        return rec
    rc, h = ask(repo, main, "health", limit=ask_limit(), err=err)
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", errors="surrogateescape", suffix=".health") as f:
        f.write(h.rstrip("\n") if rc == 0 else "")
        f.flush()
        rc, out = jq(RECHECK, rec, "-c", "--rawfile", "h", f.name)
    return out if rc == 0 else rec


HEARD = "conveyor: a set-aside record of card "


def heard(text):
    """The notes of a set-aside record (qsay(), lib/views.sh) in a read's stderr, a line each."""
    return "\n".join(x for x in text.split("\n") if HEARD in x)


def setasiderows(notes):
    """A poll row (<key> TAB <kind> TAB <issues> TAB <text>) for each note heard() gave, once each, its key the note's
    cksum: the next poll, which does not hear it again, drops the key, so each note wakes once."""
    rows, done = [], set()
    for x in notes.split("\n"):
        if x and x not in done:
            rows.append(f"setaside:{cksum((x + chr(10)).encode('utf-8', 'surrogateescape')).replace(' ', '-')}\tset aside\t\t{x}")
        done.add(x)
    return rows


def setasidekeep(path, repo, notes, seen):
    """path then holds each note of path and notes whose wake is not put yet (no key of its row in the file seen), and
    is removed with none left; False when it was not written (the stderr file that holds notes must not be emptied)."""
    try:
        with open(seen, encoding="utf-8", errors="surrogateescape") as f:
            s = set(f.read().split("\n"))
    except OSError:
        return False
    keep = [fld(r.split("\t"), 3) for r in setasiderows(_read(path) + "\n" + notes) if f"{repo}/{r.split(chr(9))[0]}" not in s]
    try:
        if not keep:
            if os.path.lexists(path):
                os.unlink(path)
            return True
        with open(path + ".tmp", "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write("".join(k + "\n" for k in keep))
        os.rename(path + ".tmp", path)
    except OSError:
        return False
    return True


def restuck(last, rows, recs, seen):
    """rows (the poll's, "<repo> TAB <key> TAB <kind> TAB <issues> TAB <text>") less each stuck or stopped card, not
    reported yet, of a record read before last that recheck() of its kept snapshot, made now, no longer lists stuck
    (lib.sh restuck says why); each set-aside note that recheck's health read said adds its row once."""
    for repo, main in recs:
        if repo == last:
            continue
        s = lines_of(seen)
        snap = _read(f"{common.FD}/conveyor-snapshot-{repo}.json")
        if not any(_unrep(r, repo, s) for r in rows) or not has_object(snap):
            continue
        err = f"{common.FD}/conveyor-watch-{repo}.err"
        rc, keep = jq(".health.stuck | arrays | .[] | objects | .card | strings", recheck(repo, main, snap, err), "-r")
        k = {"\t".join(r.split("\t")[:2]) for r in rows}
        rows = rows + [f"{repo}\t{x}" for x in setasiderows(heard(_read(err))) if f"{repo}\t{x.split(chr(9))[0]}" not in k]
        if rc != 0:
            continue
        kept = set(keep.split("\n"))
        rows = [r for r in rows if not _unrep(r, repo, s) or (fld(fld(r.split("\t"), 1).split(":"), 1) in kept)]
    return rows


def _unrep(r, repo, seen):
    """A row of the record repo of a stuck or stopped card (not the stopped engine) not reported yet."""
    f = r.split("\t")
    return (f[0] == repo and fld(f, 2) in ("stuck", "stopped") and not fld(f, 1).startswith("stopped:engine:")
            and f"{f[0]}/{fld(f, 1)}" not in seen)


RETRYABLE = r''' | arrays | .[] | objects | select((.issue | numbers) > 0 and .reviewRetried != true and (.reason | strings
    | test("\\Athe fix for \\[P[0-3]\\][\\s\\S]* did not hold after [0-9]+ rounds?( \\[[\\s\\S]*\\])?\\z"))) | "\(.card)\t\(.issue)"'''
HELDNAMES = r''' | arrays | .[] | objects | (.reason | strings | heldnames($r)) as $n
    | select($n != []) | "\(.card)\theld\t\($n | join(", ") | gsub("[\t\r\n]+"; " "))"'''
_HELDIN = []


def heldin():
    """HELDIN, the jq defs of lib/standing.sh (heldnames()), read from that file once; "" when it does not read."""
    if not _HELDIN:
        r = _out(["bash", "-c", '. "$1" >/dev/null 2>&1 && printf "%s\\n" "$HELDIN"', "_", os.path.join(CODE, "lib/standing.sh")])
        _HELDIN.append(r or "")
    return _HELDIN[0]


def retryable(text, path, repo, main, err, seen):
    """The cards of the blocked list at path (".blocked" of a health text, ".health.blocked" of a snapshot's) that the
    standing kind review-retry gives back, each "<card> TAB <issue>", and of all its review's blocks those that hold a
    word of auto.reserved or an item of the owner's profile, "<card> TAB held TAB <the words>" (lib.sh retryable says
    which and why). The asks' stderr goes to the file err."""
    _, cards = jq(path + RETRYABLE, text, "-r")
    s = lines_of(seen)
    c = [(f[0], fld(f, 1), "" if f"{repo}/blocked:{f[0]}" in s else "new") for f in (x.split("\t") for x in cards.split("\n")) if f[0]]
    if not c:
        return []
    rc, st = ask(repo, main, "auto", "standing", limit=ask_limit(), err=err)
    if rc != 0 or not re.search(r"(?m)^- review-retry:", st):
        return []
    rc, res = ask(repo, main, "auto", "reserved", limit=ask_limit(), err=err)
    if rc != 0 or jq("arrays", res, "-e")[0] != 0:
        return []
    rc, held = jq(heldin() + path + HELDNAMES, text, "-r", "--argjson", "r", res)
    if rc != 0:
        return []
    names = {f[0]: fld(f, 2) for f in (x.split("\t") for x in held.split("\n"))}
    return [f"{card}\theld\t{names[card]}" if card in names else f"{card}\t{issue}" for card, issue, new in c if card in names or new]


def rrheld(rr, rows):
    """rows (<key> TAB ... with the wake's text in the fourth field), each of a card retryable() holds for the owner
    (rr, its lines) ending "; review-retry left it for the owner: its reason names <the words>". Bug (issue 1657): that
    wake read as a block review-retry takes, so the Foreman took no step and the owner was never asked."""
    n = {"blocked:" + f[0]: fld(f, 2) for f in (x.split("\t") for x in rr) if fld(f, 1) == "held"}
    out = []
    for r in rows:
        f = r.split("\t")
        if f[0] in n and fld(f, 3) != "":
            f += [""] * (4 - len(f))
            f[3] += "; review-retry left it for the owner: its reason names " + n[f[0]]
            r = "\t".join(f)
        out.append(r)
    return out


def renewnotes(recs):
    """The Foreman's notes on blocked cards, renewed by ask in each record the session wrote one in (its $FD/noted)
    while that session holds the role and the Claude process recorded for it (claude.pid) runs and holds that session."""
    try:
        with open(common.FD + "/noted", encoding="utf-8", errors="surrogateescape") as f:
            noted = f.read()
    except OSError:
        return
    s, nl, rest = noted.partition("\n")
    m = marked()
    p = _read(common.FD + "/claude.pid").split("\n")[0].strip(" \t")
    if not nl or not s or s != m or not re.fullmatch(r"[0-9]+", p):
        return
    try:
        os.kill(int(p), 0)
        vs = values(_read(_env("CLAUDE_CONFIG_DIR", _home() + "/.claude") + f"/sessions/{p}.json"))
    except (OSError, Bad):
        return
    if not vs or not all(v is None or isinstance(v, dict) for v in vs) or _field(vs[-1], "sessionId") != m:
        return
    for repo in rest.split("\n")[:-1]:
        main = next((x for r, x in recs if r == repo), "")
        if main:
            ask(repo, main, "foreman", "note", m, "renew", limit=10, envs={"ASK_LIMIT": "10"})


def _cut(line, pat):
    """${line#<pat>} of a glob whose words are * (shortest prefix): pat is its regex, each * as .*?."""
    return re.sub("^" + pat, "", line, count=1, flags=re.DOTALL)


def waiter_state():
    """The Foreman's waiter now, one line: "listening", "starting again" or "down: <why>" (lib.sh waiter_state)."""
    pid = (_read(common.FD + "/waiter.pid").split("\n")[0].split() or [""])[0]
    if re.fullmatch(r"[0-9]+", pid) and re.search(r"/conveyor/foreman/waiter\.sh", _out(["ps", "-o", "args=", "-p", pid]) or ""):
        return "listening"
    log = common.FD + "/waiter.log"
    line = last_line(_read(log))
    if not line:
        return "down: no waiter has run yet; the end of the next turn starts one"
    if not _cut(line, ".*? .*? ").startswith("ended: "):
        try:
            with open(log, "a", encoding="utf-8", errors="surrogateescape") as f:
                f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} {pid or '-'} ended: it was killed with no "
                        f"time to say why (its last line: {_cut(line, '.*? .*? ')})\n")
        except OSError:
            pass
    line = last_line(_read(log))
    try:
        t = int(os.stat(log).st_mtime)
    except OSError:
        t = 0
    if int(time.time()) - t <= 60:
        return "starting again"
    return "down: " + _cut(line, ".*? .*? ended: ")


def status_tail():
    """The last two lines of the Foreman's status: the watcher's last poll (conveyor-polls.log) and the waiter."""
    w = re.split(r"[ \t\n]+", last_line(_read(common.FD + "/conveyor-polls.log")).strip(" \t\n"), maxsplit=3)
    print(f"watcher: last poll ended {w[1]}, took {w[2].removesuffix('s')} s ({w[3]})" if len(w) == 4 and w[3]
          else "watcher: no poll logged yet")
    print("waiter: " + waiter_state())
