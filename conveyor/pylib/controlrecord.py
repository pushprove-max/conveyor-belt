# SPDX-License-Identifier: Apache-2.0
"""The typed schema of the control record (control.json; the seed's is lib/control-defaults.json), read from
pylib/schema.py with the card line's. Each field, and each field of an object in it, is of the type ctlcheck()
(lib/control.sh) tests; ctlcheck() alone tests what joins fields, ranges and patterns. pylib/jsontype.py says how a
type is read.
"""
from __future__ import annotations

from dataclasses import field
from typing import Literal

from .jsontype import ABSENT, SchemaError, Shape, conform, key, spec, wrongtype


class SeatRecord(Shape):
    """A seat of the control record: its model, effort (null: the seed's) and CLI."""
    model: str
    effort: str | None = ABSENT
    cli: Literal["claude", "codex", "opencode", "antigravity"] | None = ABSENT


class AuditChain(Shape):
    """Saved primary, fallback and optional Skeptic model chain for one code audit scanner or default."""
    model: SeatRecord
    fallbacks: list[SeatRecord] = ABSENT
    skeptic: SeatRecord | None = ABSENT


class Rules(Shape):
    """The rules: a rule left out reads the seed's (ctlcheck() merges the two); one a newer engine added is kept."""
    OPEN = True
    never: list[str] = ABSENT
    P0: bool = ABSENT
    P1: bool = ABSENT
    P2: bool = ABSENT
    P3: bool = ABSENT
    p3fix: bool = ABSENT
    followups: bool = ABSENT
    push: bool = ABSENT
    visible: bool = ABSENT
    lint: bool = ABSENT
    willcheck: bool = ABSENT
    docsfix: bool = ABSENT
    bugproof: bool = ABSENT
    failfast: bool = ABSENT
    teststeponly: bool = ABSENT
    testskip: bool = ABSENT
    pushbatch: bool = ABSENT
    flakyheld: bool = ABSENT
    overlap: bool = ABSENT
    docsweeps: bool = ABSENT
    harmbatch: bool = ABSENT
    healbatch: bool = ABSENT
    nightly: bool = ABSENT
    testissues: bool = ABSENT
    foremanissues: bool = ABSENT
    followupissues: bool = ABSENT
    releaseissues: bool = ABSENT
    relnotes: bool = ABSENT
    splitissues: bool = ABSENT
    split: Literal["off", "shadow", "on"] = ABSENT
    grown: Literal["off", "shadow", "on"] = ABSENT
    pick: Literal["off", "on"] = ABSENT
    healsdays: float = ABSENT
    batchsize: float = ABSENT
    followupdepth: float = ABSENT
    blockrun: float = ABSENT
    cardusd: float = ABSENT
    issueusd: float = ABSENT
    dayusd: float = ABSENT
    pushbatchwhen: float | str = ABSENT
    pushbatchtests: Literal["linked", "all"] = ABSENT
    teststep: Literal["on", "solo"] = ABSENT
    p2followups: Literal["queue", "hold", "batch"] = ABSENT
    mutidle: bool = ABSENT
    mutwhen: Literal["off", "test", "build", "both"] = ABSENT
    mutmin: float = ABSENT
    reviewsmax: float | None = ABSENT
    reviewsmin: float | None = ABSENT
    minorstop: bool | None = ABSENT
    quiet: str | None = ABSENT


class CardSeat(Shape):
    model: str
    effort: str | None = ABSENT
    cli: Literal["claude", "codex", "opencode", "antigravity"] | None = ABSENT


class CardSeats(Shape):
    """One card's own seats (cards: by issue number)."""
    builder: CardSeat = ABSENT
    reviewer: CardSeat = ABSENT
    judge: CardSeat = ABSENT


class HealsCheck(Shape):
    """The Self-heals check's steps (`control heals check.<step>`): each a model with its effort (null: the default)."""
    first: CardSeat = ABSENT
    second: CardSeat = ABSENT


class HealsFix(Shape):
    """The Self-heals fix run's steps, as the check's."""
    fixer: CardSeat = ABSENT
    judge: CardSeat = ABSENT
    second: CardSeat = ABSENT


class Heals(Shape):
    check: HealsCheck = ABSENT
    fix: HealsFix = ABSENT


class HeldSpan(Shape):
    from_: float = key("from")
    to: float | None


class Released(Shape):
    at: str
    sum: str
    changed: str | None = ABSENT


class Onboarded(Shape):
    at: str
    rules: list[str]


class NightlyNote(Shape):
    at: str
    reason: str


class LocalMachine(Shape):
    kind: Literal["local"]


class DevboxMachine(Shape):
    kind: Literal["devbox"]
    idleStop: str
    size: str
    tag: str
    setupAt: str | None = ABSENT
    box: str | None = ABSENT


class SshMachine(Shape):
    kind: Literal["ssh"]
    dir: str
    target: str


class ActionsMachine(Shape):
    kind: Literal["actions"]
    machines: float


class Preset(Shape):
    at: str
    id: str
    set: dict
    version: float
    was: dict | None = ABSENT


class ControlRecord(Shape):
    """The control record. Each field may be left out: the engine reads the seed's in its place."""
    OPEN = True
    mode: Literal["run", "pause", "stop"] = ABSENT
    pauseUntil: str | None = ABSENT
    cap: float | None = ABSENT
    lanes: list[list[str]] | None = ABSENT
    laneLend: bool | None = ABSENT
    usdraise: dict[str, float] | None = ABSENT
    guard: float | None = ABSENT
    guard5h: float | None = ABSENT
    codexGuard: float | None = ABSENT
    codexGuard5h: float | None = ABSENT
    held: list[float] = ABSENT
    order: list[float | str] = ABSENT
    now: list[float | str] = ABSENT
    nowAsked: float | None = ABSENT
    nowAt: dict[str, float] | None = ABSENT
    nowSince: dict[str, str] | None = ABSENT
    rules: Rules = ABSENT
    model: SeatRecord | None = ABSENT
    reviewer: SeatRecord | None = ABSENT
    judge: SeatRecord | None = ABSENT
    judgeLight: CardSeat | None = ABSENT
    heals: Heals | None = ABSENT
    fix: SeatRecord | None = ABSENT
    testFix: SeatRecord | None = ABSENT
    tests: SeatRecord | None = ABSENT
    relnotes: SeatRecord | None = ABSENT
    cards: dict[str, CardSeats] = ABSENT
    audits: dict[str, AuditChain] = ABSENT
    judgeOn: bool = ABSENT
    judgeSkipP01: bool = ABSENT
    judgeAlways: list[str] = ABSENT
    judgeRare: list[Literal["P0", "P1", "P2", "P3"]] = ABSENT
    account: str | None = ABSENT
    reviewAccount: str | None = ABSENT
    accountOrder: dict[str, list[str | None] | None] | None = ABSENT
    start: Literal["queue", "held"] = ABSENT
    startHeld: list[HeldSpan] = ABSENT
    startSeen: list[float] = ABSENT
    handHeld: list[float] | None = ABSENT
    planHeld: list[float] | None = ABSENT
    startCollaborator: Literal["queue", "held"] = ABSENT
    filing: float | None = ABSENT
    depGuard: bool = ABSENT
    forced: list[float] = ABSENT
    released: dict[str, str | Released] = ABSENT
    pushCheck: bool | None = ABSENT
    pushTestsOn: Literal["local", "actions"] = ABSENT
    pushCi: bool | None = ABSENT
    cardChecksWorkflow: str | None = ABSENT
    cardChecksPaths: list[str] = ABSENT
    cardChecksWait: float = ABSENT
    cardChecksRepair: bool = ABSENT
    deployChecksWorkflow: str | None = ABSENT
    pushChecks: list[str] = ABSENT
    signin: str | None = ABSENT
    landAs: Literal["main", "pr"] | None = ABSENT
    prMerge: Literal["button", "release", "idle"] | None = ABSENT
    onboarded: Onboarded | None = ABSENT
    nightlyAsked: bool | None = ABSENT
    nightlyNote: NightlyNote | None = ABSENT
    testsFrom: str | None = ABSENT
    suiteAtOnce: float = ABSENT
    suiteMode: Literal["serial", "parallel"] = ABSENT
    fixSession: Literal["resume", "fresh"] = ABSENT
    buildPrompt: Literal["full", "lean"] | None = ABSENT  # absent: full (`control build-prompt`, lib/buildprompt.sh)
    suiteMachine: LocalMachine | DevboxMachine | SshMachine | ActionsMachine = ABSENT
    preset: Preset | None = ABSENT
    # The keys of a newer engine's record that this schema does not know, as they were.
    extra: dict = field(default_factory=dict, metadata={"extra": True})


def load_control(r):
    """control.json's object as a ControlRecord: a key it does not know is kept in extra; SchemaError, naming the
    field, when a known field is not of its type."""
    if not isinstance(r, dict):
        raise SchemaError("(not an object)", "the control record is one JSON object")
    known = {}
    for k, tp, _, name in spec(ControlRecord):
        if k in r:
            if not conform(tp, r[k]):
                raise SchemaError(k, wrongtype(k, tp, r[k]))
            known[name] = r[k]
    keys = {k for k, *_ in spec(ControlRecord)}
    return ControlRecord(**known, extra={k: v for k, v in r.items() if k not in keys})
