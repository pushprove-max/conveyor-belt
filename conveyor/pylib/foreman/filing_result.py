# SPDX-License-Identifier: Apache-2.0
"""What the error result of a Bash call shows of the files it read, for the mockup gate's _unread in filing_plan:
whether its error lines can only be its own (owned), whether a search writes none (silenced), whether a search stopped
before it read an operand (stopped), and whether a command can never exit 2 (no_exit_2). The words of each command
and the patterns of error lines come from filing_plan, read when a function runs."""
import re

from . import filing_plan as plan

# SAYS_WHY: the OPENERS that, run by their bare name, exit other than 0 only after an error line of their own on stderr
# (a FAIL_LINE), and print no file text when they exit 1 with no error (a search with no match) (owned): a sed only
# with no `q` in its words (its q and Q commands set the exit), an rg only with no --passthru (it prints every line
# and exits 1 when none matches). NO_TEXT: the commands that print no file text and always exit 0.
SAYS_WHY = {"cat", "head", "tail", "sed", "grep", "egrep", "fgrep", "rg"}
NO_TEXT = {"pwd", "true", ":"}
# OUT_FAIL: a reason, anywhere in an error line, that a search could not write its output (`grep: write error: No
# space left on device` for `>/dev/full`): it wrote, so it was past its pattern and options (stopped). A pattern
# that only quotes one makes the gate refuse more, never less.
OUT_FAIL = re.compile(r"write error|No space left on device|Broken pipe|File too large|Disk quota exceeded")


def no_exit_2(words):
    """Whether the command of words words never exits 2, a `{` that opens a group before it not counted: the `}` that
    closes one; Bash's own echo, true or `:` with any words; a pwd with no word but -L or -P; a printf whose format is
    written out and starts with no `-` (an option error, or a printf with no format, exits 2). Any other command, a
    prefix (`X=1 true`) too, may."""
    w = words[1:] if words[:1] == ["{"] else words
    return w in ([], ["}"], ["pwd"], ["pwd", "-L"], ["pwd", "-P"]) or w[0] in ("echo", "true", ":") or (
        w[0] == "printf" and len(w) > 1 and not w[1].startswith("-") and not plan.EXPANDS.match(w[1]))


def owned(lines, text, cmds, muted):
    """Whether the FAIL_LINEs lines of text, the output of a failed Bash call (words of each command cmds, output
    redirected or a descriptor closed muted, as filing_plan._commands gives them), can only be the call's own errors,
    not text it printed from a file (a mockup line `grep: big.html: No such file or directory`). Its errors must reach
    the result (not muted), and the commands other than NO_TEXT ones must be either:
    - each a bare `cat` with no option, while each line of text after the exit is a whole FILE_FAIL of cat about
      another of their operands: a cat prints each file it reads whole, so a file it read shows only such lines,
      one an operand, and that is too small for a mockup; or
    - one SAYS_WHY command by its bare name, its errors not hidden (silenced), with one FAIL_LINE: it exits other
      than 0 only after an error line, so a lone FAIL_LINE is that error.
    Any other call is not judged: with two or more lines of a search, a printed one is not told from the error (both
    files of `grep -F 'grep:' big.html missing.txt` missing show the same); another command may exit other than 0
    with no error (`cat f; exit 1`, an awk `exit 1`, `head f && grep -q x g`) or write its errors in another shape
    (`/usr/bin/grep: f: ...`)."""
    run = [w for w in cmds if w[0] not in NO_TEXT]
    if muted or not lines or not run:
        return False
    if all(w[0] == "cat" and all(a == "--" or not a.startswith("-") for a in w[1:]) for w in run):
        ops, m = [a for w in run for a in w[1:] if a != "--"], plan.FAILED.match(text)
        said = [plan.FILE_FAIL.fullmatch(ln) for ln in text[m.end():].rstrip("\n").split("\n")] if m else [None]
        files = [s.group(1) for s in said if s and s.group().startswith("cat: ")]
        if len(files) == len(said) == len(set(files)) and set(files) <= set(ops):
            return True
    if len(lines) != 1 or len(run) != 1 or run[0][0] not in SAYS_WHY:
        return False
    head, words = run[0][0], run[0][1:]
    if head == "sed":
        return not any("q" in a.lower() for a in words)
    if head == "rg" and any(a in ("--passthru", "--passthrough") for a in words):
        return False
    return not (head in plan.SEARCH and silenced(head, words))


def silenced(head, words):
    """Whether the search word head, of a command of words words, writes no error lines: --no-messages, or grep's -s
    (alone or in a cluster of short options; any word of that shape counts, so the gate refuses more, never less)."""
    return any(a == "--no-messages" or (head != "rg" and re.fullmatch(r"-[^-]*s.*", a)) for a in words)


def stopped(own, ops, pats):
    """Whether a search with operands ops and pattern files pats (as written), whose own error lines are own, stopped
    before it read any operand: it has an error line, and each is a bad pattern or option (no whole FILE_FAIL line) or
    a whole FILE_FAIL about one of pats that is no operand. One about an operand, a file under one, or any other file
    (a rule file of --exclude-from) shows it went on, or is not known, so it counts as no stop. So does any line with
    an OUT_FAIL reason: the search failed to write what it found, so it read an operand."""
    for ln in own:
        if OUT_FAIL.search(ln):
            return False
        m = plan.FILE_FAIL.fullmatch(ln)
        if m and (not any(_may_name(w, m.group(1)) for w in pats) or any(_may_name(o, m.group(1), True) for o in ops)):
            return False
    return bool(own)


def _may_name(word, path, under=False):
    """Whether the word word of a command (its quotes taken off) can name the path path that an error line shows, or
    with under a file under it: each shell expansion in it (EXPANDS: `$PWD`, `${x}`, a glob, a brace, `~`) can stand
    for any text, as the shell, not the word, gives the path."""
    rx = "[^\n]*".join(re.escape(s) for s in plan.EXPANDS.split(word.rstrip("/") if under else word))
    return re.fullmatch(rx + ("(?:/[^\n]*)?" if under else ""), path) is not None
