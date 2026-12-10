# SPDX-License-Identifier: Apache-2.0
"""mockup_labels: the label check of planissues --mockup (mockuplabels(), commands/parts.sh).

`mockup_labels <mockup file> <ranges, "<a> <b>" a line each> < <body>` prints, `<line>\t<label>\t<why>` a line, each
control that the mockup draws on a line in one of the ranges whose label is not the label of a bullet of the body's
`## Controls` section, as the filing check reads them (filing_actions._controls); why is `label`, or `script` for a
control that a script draws (unchecked()). Exit 2, saying why on stderr, on a mockup that cannot be
read or a body the fence reader refuses.

The mockup is read by the HTML parser of Python's standard library, so a tag, its attributes and the text a browser
shows are read as a browser reads them: a `>` or a tag name in a quoted attribute value is part of the value, and each
character reference (`&amp;`, `&#83;`, `&#x53;`, `&nbsp;`) is decoded. A control is a tag that MOCKUPCTL counts:
`<button>`, `<a>`, `<summary>`, `<select>`, `<h1>` to `<h6>`, or a tag with `role="tab"`; a `<nav>` holds links and
buttons, each a control with its own label, so no label is taken from it. Its line is the line its tag starts on, and
its label the text it holds, each run of white space made one space; a select's is the option it shows (the last marked
`selected`, or else the first not `disabled`), by its `label` attribute when that is not empty, or else by its text. A
control with no text (an icon) has no label to check. The text of a `<script>` is read the same way, as a mockup often
builds its views from template strings; there, the script can change a label when it runs (`${...}`, a `+`, a call
such as `.replace()`), so the label it shows cannot be read and each such control, one with no text too, is refused
whatever the bullets are; its label field is the text it holds in the source, empty for one with no text."""
import html.parser
import sys

from .. import fences
from . import common, filing_actions

CONTROLS = {"button", "a", "summary", "select", "h1", "h2", "h3", "h4", "h5", "h6"}
# The tags that hold nothing, so never stay open.
VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "keygen", "link", "meta", "param", "source",
        "track", "wbr"}


class _Reader(html.parser.HTMLParser):
    """found: (line, label, code) of each control of the text fed, `base` lines added to each line; code is true for
    the text of a script, whose controls are kept with an empty label too."""

    def __init__(self, base=0, code=False):
        super().__init__(convert_charrefs=True)
        self.base = base
        self.code = code
        self.open = []  # [tag, the control it starts or None, the option record it starts or None], outermost first
        self.found = []

    def _close(self, k):
        """Ends the open tags from the k-th on, innermost first, each control's label found."""
        while len(self.open) > k:
            fr = self.open.pop()[1]
            if fr is None:
                continue
            if fr["tag"] == "select":
                # A browser shows the last option marked selected, or else the first that is not disabled, by its
                # label attribute when that is not empty, or else by its text.
                opts = fr["opts"]
                pick = next((o for o in reversed(opts) if o["selected"]), None) \
                    or next((o for o in opts if not o["disabled"]), None)
                text = (pick["label"] or "".join(pick["text"])) if pick else ""
            else:
                text = "".join(fr["text"])
            lab = " ".join(text.split())
            # A control with no text (an icon) has no label to check, but one that a script draws can get its text
            # when the script runs (`"<button></button>".replace("><", ">Restart<")`), so it is kept to be refused.
            if lab or self.code:
                self.found.append((fr["line"], lab, self.code))

    def _end(self, tag):
        """Ends the innermost open <tag> and each tag opened in it; nothing when none is open."""
        for k in range(len(self.open) - 1, -1, -1):
            if self.open[k][0] == tag:
                self._close(k)
                return

    def handle_starttag(self, tag, attrs):
        if tag in VOID:
            return
        # A control or an option ends an open one of its name, as a browser ends a link or an option at the next.
        if tag in CONTROLS or tag == "option":
            self._end(tag)
        fr = opt = None
        if tag in CONTROLS or any(n == "role" and (v or "").lower() == "tab" for n, v in attrs):
            fr = {"tag": tag, "line": self.base + self.getpos()[0], "text": [], "opts": []}
        if tag == "option":
            sel = next((e[1] for e in reversed(self.open) if e[1] is not None and e[1]["tag"] == "select"), None)
            if sel is not None:
                names = {n for n, _ in attrs}
                opt = {"selected": "selected" in names, "disabled": "disabled" in names, "text": [],
                       "label": next((v for n, v in attrs if n == "label" and v), "")}
                sel["opts"].append(opt)
        self.open.append([tag, fr, opt])

    def handle_startendtag(self, tag, attrs):
        # A browser reads `<button/>` as `<button>`: the slash ends only a tag that holds nothing.
        self.handle_starttag(tag, attrs)

    def handle_endtag(self, tag):
        self._end(tag)

    def handle_data(self, data):
        if self.cdata_elem == "script":
            sub = _Reader(self.base + self.getpos()[0] - 1, code=True)
            sub.feed(data)
            sub.close()
            self.found += sub.found
            return
        if self.cdata_elem:
            return
        for _, fr, opt in self.open:
            if fr is not None and fr["tag"] != "select":
                fr["text"].append(data)
            if opt is not None:
                opt["text"].append(data)

    def close(self):
        super().close()
        self._close(0)


def labels(mockup):
    """(line, label, code) of each control that the HTML text mockup draws, by line; code is true for one in a script."""
    r = _Reader()
    r.feed(mockup)
    r.close()
    return sorted(r.found, key=lambda f: f[0])


def unchecked(lab, code, have):
    """Why the label lab has no bullet of have: "" when it has one, "label" when no bullet has it as its exact label,
    or "script" when a script draws it (code): the script can change any text of it when it runs (a `${...}`, a `+`, a
    call such as `.replace()`), so the label the control shows is not known and no bullet can be shown to have it."""
    if code:
        return "script"
    return "" if lab in have else "label"


def main(argv):
    if len(argv) != 2:
        print("usage: mockup_labels <mockup file> <ranges> < <body>", file=sys.stderr)
        return 2
    try:
        text = common.unfenced(sys.stdin.buffer.read().decode("utf-8", "surrogateescape"))
    except fences.Unparsed as e:
        print(f"the fence reader cannot read the body ({e})", file=sys.stderr)
        return 2
    try:
        with open(argv[0], "rb") as f:
            mockup = f.read().decode("utf-8", "replace")
    except OSError as e:
        print(f"the mockup cannot be read ({e.strerror})", file=sys.stderr)
        return 2
    ranges = [tuple(map(int, ln.split())) for ln in argv[1].split("\n") if ln.strip()]
    have = {m.group(1) for m in filing_actions._controls(text) or []}
    for line, lab, code in labels(mockup):
        why = unchecked(lab, code, have)
        if why and any(a <= line <= b for a, b in ranges):
            sys.stdout.buffer.write(f"{line}\t{lab}\t{why}\n".encode("utf-8", "surrogateescape"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
