# SPDX-License-Identifier: Apache-2.0
"""The rule of an answer's instruction (note.instruction()), read before the answer's step runs: the answer's object of
ask.json on stdin. Exit 1, with the reason on stderr, when the instruction breaks it. foremanstep()
(lib/foremanfirst.sh) runs it by PYMOD (lib/records.sh), as the loop's folder is the project's checkout."""
import json
import sys

from .note import instruction


def main():
    answer = json.load(sys.stdin)
    try:
        instruction(answer["step"], answer.get("instruction"), "this answer")
    except ValueError as e:
        print(f"{e}. The card was not given back: choose another answer, or answer in your own words, which go to the Foreman", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
