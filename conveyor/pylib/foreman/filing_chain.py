# SPDX-License-Identifier: Apache-2.0
"""chain_missing: the Chain check of a `parts` or `planissues` filing, run by heldcheck() (commands/parts.sh) on all
its bodies before the first issue is filed. A filing in which a bullet of a `## Data` section of any part says
`- <data name>: written by part <k>` (filing_data's form) needs one `## Chain` section in its last part, with a bullet
`- <data name>: <the engine command or the server route the test calls> -> <what the reader then holds or shows>` for
each such data name: the last part tests the data from the part that writes it to the part that reads it. A filing with
no such bullet is not checked. Each body is read with its fenced code out (common.unfenced), so a heading or a bullet in
a fenced block does not count.

Run on its own with the bodies on stdin, each ended by a NUL byte, it prints the refusal and exits 1, or exits 0 when
the filing passes; 2 on a usage error or a body the fence reader refuses."""
import re
import sys

from .. import fences
from . import common, filing_actions, filing_data

FORM = '`- <data name>: <the engine command or the server route the test calls> -> <what the reader then holds or shows>`'
NO_TEST = "no test joins <name> from part <k> to part <j>: add it to the last part's `## Chain`, a bullet " + FORM + "."
TWO = "the last part has more than one `## Chain` section: keep one, with a bullet for each piece of data."
BAD = 'the `## Chain` bullet "<bullet>" of the last part is not of the form ' + FORM + ": write it so."
_CHAIN = re.compile(rf"-[ \t]+({filing_data._NAME}):[ \t]+\S.*?[ \t]+->[ \t]+\S.*")  # - <name>: <call> -> <what it holds>


def _parted(text):
    """The (data name, k) of each `- <data name>: written by part <k>` bullet of text's `## Data` sections, a mockup
    issue's `- <data name> (M<a>-M<b>): written by part <k>; read again: <trigger>` too (filing_data._refresh), its
    name without the range; only in a body with a `Mockup lines:` line, as filing_data reads the range and the trigger
    only there (filing_actions.mockup_lined). Bugs: the range and the trigger hid a mockup issue's part writer from
    this check; and the range was cut from the data name of a body with no `Mockup lines:` line, whose name holds it.
    """
    out, mock = [], filing_actions.mockup_lined(text)
    for n, ls in common.sections(text):
        for b in (ln.rstrip() for ln in ls if n == "Data" and filing_actions.ITEM.match(ln)):
            m = filing_data._BULLET.fullmatch(b)
            if not m:
                continue
            r = mock and filing_data._RANGED.fullmatch(m.group(1))
            t = mock and filing_data._AGAIN.fullmatch(m.group(2))
            for ref in filing_data._refs(t.group(1) if t else m.group(2)):
                k = filing_data._PART.fullmatch(ref)
                if k:
                    out.append(((r.group(1) if r else m.group(1)).strip(), int(k.group(1))))
    return out


def chain_missing(texts):
    """The refusal text of a filing whose bodies, in order and each with its fenced code out, are texts; None when
    it passes or no bullet of it names a part."""
    parted = [(name, k, j) for j, t in enumerate(texts, 1) for name, k in _parted(t)]
    if not parted:
        return None
    got = [ls for n, ls in common.sections(texts[-1]) if n == "Chain"]
    if len(got) > 1:
        return TWO
    names = set()
    for b in (ln.rstrip() for ln in (got[0] if got else []) if filing_actions.ITEM.match(ln)):
        m = _CHAIN.fullmatch(b)
        if not m:
            return BAD.replace("<bullet>", b)
        names.add(m.group(1).strip())
    for name, k, j in parted:
        if name not in names:
            return NO_TEST.replace("<name>", name).replace("<k>", str(k)).replace("<j>", str(j))
    return None


def main(argv):
    if argv:
        print("usage: filing_chain < <body>\\0<body>\\0...", file=sys.stderr)
        return 2
    raw = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    try:
        texts = [common.unfenced(b) for b in raw.split("\0")[:-1]]
    except fences.Unparsed as e:
        print(f"the fence reader cannot read a body ({e})", file=sys.stderr)
        return 2
    why = chain_missing(texts)
    if why:
        print(why)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
