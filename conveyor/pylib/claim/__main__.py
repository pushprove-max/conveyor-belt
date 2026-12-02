# SPDX-License-Identifier: Apache-2.0
"""python3 -S -m pylib.claim: the merge at a card's landing claim; see pylib/claim/settle.py."""
import sys

from .settle import main

sys.exit(main(sys.argv[1:]))
