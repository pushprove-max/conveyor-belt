# SPDX-License-Identifier: Apache-2.0
"""The benefit hold of the pick (BENEFIT, lib/pick.sh): benefitwait() of an issue is true when its text says no live
case is known or the gain was not measured, names no risk it guards against, and no `Benefit approved:` line the
owner put there releases it. Each function has the name of the jq function it stands for; each pattern is that jq's,
with <<name>> where the jq puts \\(name)."""
import os
import re
import subprocess

from .facts import CODE
from .jqv import gsub, rx, test

D = {"benefitrisk": "security|compliance|data[- ]loss|silent(ly)? fall[- ]?back|fail[- ]loud",
     "benefitaux": "am|is|are|was|were|be|been|being|can|could|may|might|must|will|would|shall|should|do|does|did|has|have|had",
     "benefitguardverb": "(prevent|avoid)(s|ed)?|(guard|stop|block)s|guarded|stopped|blocked|fix(es|ed)",
     "benefitguardnow": "prevents?|avoids?|guards?|stops?|blocks?|fix(es)?",
     "benefitcond": "when|if|unless|because|while|whereas|although|though",
     "benefitprep": "during|in|on|for|from|at|across|after|before|under|within|through",
     "benefitdet": "a|an|the|its|their|our|your|her|my", "benefitpronoun": "we|it|they|you|he|she|i",
     "benefitadverb": "sometimes|often|still|always|ever|also|just|seldom|already|today|tonight|tomorrow|yesterday|now|again|later|soon|yet|too|anyway|[a-z]+ly",
     "benefitword": "[A-Z][[:alpha:]-]*( [[:alpha:]-]+){0,2}"}


def T(s):
    """The pattern s with each <<name>> as D has it."""
    return re.sub(r"<<(\w+)>>", lambda m: D[m[1]], s)


D["benefitverb"] = T("<<benefitaux>>|stays?|stayed|remains?|remained|happens?|happened|occurs?|occurred|follows?|followed|results?|"
                     "resulted|leads?|led|causes?|caused|becomes?|became|gets?|got|goes|went|comes?|came|persists?|persisted|continues?|"
                     "continued|starts?|started|begins?|began|exists?|existed|appears?|appeared|arises?|arose|recurs?|recurred")
D["benefitwithout"] = r"\b(without|unrelated|irrelevant|independent|regardless)\b"
D["benefitsubject"] =T("<<benefitdet>>|any|this|these|those|his|<<benefitpronoun>>")
D["benefitdeny"] = r"(^|[^[:alnum:]_])(_+(no|not|never|none|nothing|nor|neither|cannot)_+|(no|not|never|none|nothing|nor|neither|cannot))($|[^[:alnum:]_])|n[^[:alnum:][:space:]_]t_*($|[^[:alnum:]_])"
D["benefitblock"] = r"\n|$|([-*+]|[0-9]+[.)]|#{1,6})([ \t]|$)|[>|]|```|~~~|(-{3,}|\*{3,}|_{3,})[ \t]*(\n|$)"
D["benefitwrap"] = T(r"\n(?![ \t]*(<<benefitblock>>))")
D["benefitlabel"] = T(r"<<benefitword>>:|\*\*<<benefitword>>:\*\*")
D["benefitguardhead"] = T(r"\b((<<benefitguardnow>>)|guards?(\s+against|:(\*\*)?))\s+((a|an|any|the|its)\s+)?(<<benefitrisk>>)")
D["benefitguard"] = T(r"<<benefitguardhead>>(\s+risks?)?"
                      r"(\s+(caused|followed|led)\s+by(\s+[a-z0-9-]+([a-z0-9-]+)*)+)?((\s*,\s*|\s*,?\s+(and|or)\s+)((a|an|any|the|its)\s+)?"
                      r"(<<benefitrisk>>)(\s+risks?)?(\s+(caused|followed|led)\s+by(\s+[a-z0-9-]+([a-z0-9-]+)*)+)?)*(\s+(<<benefitprep>>)"
                      r"(\s+[a-z0-9-]+([a-z0-9-]+)*)+)?\s*$")
D["benefitmodal"] = "can|could|may|might|must|will|would|shall|should"
D["benefitbutclaim"] = T(r"[^,]*,\s*(<<benefitpronoun>>)\b|\s*(<<benefitpronoun>>)\s+(<<benefitmodal>>)\s+(<<benefitpronoun>>)\b")
D["benefitharmend"] = T(r"\b(\s+(<<benefitadverb>>)\b)*(\s+(<<benefitprep>>)(\s+(?!(<<benefitverb>>)\b)[a-z0-9-]+)+)?[^[:alnum:]]*$")
D["benefitharm"] = T(r"^\s*while\b.*\b(causes?|caused|causing|leads?\s+to|led\s+to|results?\s+in|resulted\s+in)\s+((a|an|any|the|its)\s+)?"
                     r"(<<benefitrisk>>)(\s+risks?)?<<benefitharmend>>|^\s*while\s+((a|an|any|the|its)\s+)?(<<benefitrisk>>)(\s+risks?)?(\s+(<<benefitprep>>)"
                     r"(\s+(?!(<<benefitverb>>)\b)[a-z0-9-]+)+)?(\s+(<<benefitaux>>|<<benefitadverb>>))*\s+"
                     r"(occur(s|red)?|happen(s|ed)?|recur(s|red)?|arises?|arose|persist(s|ed)?|exists?|possible|likely)<<benefitharmend>>")
JOIN = T(r"^\s*(,|\b(and|or)\b)\s*(nor\s+)?((a|an|any|the|its)\s+)?(<<benefitrisk>>)(\s+risks?)?(\s+(caused|followed|led)\s+by"
         r"(\s+(?!(<<benefitverb>>)\b)[a-z0-9-]+){1,5})?(\s+(<<benefitprep>>)(\s+(?!(<<benefitverb>>)\b)[a-z0-9-]+){1,5})?"
         r"(\s+(that|which|who|whom|whose|where)((\s+((<<benefitaux>>|not|never|cannot)\b|\s+[a-z]+n[^[:alnum:][:space:]_]t\b))*"
         r"(\s+(?!(<<benefitaux>>)\b)(<<benefitverb>>)\b)?(\s+(?!(<<benefitverb>>)\b)[a-z0-9-]+)*|(\s+(?!((<<benefitverb>>|"
         r"<<benefitguardverb>>|not|never|cannot)\b|[a-z]+n[^[:alnum:][:space:]_]t\b))[a-z0-9-]+)+((\s+((<<benefitaux>>|not|never|cannot)\b|"
         r"\s+[a-z]+n[^[:alnum:][:space:]_]t\b))+(\s+(?!(<<benefitaux>>)\b)(<<benefitverb>>)\b)?|\s+(?!(<<benefitaux>>)\b)(<<benefitverb>>)\b)"
         r"(\s+(<<benefitadverb>>)\b)*(\s+(<<benefitprep>>)(\s+(?!(<<benefitverb>>)\b)[a-z0-9-]+){1,5})?))?\s*$")
DENY3 = T(r"^\s*((,|\b(and|or|<<benefitcond>>)\b)\s*)?((a|an|any|the|its|this|that)\s+([a-z-]+\s+)?)?(<<benefitrisk>>)(\s+[a-z]+){0,2}\s+"
          r"(that|which|who|whom|whose|where)\b(?!(\s+(<<benefitadverb>>)\b)*\s+(((<<benefitverb>>)\s+(not|never)|[a-z]+n[^[:alnum:][:space:]_]t|"
          r"cannot)\b))(?!\s+((<<benefitdet>>)\s+(?!((<<benefitverb>>|not|never|cannot)\b|[a-z]+n[^[:alnum:][:space:]_]t\b))[a-z-]+|"
          r"(<<benefitpronoun>>))\s+((do|does|did|can|could|will|would|may|might|must|shall|should)\s+(not|never)|(?!(is|are|was|were|has|have|"
          r"had)n)[a-z]+n[^[:alnum:][:space:]_]t|cannot)\s+[a-z-]+\s+(?!(<<benefitsubject>>|<<benefitprep>>)\b)[a-z-]+).*\s"
          r"(?!(that|which|who|whom|whose|where)\b)[a-z-]+\s+(((<<benefitverb>>)\s+(not|never)|[a-z]+n[^[:alnum:][:space:]_]t|cannot)\b)"
          r"(\s+(?!(<<benefitverb>>)\b)\S+)*(\s+(that|which|who|whom|whose|where)\b.*)?\s*$")
FILING = os.path.join(CODE, "foreman", "filing-cause.sh")


def marked(t):
    """benefitmarked() of lib/benefit.sh for one text: t as unfenced() (foreman/filing-cause.sh, the one reader of
    code fences) marks it, \\u0001 before each line in a block and \\u0002 before its opening fence. The text and the
    answer lose their last line breaks, as the shell's command substitutions take them. The text goes on stdin, never
    in the arguments, which any local account can read (ps): an issue body can be private."""
    return subprocess.run(["bash", "-c", '. "$1" && unfenced 0 "" "$(cat)" 1', "_", FILING], input=t,
                          capture_output=True, text=True, check=True).stdout.rstrip("\n")


def fenced(t, split):
    """benefitfenced($split): the marked text t without its marks (with split, a blank line after each opening
    fence, and blank lines in a block unmarked)."""
    out = []
    for ln in t.split("\n"):
        if ln.startswith("\u0002"):
            out.append(ln[1:] + ("\n" if split else ""))
        elif split and test(ln, "^\u0001[ \t]*$"):
            out.append(ln[1:])
        else:
            out.append(ln)
    return "\n".join(out)


def carries(s):
    return test(s, D["benefitdeny"], "i") or test(s, D["benefitwithout"], "i")


def unchanged(s):
    return test(s, T(r"(<<benefitrisk>>)(\s+[a-z]+){0,3}\s+(is|are|was|were|stays?|stayed|remains?|remained)\s+([a-z]+\s+)?"
                     r"(unaffected|untouched|unchanged|unrelated|irrelevant)\b"), "i") \
        or test(s, T(r"\b(leaves?|keeps?)\s+((the|its)\s+)?(<<benefitrisk>>)(\s+[a-z]+){0,3}\s+(unaffected|untouched|unchanged)\b"), "i")


def quote(d):
    """benefitquote: a quoted part as the risks it names, else a mark of none."""
    c = d["c"]
    ms = [] if carries(c) or unchanged(c) else [m[0] for m in rx(D["benefitrisk"], "i").finditer(c)]
    return f" {' '.join(ms)} " if ms else "  "


def escaped(d):
    e = d["e"]
    return "\u0004" if ord(e[0]) in (34, 39, 8216, 8217, 8220, 8221) else e


def pairs(s):
    """benefitpairs: each code span and each quoted part as the risks it names; quote marks inside words kept."""
    s = gsub(s, T(r"(?<c>(?<!`)(?<t>`+)(?!`)([^\n]|<<benefitwrap>>)*?(?<!`)\k<t>(?!`))"), quote)
    s = gsub(s, r"\\(?<e>.)", escaped)
    s = gsub(s, "(?<=[\\(\\[])[\"'“”‘’](?=[\\)\\]])", "")
    s = gsub(s, "(?<=[[:alnum:]])['’](?=[[:alnum:]])", "")
    for o, e, b in (("“", "”", ""), ('"', '"', ""), ("‘", "’", ""), ("'", "'", "(?<![[:alnum:]])")):
        s = gsub(s, T(f"{b}(?<c>{o}([^{o}{e}\\n]|<<benefitwrap>>)*{e})"), quote)
    return gsub(s, "(?<=[sS])['’](?=[ \\t]+[[:alpha:]])","")


def splits(s, p, flags=""):
    return rx(p, flags).split(s) if not rx(p, flags).groups else _split(s, rx(p, flags))


def _split(s, r):
    out, at = [], 0
    for m in r.finditer(s):
        out.append(s[at:m.start()])
        at = m.end()
    return [*out, s[at:]]


def parts(b, split):
    """benefitparts($split): the text's clauses, each with the ones that only add a risk to it joined to it."""
    s = fenced(b, split)
    s = gsub(s, r"(?<h>(^|\n)[ \t]*#{1,6}([ \t][^\n]*)?)(?=\n)", lambda d: d["h"] + "\n")
    s = gsub(s, T(r"(?<l>(^|\n)[ \t]*(<<benefitlabel>>)[^\n]*)(?=\n[ \t]*(<<benefitlabel>>))"), lambda d: d["l"] + "\n")
    s = gsub(s, T(r"\n(?![ \t]*(<<benefitblock>>|\*\*<<benefitword>>:\*\*))(?:(?<![.;!?]\n)|(?![ \t]*<<benefitword>>:))"), " ")
    s = gsub(s, "\u0001", "")
    s = pairs(s)
    out = []
    for sent in _split(s, rx(r"[.;!?\n]|\bbut\b(?!\s+because\b)", "i")):
        acc = []
        for x in _split(gsub(sent, T(r"(?<s>\b(<<benefitcond>>)\b|,|\b(and|or)\b)"), lambda d: "\u0001" + d["s"], "i"), rx("\u0001")):
            if acc and test(x, JOIN, "i"):
                if len(acc) > 1 and test(acc[-1], r"^\s*,\s*$"):
                    c = acc.pop()
                    acc[-1] += c + x
                else:
                    acc[-1] += x
            else:
                acc.append(x)
        out.append(acc)
    return out


def denies(s):
    if test(s, T(r"(<<benefitdeny>>).*(<<benefitrisk>>)"), "i") \
            or test(s, T(r"(<<benefitrisk>>)((?!\b(that|which|who|whom|whose|where)\b).)*(<<benefitdeny>>)"), "i") or test(s, DENY3, "i"):
        return True
    w = _split(s, rx(D["benefitwithout"], "i"))
    if test(" ".join(w[1:]), T(r"(<<benefitrisk>>)|\brisks?\b"), "i"):  # the guard before `without` counts: is it asked?
        if not test(w[0], T(r"^((?!\b(whether|how|why)\b).)*<<benefitguard>>"), "i"):
            return True
    elif test(w[0], T(r"^((?!<<benefitguardhead>>).)*\b(whether|how|why)\b.*<<benefitguardhead>>"), "i"):
        return True
    return unchanged(s)


def kind(s):
    s = re.sub(r"^\s+", "", s, count=1)
    if s.startswith(","):
        return "comma"
    if test(s, r"^and\b", "i"):
        return "and"
    if test(s, r"^or\b", "i"):
        return "or"
    return "reason" if test(s, r"^(unless|because|while|whereas|although|though)\b", "i") else "other"


def quoted(s):
    return re.search("[`\"'“”‘’\u0004]", s) is not None


def inside(t, r, s):
    """benefitinside($r; $s): the clause t, before the reason clause r, keeps it inside what it denies."""
    t = gsub(t, r"(?<![[:alnum:]])[*_]+|[*_]+(?![[:alnum:]])", "")
    if test(t, r"\b(not|never)\s*$", "i") and not test(t, T(r"\b(<<benefitverb>>)\s+(not|never)\s*$"), "i"):
        return True
    if test(s, T("\u0002" + r"\s*because\b((?!\bbecause\b).)*\bbut\s+because\b(?!<<benefitbutclaim>>)"), "i"):
        return True
    if test(r, r"^\s*while\b", "i") and not test(gsub(r, "[’]|(?<=[sS])'(?![[:alnum:]])", ""), D["benefitharm"], "i") and test(t, r"\beven\s*$", "i"):
        return True
    return (not test(r, r"^\s*because\b", "i") or quoted(s)) and test(t, T(r"\b(that|which|who|whom|whose|where)\b((?!(<<benefitdeny>>)).)*$"), "i")


def riskkey(s):
    """benefitriskkey: one key for each spelling of a risk word."""
    return re.sub("^silently", "silent", re.sub("[^a-z]", "", s.lower()))


def named(ps):
    """benefitnamed: the risks (by riskkey) the clauses name that no denial before them carries over."""
    p = [{"t": x, "k": kind(x)} for x in ps]
    carry, nm = False, []
    for i, x in enumerate(p):
        c = carry and x["k"] != "and" \
            and (x["k"] != "reason" or inside(p[i - 1]["t"], x["t"], "".join(y["t"] for y in p[:i]) + "\u0002" + "".join(y["t"] for y in p[i:]))) \
            and (x["k"] != "comma" or next((y["k"] for y in p[i + 1:] if y["k"] != "comma"), None) == "or")
        if not c and test(x["t"], D["benefitrisk"], "i") and not denies(x["t"]):
            w = _split(x["t"], rx(D["benefitwithout"], "i"))
            s = w[0]
            if test(" ".join(w[1:]), T(r"(<<benefitrisk>>)|\brisks?\b"), "i"):  # free only by its guard: the guard's risks
                g = rx(D["benefitguard"], "i").search(s)
                s = g[0] if g else ""
            nm += [riskkey(m[0]) for m in rx(D["benefitrisk"], "i").finditer(s)]
        carry = c or carries(x["t"])
    return nm


def benefitwait(x):
    """benefitwait of the issue x."""
    ls = re.split(r"\r?\n", x.get("body") or "")
    b = gsub("\n".join(y for y in ls if not re.match("^(Visible change|Benefit) approved:", y)), "[\u0000-\u0003]", " ")
    if not test(b, r"no live cases? (is |are |was |were )?known|\b(not|never) (been )?measured", "i"):
        return False
    b = marked(b)
    joined = {k for p in parts(b, False) for k in named(p)}
    if any(k in joined for p in parts(b, True) for k in named(p)):
        return False
    return not (x.get("benefitYes") is True and any(y.startswith("Benefit approved:") for y in ls))
