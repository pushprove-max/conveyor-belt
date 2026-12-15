# SPDX-License-Identifier: Apache-2.0
"""conveyor/foreman/lib.sh keeps only what bash still calls (issue 2685): each function it defines is called by a bash
file that runs it (a hook that stays bash: waiter.sh, pollwait.sh, units-fetch.sh, rulings.sh, and the engine files
that source lib.sh), or by a lib.sh function such a file calls. Bug it catches: a function whose bash callers were
all ported to Python stays behind as a second copy of its twin in pylib/foreman/common*.py, and the two drift apart
unseen. Run by conveyor/unit/unit.sh when lib.sh changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/foreman/lib.sh
# unit: conveyor/foreman/waiter.sh
# unit: conveyor/foreman/pollwait.sh
import os
import re
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))))
FOREMAN = os.path.join(ROOT, "conveyor/foreman")
# The bash files outside conveyor/foreman/ that source lib.sh. A file that no longer names foreman/lib.sh fails
# test_sources, so a stale entry never counts calls that no longer run.
SOURCERS = ("conveyor/commands/auto.sh", "conveyor/lib/standing.sh", "conveyor/guards/lib/rulings.sh", "hooks/units-fetch.sh")
DEF = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)\(\)\s*\{(.*)$")
# A word in a command's place: after the start of a line, a ; & | ( { ! or `, a $( or a then, do, else, if, while,
# until, trap or exec, and after any VAR=value before it; and before the end of the line, a blank, ; & | ) ` or a
# quote (the end of a bash -c text). A word in an echo's text, a comment or a def line (name followed by "(") is no call.
CALL = r"(?:^|[;&|({!`]|\$\(|\b(?:then|do|else|if|while|until|trap|exec)[ \t])[ \t]*(?:[A-Za-z_][A-Za-z0-9_]*=\S*[ \t]+)*%s(?=$|[\s;&|)`'\"])"


# A quoted text that is bash code: the script of a bash -c or sh -c, or the command of a trap. Any other quoted text,
# and a heredoc's body, is data: a function name in it is no call.
CODEARG = re.compile(r"(?:(?:^|[\s;&|(])(?:ba)?sh[ \t]+-c|(?:^|[\s;&|(])trap)[ \t]*$")
HEREDOC = re.compile(r"<<-?[ \t]*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")


def single(text, i, arg):
    """(the '...' or $'...' at i, as code (unquote) between ; marks when arg, else its newlines alone, the index
    after)."""
    ansi = text[i] == "$"
    j = i + 2 if ansi else i + 1
    start = j
    while j < len(text) and text[j] != "'":
        j += 2 if ansi and text[j] == "\\" else 1
    body = text[start:j]
    return (";" + unquote(body)[0] + ";" if arg and not ansi else "\n" * body.count("\n")), j + 1


def double(text, i, arg):
    """(the "..." at i, as code when arg: the text bash passes on, its \\" a ", read by unquote between ; marks;
    else only its $(...) and `...`, and its newlines, the index after)."""
    out, n = [], len(text)
    i += 1
    while i < n and text[i] != '"':
        if text[i] == "\\":
            esc = text[i + 1:i + 2]
            out.append((esc if esc and esc in '"\\$`' else text[i:i + 2]) if arg else "")
            i += 2
        elif text.startswith("$(", i):
            inner, j = unquote(text, i + 2, True)
            out.append(text[i:j] if arg else ";" + inner + ";")
            i = j
        elif text[i] == "`":
            j = text.find("`", i + 1)
            j = n if j < 0 else j
            out.append(text[i:j + 1] if arg else ";" + unquote(text[i + 1:j])[0] + ";")
            i = j + 1
        else:
            out.append(text[i] if arg or text[i] == "\n" else "")
            i += 1
    return (";" + unquote("".join(out))[0] + ";" if arg else "".join(out)), i + 1


def heredoc(text, i, line):
    """The index after the heredoc body that starts after the newline at i, or None when the line ending there (line:
    the code read so far on it) starts none. The tag is read from the source line, as its quotes are blanked in line."""
    m = HEREDOC.search(text, text.rfind("\n", 0, i) + 1, i) if "<<" in line else None
    if m is None:
        return None
    end = re.compile(r"^\t*" + re.escape(m.group(2)) + r"$", re.MULTILINE).search(text, i + 1)
    return len(text) if end is None else end.end()


def unquote(text, i=0, sub=False):
    """(text from i with its data blanked, the index after it). Single-quoted and $'...' text is data unless CODEARG
    comes before it; in double quotes only a $(...) or `...` is code. A code quote's marks become ; so a call at its
    start is in a command's place. A blanked text keeps its newlines. With sub, it ends at the ) that closes a $(."""
    out, depth, cases = [], 0, 0
    while i < len(text):
        c, line = text[i], "".join(out).rsplit("\n", 1)[-1]
        if c == "\\":
            piece, i = text[i:i + 2], i + 2
        elif c == "'" or text.startswith("$'", i):
            piece, i = single(text, i, CODEARG.search(line))
        elif c == '"':
            piece, i = double(text, i, CODEARG.search(line))
        elif c == "\n" and (j := heredoc(text, i, line)) is not None:
            piece, i = "\n" * text.count("\n", i, j), j
        else:
            fresh = i == 0 or not re.match(r"[\w$-]", text[i - 1])
            word = re.match(r"(case|esac)(?![\w-])", text[i:i + 5]) if fresh else None
            cases += {"case": 1, "esac": -1}[word.group(1)] if word else 0
            if sub and c == ")" and depth == 0 and cases == 0:
                return "".join(out), i + 1
            if not (c == ")" and depth == 0 and cases > 0):  # a case pattern's ) closes no $(
                depth += {"(": 1, ")": -1}.get(c, 0)
            piece, i = c, i + 1
        out.append(piece)
    return "".join(out), i


def uncomment(text):
    """The text less its comments: a line whose first mark is #, and the rest of a line from a blank, #, blank."""
    return "\n".join(re.sub(r"[ \t]#[ \t].*$", "", x) for x in text.split("\n") if not x.lstrip().startswith("#"))


def code(text):
    """The text less its comments and its data (unquote)."""
    return unquote(uncomment(text))[0]


def functions(text):
    """{name: body} of each top-level function of a bash file, and the rest of the file (its code outside them). A
    function's body is the rest of its def line and, unless that line closes its brace, the lines up to the next `}`
    alone on a line."""
    funcs, rest, lines, i = {}, [], text.split("\n"), 0
    while i < len(lines):
        m = DEF.match(lines[i])
        if not m:
            rest.append(lines[i])
            i += 1
            continue
        body = [m.group(2)]
        if m.group(2).count("{") + 1 > m.group(2).count("}"):
            i += 1
            while i < len(lines) and lines[i] != "}":
                body.append(lines[i])
                i += 1
        funcs[m.group(1)] = "\n".join(body)
        i += 1
    return funcs, "\n".join(rest)


def uncalled(lib, callers):
    """The functions of the bash text lib that no caller text calls, by itself or through a lib function it calls,
    sorted. The code of lib outside its functions runs at each source, so its calls count too."""
    funcs, rest = functions(code(lib))
    texts, reached = [rest] + [code(c) for c in callers], set()
    while texts:
        t = texts.pop()
        for n in funcs:
            if n not in reached and re.search(CALL % re.escape(n), t, re.MULTILINE):
                reached.add(n)
                texts.append(funcs[n])
    return sorted(set(funcs) - reached)


def read(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return f.read()


class Uncalled(unittest.TestCase):
    def test_check_finds_a_function_no_bash_calls(self):
        # Bug caught: a check that counts a name in a comment, an echo's text or its own def line as a call, or a
        # function called only by an uncalled one as called, so a dead function stays in lib.sh unseen.
        lib = ("#!/usr/bin/env bash\n# helpers: dead names no caller\nX=$(top)\n"
               "top() { :; }\nkept() {\n  ASK_LIMIT=10 inner \"$1\" || :\n}\ninner() { echo dead; }\n"
               "dead() {\n  under\n}\nunder() { :; }\nhooked() { :; }\nquoted() { :; }\nnamed() { :; }\n")
        callers = ("# dead is named here in a comment\nkept x && trap hooked EXIT\necho \"named in text\"\n",
                   "bash -c '. lib.sh && quoted'\n")
        self.assertEqual(uncalled(lib, callers), ["dead", "named", "under"], f"lib: {lib!r}, callers: {callers!r}")
        self.assertEqual(uncalled(lib, ()), ["dead", "hooked", "inner", "kept", "named", "quoted", "under"],
                         "no callers: only what lib's own top-level code calls is reached")
        self.assertEqual(uncalled("", callers), [], "a lib with no functions")

    def test_quoted_text_is_no_call(self):
        # Bug caught: a name in quoted text bash never runs ('$(waiter_state)' prints itself) or in a heredoc's body
        # counted as a call, so a function with no caller stayed. A quote that is code (bash -c, trap) or a $(...) in
        # double quotes still counts, and an apostrophe in double quotes ("owner's") opens no quote, nor does a case
        # pattern's ) in a $(...) close it (waiter.sh's log line): either lost the calls after it.
        names = ("sq", "ansi", "dq", "here", "sub", "tick", "trapped", "dqc", "after", "cased")
        lib = "".join(f"{n}() {{ :; }}\n" for n in names)
        callers = ("echo '$(sq)'; echo $'x; ansi'\necho \"x; dq\"\ncat <<'EOF'\nhere\nEOF\n",
                   "echo \"the owner's $(sub)\" \"`tick`\"\ntrap 'trapped' EXIT\nbash -c \". x && dqc\"\nafter\n",
                   "echo \"$(case $m in '') echo stop ;; *) echo \"owner's\" ;; esac) at\"\ncased\n")
        self.assertEqual(uncalled(lib, callers), ["ansi", "dq", "here", "sq"], f"lib: {lib!r}, callers: {callers!r}")

    def test_data_quoted_inside_code_is_no_call(self):
        # Bug caught: the script of a bash -c (or a trap's command) kept whole as code, so a name in a quote inside it
        # (: "unused; dqd") counted as a call after its ; mark. A call in that script, after such a quote or in its
        # $(...), still counts. The single-quoted bash -c script's quoted name is the auto.sh proof's case below.
        names = ("dqd", "trapd", "sqc", "dqc", "subc")
        lib = "".join(f"{n}() {{ :; }}\n" for n in names)
        callers = ("bash -c '. x && : \"unused; text\" && sqc' _\n",
                   "bash -c \". x && : \\\"unused; dqd\\\" && : '; dqd' && dqc $(subc)\"\n",
                   "trap 'log \"ended; trapd\"' EXIT\n")
        self.assertEqual(uncalled(lib, callers), ["dqd", "trapd"], f"lib: {lib!r}, callers: {callers!r}")

    def test_proof_quoted_launcher_in_auto_is_no_call(self):
        # Bug caught (the review's proof input): with launcher in auto.sh's bash -c script replaced by
        # : "unused; launcher", nothing calls launcher, yet the check counted it. It reads the real files, as the
        # proof is an edit of auto.sh's own text.
        auto = read("conveyor/commands/auto.sh")
        self.assertIn("&& launcher &&", auto, "auto.sh's bash -c script no longer calls launcher: update this proof")
        callers = [read(p) for p in SOURCERS if p != "conveyor/commands/auto.sh"]
        callers.append(auto.replace("&& launcher &&", '&& : "unused; launcher" &&'))
        self.assertIn("launcher", uncalled(read("conveyor/foreman/lib.sh"), callers),
                      'auto.sh with launcher replaced by : "unused; launcher" in its bash -c script')

    def test_sources(self):
        # Bug caught: a file of SOURCERS that no longer sources lib.sh still counted as a bash caller.
        for p in SOURCERS:
            with self.subTest(file=p):
                self.assertRegex(uncomment(read(p)), r"foreman/lib\.sh", f"{p} no longer names foreman/lib.sh: take it off SOURCERS")

    def test_each_lib_function_has_a_bash_caller(self):
        # This reads the files, as what it checks is which code is there: no behaviour of lib.sh can show it.
        sh = sorted(f for f in os.listdir(FOREMAN) if f.endswith(".sh") and not f.endswith(".test.sh") and f != "lib.sh")
        callers = [read(f"conveyor/foreman/{f}") for f in sh] + [read(p) for p in SOURCERS]
        self.assertIn("waiter.sh", sh)
        self.assertEqual(uncalled(read("conveyor/foreman/lib.sh"), callers), [],
                         "functions of conveyor/foreman/lib.sh that no bash file calls: remove each (its Python twin in "
                         f"pylib/foreman/common*.py is the one copy), callers read: {sh + list(SOURCERS)}")


if __name__ == "__main__":
    unittest.main()
