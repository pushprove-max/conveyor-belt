# SPDX-License-Identifier: Apache-2.0
"""The benefit hold of the pick (BENEFIT, lib/pick.sh): benefitwait() of an issue is true when its text says no live
case is known or the gain was not measured, names no risk it guards against, and no `Benefit approved:` line the
owner put there releases it. Each function has the name of the jq function it stands for; each pattern is that jq's,
with <<name>> where the jq puts \\(name)."""
import re

from .jqv import capture, gsub, rx, test

D = {"benefitrisk": "security|compliance|data[- ]loss|silent(ly)? fall[- ]?back|fail[- ]loud",
     "benefitaux": "am|is|are|was|were|be|been|being|can|could|may|might|must|will|would|shall|should|do|does|did|has|have|had",
     "benefitguardverb": "(prevent|avoid)(s|ed)?|(guard|stop|block)s|guarded|stopped|blocked|fix(es|ed)",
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
D["benefitsubject"] = T("<<benefitdet>>|any|this|these|those|his|<<benefitpronoun>>")
D["benefitdeny"] = r"(^|[^[:alnum:]_])_*(no|not|never|none|nothing|nor|neither|cannot)_*($|[^[:alnum:]_])|n[^[:alnum:][:space:]_]t_*($|[^[:alnum:]_])"
D["benefitblock"] = r"\n|$|([-*+]|[0-9]+[.)]|#{1,6})([ \t]|$)|[>|]|```|~~~|(-{3,}|\*{3,}|_{3,})[ \t]*(\n|$)"
D["benefitwrap"] = T(r"\n(?![ \t]*(<<benefitblock>>))")
D["benefitlabel"] = T(r"<<benefitword>>:|\*\*<<benefitword>>:\*\*")
D["benefitguard"] = T(r"\b(prevents?|guards?(\s+against|:)?|stops?|avoids?|blocks?|fix(es)?)\s+((a|an|any|the|its)\s+)?(<<benefitrisk>>)(\s+risks?)?"
                      r"(\s+(caused|followed|led)\s+by(\s+[a-z0-9-]+([a-z0-9-]+)*)+)?((\s*,\s*|\s*,?\s+(and|or)\s+)((a|an|any|the|its)\s+)?"
                      r"(<<benefitrisk>>)(\s+risks?)?(\s+(caused|followed|led)\s+by(\s+[a-z0-9-]+([a-z0-9-]+)*)+)?)*(\s+(<<benefitprep>>)"
                      r"(\s+[a-z0-9-]+([a-z0-9-]+)*)+)?\s*$")
D["benefitbutclaim"] = T(r"[^,]*,\s*(<<benefitpronoun>>)\b|\s*(<<benefitpronoun>>)\s+(<<benefitaux>>)\s+(<<benefitpronoun>>)\b")
D["benefitharm"] = T(r"^\s*while\b.*\b(causes?|caused|causing|leads?\s+to|led\s+to|results?\s+in|resulted\s+in)\s+((a|an|any|the|its)\s+)?"
                     r"(<<benefitrisk>>)\b|^\s*while\s+((a|an|any|the|its)\s+)?(<<benefitrisk>>)(\s+risks?)?(\s+(<<benefitprep>>)"
                     r"(\s+(?!(<<benefitverb>>)\b)[a-z0-9-]+){1,5})?(\s+(<<benefitaux>>|<<benefitadverb>>))*\s+"
                     r"(occur(s|red)?|happen(s|ed)?|recur(s|red)?|arises?|arose|persist(s|ed)?|exists?|possible|likely)\b")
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
BULLET = re.compile(r"([-*+]|[0-9]{1,9}[.)]) +")


def tabs(s):
    """benefittabs: the line with the tabs of its list marks as spaces to the next stop of 4."""
    c = capture(s, r"^(?<p>[ \t]*(([-*+]|[0-9]{1,9}[.)])[ \t]+)*)(?<r>.*)$")
    if c is None:
        return s
    out = ""
    for h in c["p"]:
        out += " " * (4 - len(out) % 4) if h == "\t" else h
    return out + c["r"]


def fenced(t, split):
    """benefitfenced($split): each line in a fenced code block marked with \\u0001 (with split, a blank line after
    each opening fence, and blank lines in a block kept)."""
    st = {"o": [], "f": None, "w": 0, "m": []}
    for ln in t.split("\n"):
        e = tabs(ln)
        i = len(capture(e, "^(?<i> *)")["i"])
        b = test(e, r"^[ \t]*$")
        if st["f"] is not None and not b and i < st["w"]:
            st["f"] = None
        if st["f"] is None:
            opened(st, ln, e, i, b, split)
        else:
            c = capture(e[st["w"]:], r"^ {0,3}(?<m>`{3,}|~{3,})[ \t]*$")
            if c is not None and c["m"][:1] == st["f"][:1] and len(c["m"]) >= len(st["f"]):
                st["o"].append(ln)
                st["f"] = None
            elif b and split:
                st["o"].append(ln)
            else:
                st["o"].append("\u0001" + ln)
    return "\n".join(st["o"])


def opened(st, ln, e, i, b, split):
    c = capture(e, r"^(?<p> *(([-*+]|[0-9]{1,9}[.)]) +)*)(?<m>`{3,}|~{3,})(?<r>.*)$")
    st["o"].append(ln)
    if not b:
        if test(e, r"^ {0,3}((-[ \t]*){3,}|(\*[ \t]*){3,}|(_[ \t]*){3,})$"):
            st["m"] = []
        else:
            p = capture(e, r"^(?<p> *(([-*+]|[0-9]{1,9}[.)]) +)*)")["p"]
            st["m"] = [m for m in st["m"] if m <= i] + [m.start() + len(m[0]) for m in BULLET.finditer(p)]
    w = st["m"][-1] if st["m"] else 0
    if c is not None and (c["m"][:1] == "~" or "`" not in c["r"]) and len(c["p"]) - w <= 3:
        st["f"], st["w"] = c["m"], w
        if split:
            st["o"].append("")


def carries(s):
    return test(s, D["benefitdeny"], "i") or test(s, r"\b(without|unrelated|irrelevant|independent|regardless)\b", "i")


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
    for o, e in (("“", "”"), ('"', '"'), ("‘", "’"), ("'", "'")):
        s = gsub(s, T(f"(?<c>{o}([^{o}{e}\\n]|<<benefitwrap>>)*{e})"), quote)
    return s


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
    s = gsub(b, "[\u0001-\u0003]", " ")
    s = fenced(s, split)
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
    w = _split(s, rx(r"\b(without|unrelated|irrelevant|independent|regardless)\b", "i"))
    after = " ".join(w[1:])
    if test(after, T(r"(<<benefitrisk>>)|\brisks?\b"), "i") \
            and (test(w[0], T(r"\bwhether\b.*<<benefitguard>>"), "i") or not test(w[0], D["benefitguard"], "i")):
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
    if test(r, r"^\s*while\b", "i") and not test(r, D["benefitharm"], "i") and test(t, r"\beven\s*$", "i"):
        return True
    return (not test(r, r"^\s*because\b", "i") or quoted(s)) and test(t, T(r"\b(that|which|who|whom|whose|where)\b((?!(<<benefitdeny>>)).)*$"), "i")


def named(ps):
    """benefitnamed: whether a clause names a risk that no denial before it carries over."""
    p = [{"t": x, "k": kind(x)} for x in ps]
    carry = nm = False
    for i, x in enumerate(p):
        c = carry and x["k"] != "and" \
            and (x["k"] != "reason" or inside(p[i - 1]["t"], x["t"], "".join(y["t"] for y in p[:i]) + "\u0002" + "".join(y["t"] for y in p[i:]))) \
            and (x["k"] != "comma" or next((y["k"] for y in p[i + 1:] if y["k"] != "comma"), None) == "or")
        nm = nm or (not c and test(x["t"], D["benefitrisk"], "i") and not denies(x["t"]))
        carry = c or carries(x["t"])
    return nm


def benefitwait(x):
    """benefitwait of the issue x."""
    ls = re.split(r"\r?\n", x.get("body") or "")
    b = "\n".join(y for y in ls if not re.match("^(Visible change|Benefit) approved:", y))
    if not test(b, r"no live cases? (is |are |was |were )?known|\b(not|never) (been )?measured", "i"):
        return False
    if any(named(p) for p in parts(b, False)) and any(named(p) for p in parts(b, True)):
        return False
    return not (x.get("benefitYes") is True and any(y.startswith("Benefit approved:") for y in ls))
