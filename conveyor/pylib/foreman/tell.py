# SPDX-License-Identifier: Apache-2.0
"""tell.sh fast|research <message> -- a lane's message to its project's Foreman (issue 1641): a finding, a question, a
card to file or watch. It puts the message, its lane named, as one wake in the pending folder of the project's
Foreman (common.pending_put; the folder of the project's main checkout, CONVEYOR_MAIN, else the one of the checkout it
runs in, never a session's CONVEYOR_FOREMAN_DIR, which in the research lane is the lane's own). A live Foreman's
waiter relays it in its next wake (waiter.sh): within a minute while the Foreman waits, at its next stop while it
works; with none live, the waiter of the Foreman's next start relays it.
The message is made one line (oneline), so it cannot pass for another wake's line, and is refused over MAX characters:
a long finding goes in a report, and the message names its path.
`conveyor.sh lane fast tell` runs it for the fast lane; the research lane's filer runs it (lanes/research-file --tell)."""
import os
import re
import sys

from . import common

MAX = 2000


def oneline(text):
    """text as `tr -s '[:space:]' ' ' | tr -d '[:cntrl:]'` makes it, less one space at each end: each run of white
    space one space, then each other control character taken out."""
    return re.sub(r"[\0-\x1f\x7f]", "", re.sub(r"[ \t\n\v\f\r]+", " ", text)).removeprefix(" ").removesuffix(" ")


SOURCES = ("fast", "research", "connector")


def main(argv):
    if len(argv) != 2 or argv[0] not in SOURCES:
        print("usage: tell.sh fast|research|connector <message>", file=sys.stderr)
        return 2
    msg = oneline(argv[1])
    if not msg:
        print("tell: an empty message is not sent", file=sys.stderr)
        return 2
    if len(msg) > MAX:
        print(f"tell: the message is {len(msg)} characters, over {MAX}: write it in a report and send its path", file=sys.stderr)
        return 2
    os.environ.pop("CONVEYOR_FOREMAN_DIR", None)
    os.environ["CONVEYOR_MAIN"] = os.environ.get("CONVEYOR_MAIN") or common.git_main()
    if not os.environ["CONVEYOR_MAIN"]:
        print("tell: the project's main checkout cannot be found: run it in a lane's checkout", file=sys.stderr)
        return 1
    common.init()
    label = "a connector" if argv[0] == "connector" else f"the {argv[0]} lane"
    if not common.pending_put(f"Message from {label}: {msg}\n"):
        print(f"tell: the message could not be written in {common.PENDING}", file=sys.stderr)
        return 1
    print(f"tell: sent to the {common.NAME} ({common.FD}); it reaches the session at its next wake, or at its next start when none is live")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
