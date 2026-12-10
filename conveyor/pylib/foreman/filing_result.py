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
# and exits 1 when none matches). PWD: the words of a pwd that always exits 0 (any other word is an error, exit 2).
SAYS_WHY = {"cat", "head", "tail", "sed", "grep", "egrep", "fgrep", "rg"}
PWD = (["pwd"], ["pwd", "-L"], ["pwd", "-P"])
# CAT_OPT: an option of cat that only changes how it shows text; CAT_NUMBER: one of them that starts each line of text
# it prints with a line number (-n; -b each line that is not empty), so no line of text is a FAIL_LINE.
CAT_OPT = re.compile(r"-[AbeEnstTuv]+|--(?:number|number-nonblank|show-all|show-ends|show-nonprinting|show-tabs"
                     r"|squeeze-blank)")
CAT_NUMBER = re.compile(r"-[AbeEnstTuv]*[bn][AbeEnstTuv]*|--number(?:-nonblank)?")
# SAID: the file name, group 1, in a FILE_FAIL's file part, as each OPENERS word writes it: bare, in single quotes
# (coreutils quotes a name with a space), after `can't read ` (sed), in `cannot open '<name>' for reading` (head, tail).
SAID = {"": re.compile(r"(.+)"), "'": re.compile(r"'([^']+)'"), "sed": re.compile(r"can't read (.+)"),
        "head": re.compile(r"cannot open '([^']+)' for reading"), "tail": re.compile(r"cannot open '([^']+)' for reading")}
# LOCALE: a setting before a command that keeps its error lines in English whatever the shell set before it: LC_ALL
# (it overrides LANG and each other LC_ variable) to C or POSIX (GNU gettext skips LANGUAGE only in the C locale, so
# C.UTF-8 may still translate). LANG, LC_MESSAGES or LC_TIME do not: an exported LC_ALL or LANGUAGE overrides them.
LOCALE = re.compile(r"LC_ALL=(?:C|POSIX)")
# LOCALE_NAME: a word that names a variable which sets the language of error lines; an earlier command of the call
# with one (`export LC_ALL=de_DE.UTF-8`) may make a later search write its errors in another language.
LOCALE_NAME = re.compile(r"\b(?:LANG|LANGUAGE|LC_[A-Z]+)\b")
# OUT_FAIL: a reason, anywhere in an error line, that a search could not write its output (`grep: write error: No
# space left on device` for `>/dev/full`): it wrote, so it was past its pattern and options (stopped). A pattern
# that only quotes one makes the gate refuse more, never less.
OUT_FAIL = re.compile(r"write error|No space left on device|Broken pipe|File too large|Disk quota exceeded")
# STOP_WHY: the whole text after `<search>: ` of an English error line of a search that stopped on its pattern or
# options before it read any operand (grep's regex and getopt errors, rg's regex, flag and glob errors). Any other
# text, a translated one (`Datei oder Verzeichnis nicht gefunden`) or a warning too, is not known to be a stop. Each
# part a command's words can fill (an option, a matcher, a glob) holds no `: `, and each reason after it is written
# out, so a file error on an operand whose name starts like a stop (`Unmatched [draft].txt: <translated reason>`) never
# matches whole.
STOP_WHY = re.compile(r"Unmatched (?:\[(?:, \[\^, \[:, \[\., or \[=)?|\( or \\\(|\) or \\\)|\\\{)"
                      r"|Invalid (?:regular expression|collation character|character class name|back reference"
                      r"|content of \\\{\\\}|range end|preceding regular expression)"
                      r"|Trailing backslash|Premature end of regular expression|Regular expression too big"
                      r"|invalid option -- '[^:\n]'|unrecognized option '[^'\n: ]*'|option requires an argument -- '[^:\n]'"
                      r"|option '[^'\n: ]*' (?:requires an argument|doesn't allow an argument"
                      r"|is ambiguous(?:; possibilities:(?: '[^'\n: ]*')+)?)"
                      r"|invalid context length argument|invalid matcher [a-z]+|conflicting matchers specified"
                      r"|invalid max count|regex parse error:|error parsing flag --[a-z0-9-]+: value is not a valid number: "
                      r"[a-z ]+|error parsing glob '[^\n]*': (?:unclosed character class; missing '\]'"
                      r"|unclosed alternate group; missing '\}'|unopened alternate group; missing '\{'"
                      r"|nested alternate groups are not allowed|invalid range; '.' > '.'|dangling '\\\\'"
                      r"|invalid use of \*\*; must be one path component)|unrecognized flag -[^\s:]+")


def no_exit_2(words):
    """Whether the command of words words never exits 2, a `{` that opens a group before it not counted: the `}` that
    closes one; Bash's own echo, true or `:` with any words; a pwd with no word but -L or -P; a printf whose format is
    written out and starts with no `-` (an option error, or a printf with no format, exits 2). Any other command, a
    prefix (`X=1 true`) too, may."""
    w = words[1:] if words[:1] == ["{"] else words
    return w in ([], ["}"], *PWD) or w[0] in ("echo", "true", ":") or (
        w[0] == "printf" and len(w) > 1 and not w[1].startswith("-") and not plan.EXPANDS.match(w[1]))


def owned(lines, text, cmds, muted):
    """Whether the FAIL_LINEs lines of text, the output of a failed Bash call (words of each command cmds, output
    redirected or a descriptor closed muted, as filing_plan._commands gives them), can only be the call's own errors,
    not text it printed from a file (a mockup line `grep: big.html: No such file or directory`). Its errors must reach
    the result (not muted), and the commands other than those that print no file text and always exit 0 (`true`, `:`
    with any words, a PWD) must be either:
    - each a `cat` with a CAT_NUMBER option and no option but CAT_OPT ones: each line of text it prints starts with
      a number, so each FAIL_LINE is its error; or
    - each a bare `cat` with no option, while each line of text after the exit is a whole FILE_FAIL of cat about
      another of their operands: a cat prints each file it reads whole, so a file it read shows only such lines,
      one an operand, and that is too small for a mockup; or
    - one SAYS_WHY command by its bare name, its errors not hidden (silenced), with one FAIL_LINE, or a grep, egrep
      or fgrep with any number whose each line of text starts with a file name (_prefixed): it exits other than 0
      only after an error line, so a lone FAIL_LINE is that error; a sed only with no `q` and no script file (-f).
    Any other call is not judged: with two or more lines of a search, a printed one is not told from the error (both
    files of `grep -h -F 'grep:' big.html missing.txt` missing show the same); another command may exit other than 0
    with no error (`cat f; exit 1`, an awk `exit 1`, `head f && grep -q x g`, `pwd --bad`) or write its errors in
    another shape (`/usr/bin/grep: f: ...`)."""
    run = [w for w in cmds if not (w in PWD or w[0] in ("true", ":"))]
    if muted or not lines or not run:
        return False
    if all(w[0] == "cat" and _numbered(w[1:]) for w in run):
        return True
    if all(w[0] == "cat" and all(a == "--" or not a.startswith("-") for a in w[1:]) for w in run):
        ops, m = [a for w in run for a in w[1:] if a != "--"], plan.FAILED.match(text)
        said = [plan.FILE_FAIL.fullmatch(ln) for ln in text[m.end():].rstrip("\n").split("\n")] if m else [None]
        files = [s.group(1) for s in said if s and s.group().startswith("cat: ")]
        if len(files) == len(said) == len(set(files)) and set(files) <= set(ops):
            return True
    if len(run) != 1 or run[0][0] not in SAYS_WHY:
        return False
    head, words = run[0][0], run[0][1:]
    if head in plan.SEARCH and silenced(head, words):
        return False
    if len(lines) != 1:
        return head in plan.SEARCH_KIN and head != "rg" and _prefixed(words)
    if head == "sed":
        return not any("q" in a.lower() for a in words) and not _flagged(words, "f", ("--file",))
    return not (head == "rg" and any(a in ("--passthru", "--passthrough") for a in words))


def said(ln):
    """The file names, as written in it, that the line ln says could not be read: none unless it is a whole FILE_FAIL;
    then its file part in each shape (SAID) its OPENERS word may write it in, read whole, so `grep: missing big.html:
    No such file or directory` names `missing big.html` and never big.html. A line in the own shape of its word (head,
    tail, sed) has that one reading: they write no name bare there. A line may have two readings (`'big.html'`
    bare or quoted): the caller names a file only when it is the one reading that a word of the command may name (named)."""
    m = plan.FILE_FAIL.fullmatch(ln)
    if not m:
        return set()
    head = ln.split(":", 1)[0]
    if head in SAID and (s := SAID[head].fullmatch(m.group(1))):
        return {s.group(1)}
    return {s.group(1) for k in ("", "'") if (s := SAID[k].fullmatch(m.group(1)))}


def named(ps, lines, words):
    """The paths of ps that a line of lines names (said) as its only reading that a word of words, the words of the
    command, may name (_may_name: an expansion in a word can stand for any text): a line with two readings that are
    both words (`grep: 'big.html': ...` with operands big.html and `'big.html'`, or `${x:-"'big.html'"}`, which Bash
    makes `'big.html'`) is not known to name either, so it names none."""
    return {p for p in ps if any({r for r in said(ln) if any(_may_name(w, r) for w in words)} == {p} for ln in lines)}


def searched_bare(words, head, before=()):
    """Whether the command of words words runs the search word head by its bare name, first in it after a `{` and any
    LOCALE settings, so its errors start with `head:` in English: a path (`/usr/bin/grep`), another command before it
    (`env grep`) or any other setting (a language that translates its errors) may write them in another shape. With no
    LOCALE setting, no word of the commands before (the words of each command of the call before it) may name a
    LOCALE_NAME variable, as one may have set the language its errors are written in."""
    w = words[1:] if words[:1] == ["{"] else words
    pinned = False
    while w and LOCALE.fullmatch(w[0]):
        w, pinned = w[1:], True
    return w[:1] == [head] and (pinned or not any(LOCALE_NAME.search(a) for c in before for a in c))


def _numbered(words):
    """Whether the words words of a cat hold a CAT_NUMBER option and no option but CAT_OPT ones before any `--`."""
    opts = []
    for a in words:
        if a == "--":
            break
        if a.startswith("-"):
            opts.append(a)
    return all(CAT_OPT.fullmatch(a) for a in opts) and any(CAT_NUMBER.fullmatch(a) for a in opts)


def _prefixed(words):
    """Whether each line of text a grep of words words prints starts with the name of a file it searched and `:`, `-`
    or a NUL, so no such line starts with an OPENERS word and `: ` as a FAIL_LINE does: two or more operands, each
    one written out (no EXPANDS), with no `:` or line break in it and no OPENERS word, none `-` (standard input, whose
    --label may be any text); and no -h or --no-filename, which leave the names out, no -z or --null-data, whose
    lines of text may hold a line break, and no --group-separator, a line of any text with no file name."""
    _files, ops, _pats = plan._searched(plan.SEARCH["grep"], words)
    return len(ops) >= 2 and not _flagged(words, "hz", ("--no-filename", "--null-data", "--group-separator")) and all(
        o != "-" and o not in plan.OPENERS and not re.search(r"[:\n]", o) and not plan.EXPANDS.search(o) for o in ops)


def _flagged(words, short, long_):
    """Whether any word of words is a short option cluster (`-x`, not `--`) that holds a letter of short, or the name
    (before any `=`) of a long option of long_ or a start of one of over two characters, as GNU getopt takes `--no-mess`
    for --no-messages. Any word of that shape counts, a value too, so the gate refuses more, never less."""
    return any((a[:1] == "-" and a[1:2] != "-" and any(c in a for c in short))
               or (a[:2] == "--" and len(n := a.partition("=")[0]) > 2 and any(x.startswith(n) for x in long_))
               for a in words)


def silenced(head, words):
    """Whether the search word head, of a command of words words, writes no error lines: --no-messages or a start of
    it (GNU grep takes `--no-mess`), or grep's -s (alone or in a cluster of short options) (_flagged)."""
    return _flagged(words, "" if head == "rg" else "s", ("--no-messages",))


def stopped(own, ops, pats):
    """Whether a search with operands ops and pattern files pats (as written), whose own error lines are own, stopped
    before it read any operand: it has an error line, and each is an English bad pattern or option (STOP_WHY) or a
    whole FILE_FAIL about one of pats that is no operand. One about an operand, a file under one, or any other file
    (a rule file of --exclude-from) shows it went on, or is not known, so it counts as no stop. So does any line with
    an OUT_FAIL reason: the search failed to write what it found, so it read an operand; and any other line (a
    translated error on an operand, `grep: missing.txt: Datei oder Verzeichnis nicht gefunden`, from a language the
    shell set before the call), as it is not known to be a stop. No search with an operand that may name a path with a
    line break (one in the word, or any shell expansion, which can stand for any text) stops: an error on such an
    operand is split in two lines, and its first (`grep: Unmatched [` of `$'Unmatched [\\nmissing.txt'`) may read as
    any line above, with the reason on a line of no search."""
    if any("\n" in o or plan.EXPANDS.search(o) for o in ops):
        return False
    for ln in own:
        if OUT_FAIL.search(ln):
            return False
        m = plan.FILE_FAIL.fullmatch(ln)
        if m and (not any(_may_name(w, m.group(1)) for w in pats) or any(_may_name(o, m.group(1), True) for o in ops)):
            return False
        if not m and not STOP_WHY.fullmatch(ln.partition(": ")[2]):
            return False
    return bool(own)


def _may_name(word, path, under=False):
    """Whether the word word of a command (its quotes taken off) can name the path path that an error line shows, or
    with under a file under it: each shell expansion in it (EXPANDS: `$PWD`, `${x}`, a glob, a brace, `~`) can stand
    for any text, as the shell, not the word, gives the path. A word with a `}`, `)` or backquote outside them holds
    an expansion that EXPANDS did not read whole (a nested one: `${x:-${y:-a}}`), so it can stand for any text too.
    So can a word with a bare `$` (no name after it): the gate's reader (filing_plan._tokens(), through _commands())
    gives `$"a"`, and a `$'...'` whose escapes it does not read, as `$` and the text, but Bash may translate the one
    and decodes the escapes of the other."""
    w = word.rstrip("/") if under else word
    parts = plan.EXPANDS.split(w)
    if len(parts) > 1 and any(c in s for s in parts for c in "})`") or "$" in plan.EXPANDS.findall(w):
        return True
    rx = "[^\n]*".join(re.escape(s) for s in parts)
    return re.fullmatch(rx + ("(?:/[^\n]*)?" if under else ""), path) is not None
