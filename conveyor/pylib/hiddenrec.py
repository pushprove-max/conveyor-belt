# SPDX-License-Identifier: Apache-2.0
"""The shape of a card line's hidden field (schema.py CardRecord, on a test or blocked line alone: card_rules()): a Test
step's run of the hidden test files of the card's issue (hiddentest(), lib/hidden.sh), or on a blocked line that run's
record with seen true (hiddenblocked()). patchId is null for an empty change."""
from __future__ import annotations

from typing import Annotated

from .jsontype import ABSENT, Shape, key, nonempty


class HiddenFile(Shape):
    path: str
    rc: float
    seconds: float
    says: str = ABSENT  # the file's sentence as the run gave it to the fixer (the Board's Hidden tests pill); none on a line from before it


class Hidden(Shape):
    commit: str
    patchId: str | None
    files: Annotated[list[HiddenFile], nonempty]
    pass_: bool = key("pass")
    seen: bool = ABSENT  # a build or fix session's output named the store's folder (hiddenseen()); none on a line from before it
