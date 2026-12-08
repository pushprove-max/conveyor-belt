# SPDX-License-Identifier: Apache-2.0
"""The shape of a card line's hidden field (schema.py CardRecord, on a test line alone: card_rules()): a Test step's
run of the hidden test files of the card's issue (hiddentest(), lib/hidden.sh). patchId is null for an empty change."""
from __future__ import annotations

from typing import Annotated

from .jsontype import Shape, key, nonempty


class HiddenFile(Shape):
    path: str
    rc: float
    seconds: float


class Hidden(Shape):
    commit: str
    patchId: str | None
    files: Annotated[list[HiddenFile], nonempty]
    pass_: bool = key("pass")
