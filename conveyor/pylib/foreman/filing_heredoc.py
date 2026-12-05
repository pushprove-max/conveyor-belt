# SPDX-License-Identifier: Apache-2.0
"""The here-document bodies of a Bash command, for filing_plan._tokens: where they end and the commands Bash runs in
them (heredocs), so the gates count a file as opened when Bash may open it, and never for literal body text."""
import re


def heredocs(cmd, j, docs):
    """(the index in the Bash command cmd after the bodies, from cmd[j] (a line's start), of the here-documents docs, each
    (its delimiter, its quotes taken off; whether it was written with no quote; whether its operator is `<<-`, which
    takes the tabs off each line's start), in order; the commands to read in them: of each body whose delimiter has no
    quote, the text of each command substitution (subs), as Bash runs those there and nothing else). A body with no
    delimiter line runs to the command's end. A delimiter with a line break in it (as _tokens gives one whose text it
    cannot know, `$'E\\tF'`) stops it at that body's start: the rest of the command, that body too, is read as commands
    whole and loose, so a file it names counts as opened, never the other way round."""
    runs, n = [], len(cmd)
    for d, plain, tabs in docs:
        if "\n" in d:
            return n, runs + [cmd[j:], loose(cmd[j:])]
        start = j
        while j < n:
            e = cmd.find("\n", j)
            e = n if e < 0 else e
            line, j = cmd[j:e], e + 1
            if (line.lstrip("\t") if tabs else line) == d:
                break
        if plain:  # the body, with its delimiter line: an unquoted word holds no `$(` or backquote (_tokens)
            runs += subs(cmd[start:j])
    return min(j, n), runs


def loose(text):
    """text with each quote, backslash and `#` made a blank and each `<` set apart, for a part of a command whose quotes
    the reader cannot place: no quote, comment or here-document in it can hide a redirection or file name after it,
    so a file it names counts as opened, never the other way round."""
    return re.sub(r"[\"'\\#]", " ", text).replace("<", " < ")


def subs(body):
    """The text of each command substitution in body, the body of a here-document whose delimiter has no quote, as
    Bash reads it there: a backslash quotes the next character; a `$(` runs to its own `)` (_close), a backquote to the
    next one with no backslash before it, its `\\\\`, `\\$` and `\\`` taken as the character after the backslash. The
    text around them is no command. A `$(` with no `)` found (_close) is read to the end whole and loose."""
    runs, i, n = [], 0, len(body)
    while i < n:
        if body[i] == "\\":
            i += 2
        elif body.startswith("$(", i):
            e = _close(body, i + 2)
            runs += [body[i + 2:e]] if e < n else [body[i + 2:], loose(body[i + 2:])]
            i = e + 1
        elif body[i] == "`":
            e = _tick(body, i + 1)
            runs.append(re.sub(r"\\([\\$`])", r"\1", body[i + 1:e]))
            i = e + 1
        else:
            i += 1
    return runs


def _tick(s, i):
    """The index in s of the first backquote from s[i] with no backslash before it; len(s) when there is none."""
    while i < len(s) and s[i] != "`":
        i += 2 if s[i] == "\\" else 1
    return min(i, len(s))


def _close(s, i):
    """The index in s of the `)` that closes the `$(` just before s[i], past quotes, backquotes, comments and nested
    parentheses; len(s), so all the rest is read as commands, when none is found or the text to it holds a `case` word
    or a `<<` (not a here-string's `<<<`) outside quotes, backquotes and comments, where a `)` (a case pattern's, a here-document body's) can close
    nothing. A quoted `case` or `<<` is text, so it changes nothing: each quoted span stands as `_` in the text read
    (bare), a word character, so `x'y'case` is no `case` word either."""
    depth, n, start, bare = 1, len(s), i, []
    while i < n:
        c, k = s[i], i
        if c == "\\":
            i += 1
        elif c == "'":
            i = n if (e := s.find("'", i + 1)) < 0 else e
        elif c == '"':
            i = dquote(s, i + 1)
        elif c == "`":
            i = _tick(s, i + 1)
        elif c == "#" and (i == start or s[i - 1] in " \t\n;&|()"):
            i = n if (e := s.find("\n", i)) < 0 else e - 1
        elif c in "()":
            depth += 1 if c == "(" else -1
            if not depth:
                break
        bare.append(c if i == k else "_")
        i += 1
    i = min(i, n)
    return n if re.search(r"(?<![\w-])case(?![\w-])|(?<!<)<<(?!<)", "".join(bare)) else i


def dquote(s, i):
    """The index in s of the `"` that closes the double quote opened just before s[i], past a backslash's character and
    each `$(...)` and backquoted command in it; len(s) when there is none."""
    while i < len(s) and s[i] != '"':
        if s[i] == "\\":
            i += 2
        elif s.startswith("$(", i):
            i = _close(s, i + 2) + 1
        elif s[i] == "`":
            i = _tick(s, i + 1) + 1
        else:
            i += 1
    return min(i, len(s))
