# SPDX-License-Identifier: Apache-2.0
"""The typed schemas of the engine's records: a card line (cards.jsonl, and the lines `retry` moved to retried.jsonl)
and the control record (control.json). Each is a Shape (pylib/jsontype.py says how a type is read).

A card line is CardRecord: the fields every line has, and every other field the record check knows, each of the type
it tests whatever the step; a record kind of its own (a split, a lint result, a test run's failures) is a Shape of
its own. card_rules() holds the rules that join fields (a landed line's product, a split line's split). check() is the
record check of the card records (`state.py <folder> check`, and reccheck() in lib/records.sh).

The readers of a card line's object:
  refused(o)    why an append must not write it (state.py append): an unknown field (a misspelled name), or a known
                field not of its type; None when it may be written. A field left out, and a rule that joins fields, are check()'s.
  load(o)       the line as a CardRecord, its unknown fields (a newer engine's, #2015) kept in extra and an unknown
                step kept as it is; SchemaError, naming the field, when a known field's value is not of its type.
  check(lines)  each line the record check refuses, as (line number, field, kind).
load_control(o) reads the control record as load() a card line (ControlRecord and its parts: pylib/controlrecord.py).
"""
from __future__ import annotations

import itertools
import json
import re
from dataclasses import field
from typing import Annotated, Any, Literal, get_args

from .controlrecord import ControlRecord, SeatRecord, load_control
from .hiddenrec import Hidden
from .jsontype import (
    ABSENT,
    ALT,
    SchemaError,
    Shape,
    conform,
    key,
    nonempty,
    spec,
    whole,
    wrongtype,
)

__all__ = ["ControlRecord", "SchemaError", "SeatRecord", "load_control"]


def span(v):
    """A [from, to] pair, from no later than to (slotWaitAt)."""
    return len(v) == 2 and v[0] <= v[1]

WS = "[ \t\n\v\f\r]*"
# jq's fromdate, as glibc's strptime("%Y-%m-%dT%H:%M:%SZ") reads it: spaces before each number, up to 4 digits of year
# and 2 of each other number, each in its range, and spaces after.
DATE = re.compile(f"{WS}([0-9]{{1,4}})-{WS}([0-9]{{1,2}})-{WS}([0-9]{{1,2}})T{WS}([0-9]{{1,2}}):{WS}([0-9]{{1,2}}):{WS}([0-9]{{1,2}})Z{WS}")

def date(v):
    m = DATE.fullmatch(v)
    return bool(m) and 1 <= int(m[2]) <= 12 and 1 <= int(m[3]) <= 31 and int(m[4]) <= 23 and int(m[5]) <= 59 and int(m[6]) <= 61

def commit(v):
    return re.search(r"^([0-9a-f]{40}|[0-9a-f]{64})$", v) is not None

Date = Annotated[str, date]
Strs = list[str]
AStr = Annotated[str, ALT]
ANum = Annotated[float, ALT]
AStrs = Annotated[Strs, ALT]
ANums = Annotated[list[float], ALT]
ADict = Annotated[dict, ALT]
Mode = Literal["shadow", "on"]


class Tokens(Shape):
    # A step line has both counts, as line() (lib/records.sh) sets each to 0 before it adds the session's fields; a nested count (a session's spent, a review's judge) has its CLI's alone, or none (lib/agy.sh, lib/session.sh); the readers take a missing count as 0.
    claude: float = ABSENT
    codex: float = ABSENT

class CodexCorrection(Shape):
    usage: dict
    tokens: Tokens
    usd: float | None
    cacheHit: float | None = ABSENT
    estimate: Literal[True] = ABSENT
    lower: dict = ABSENT
    upper: dict = ABSENT
    lowerUsd: float | None = ABSENT
    upperUsd: float | None = ABSENT

class Wide(Shape):
    command: str
    given: float
    ran: float

class SpeedTimes(Shape):
    cpu: float
    wallSec: float
    caseSec: float | None

class SpeedSides(Shape):
    base: SpeedTimes
    change: SpeedTimes

class SpeedPair(SpeedSides):
    delta: float

class Speed(Shape):
    file: str
    before: float | None
    after: float | None
    fix: Literal["sped up", "split", "merged", "deleted"] = ABSENT
    into: Strs = ABSENT
    outcome: Literal["ok", "small gain", "fail", "inconclusive"] = ABSENT
    medians: SpeedSides = ABSENT
    pairs: list[SpeedPair] = ABSENT
    wins: float = ABSENT
    winRule: Literal["cpu-or-wall"] = ABSENT

    @staticmethod
    def rule(d):
        if ("fix" in d) != ("into" in d):
            return False
        if not {"medians", "pairs", "wins", "winRule"}.intersection(d):
            return "outcome" not in d or (d["outcome"] == "fail" and d["before"] is None and d["after"] is None)
        # The first pair always counts. Later pairs can reuse a saved result.
        # Versions 11 and 12 stored CPU wins only and had no small gain outcome.
        count_wall = "winRule" in d
        return ({"medians", "pairs", "wins", "outcome"} <= d.keys() and 1 <= len(d["pairs"]) <= 5
                and (count_wall or d["outcome"] != "small gain")
                and d["wins"] == sum(p["delta"] > 0 or (count_wall and p["change"]["wallSec"] < p["base"]["wallSec"])
                                     for p in d["pairs"])
                and d["before"] == d["medians"]["base"]["cpu"]
                and d["after"] == d["medians"]["change"]["cpu"])

class Counts(Shape):
    P0: float
    P1: float
    P2: float
    P3: float

class Outside(Shape):
    finding: str
    issue: float | str

class Rollout(Shape):
    action: str
    fails: str
    place: str

class Wait(Shape):
    name: str
    sec: float

class Flaky(Shape):
    files: Annotated[Strs, nonempty]
    issues: list[float]

class AlsoUsed(Shape):
    OPEN = True
    model: str
    usage: dict
    stats: ADict = ABSENT

class CacheFirst(Shape):
    read: float
    write: float

class CodexFirst(Shape):
    input: float
    cached: float

class Diag(Shape):
    toolsExposed: float = ABSENT
    toolsExtra: dict[str, float] = ABSENT
    compactions: float = ABSENT
    toolOutMax: float = ABSENT
    toolOutBytes: float = ABSENT
    cli: str = ABSENT
    serviceTier: str = ABSENT

class MissCount(Shape):
    n: float
    tokens: float

class Misses(Shape):
    prefix: MissCount
    tool: MissCount
    wait: MissCount

class Spent(Shape):
    OPEN = True
    step: Literal["build", "fix", "rebase", "review"]

class Survived(Shape):
    OPEN = True
    id: str
    rounds: float

class Answer(Shape):
    OPEN = True
    id: str
    answer: str
    first: dict

class Selected(Shape):
    cases: float | None
    casesOf: float | None
    files: float | None
    filesOf: float | None
    kept: float | None = ABSENT

class ListRun(Shape):
    """How a test step's first run picked its files: the whole suite and why, or the changed tests."""
    OPEN = True
    mode: Literal["whole", "changed"]

    @staticmethod
    def rule(d):
        if d["mode"] == "whole":
            return isinstance(d.get("why"), str)
        return conform(float, d.get("files")) and isinstance(d.get("by"), str) and conform(ANum, d.get("age"))

class CoverageUnknown(Shape):
    unknown: str

class Uncovered(Shape):
    file: str
    lines: str

class Coverage(Shape):
    checked: float
    count: float
    uncovered: list[Uncovered]

class Slow(Shape):
    file: str
    sec: float
    budget: float
    changed: bool
    cpu: ANum = ABSENT
    before: ANum = ABSENT
    finding: Annotated[bool, ALT] = ABSENT
    from_: AStr = key("from", ABSENT)

class Timed(Shape):
    cpu: float | None
    file: str
    sec: float

class FailCase(Shape):
    line: str
    name: str
    timedOut: bool = ABSENT
    actual: str = ABSENT
    expected: str = ABSENT

class FailFile(Shape):
    OPEN = True
    file: str
    cases: list[FailCase]

class Timeout(Shape):
    file: Any
    sec: Any

class Failures(Shape):
    """A test run's failures (testfails(), lib/testrun.sh)."""
    files: list[FailFile]
    of: float | None
    timeout: Timeout | None
    stopped: AStrs = ABSENT
    notRun: AStrs = ABSENT
    ownLimit: Strs = ABSENT

class MutantRec(Shape):
    source: str
    line: float
    kind: str
    before: str
    after: str

class MutationFile(Shape):
    """A legacy card mutation result has a reason only when the score is null."""
    file: str
    seed: float
    tried: float
    killed: float
    survived: list[MutantRec]
    noresult: float
    score: float | None
    why: str = ABSENT

def mutscored(v):
    return all((m["score"] is None) == ("why" in m) for m in v)

class Verdict(Shape):
    case: str
    verdict: Literal["card", "main", "machine", "flaky", "slow"]
    why: AStr = ABSENT  # a selection error's (verdicts(), lib/mainred.sh): #3109, a test line with one was refused and its card blocked

class MainRun(Shape):
    exit: float
    sec: float
    sha: str

class Rerun(Shape):
    exit: float
    failures: Failures
    tail: AStr = ABSENT

class DoneWhen(Shape):
    failed: Strs
    items: float
    met: float
    notes: Strs = ABSENT

class DoneWhenItem(Shape):
    n: float
    said: str | None
    text: str

class Excerpt(Shape):
    at: str
    lines: Strs
    side: Literal["new", "old", "fix"]
    from_: float = key("from")

class ProofLines(Shape):
    differs: float
    match: float
    none: float

class TestEdit(Shape):
    """What a landed card did to a test file main had: each count a number, or null on a file it could not read."""
    file: str
    read: bool
    casesDeleted: Any
    changedExpected: Any
    removedAsserts: Any
    skipsAdded: Any
    timeoutsRaised: Any

    @staticmethod
    def rule(d):
        return all(conform(float, d[k]) if d["read"] else d[k] is None
                   for k in ("casesDeleted", "changedExpected", "removedAsserts", "skipsAdded", "timeoutsRaised"))

class Diff(Shape):
    added: float
    files: float
    removed: float

class Choice(Shape):
    model: str
    effort: str | None

class Seat(Shape):
    model: str
    effort: str

class Asked(Shape):
    """A seat as the judge gave it."""
    effort: Any
    model: Any

class SeatPick(Shape):
    """A seat of the judge's pick: the model it gave, its effort and why (clamp: why the pack moved it), or no model
    allowed: why, asked and clamp alone, of any type but clamp."""
    OPEN = True

    @staticmethod
    def rule(d):
        if "model" in d:
            return set(d) - {"clamp"} == {"asked", "effort", "model", "why"} and isinstance(d["model"], str) \
                and all(d.get(k) is None or isinstance(d[k], str) for k in ("effort", "why", "clamp")) and conform(Asked, d["asked"])
        return set(d) == {"asked", "clamp", "why"} and isinstance(d["clamp"], str)

class JudgePick(Shape):
    builder: SeatPick
    reviewer: SeatPick
    judge: SeatPick
    model: str
    guard: str | None = ABSENT

class PickFailed(Shape):
    failed: str

class Pick(Shape):
    """A card's pick (modelpick(), lib/modelpick.sh)."""
    by: Literal["owner", "auto"]
    choice: Choice
    group: str
    mode: Mode
    trial: bool = ABSENT  # Older card records carry trial and promotion details.
    pipeline: Annotated[Strs, nonempty] | None = ABSENT
    promoted: Literal[True] = ABSENT
    seats: Annotated[dict[str, Seat], nonempty] = ABSENT
    asked: PickFailed | JudgePick = ABSENT
    trialEffort: str = ABSENT
    judged: Literal[True] = ABSENT

    @staticmethod
    def rule(d):
        trial, on = d.get("trial", False), d["mode"] == "on"
        return ("trialEffort" not in d or trial) and (d.get("pipeline") is None or trial) \
            and ("promoted" not in d or not trial) and ("judged" not in d or (not trial and on and d["by"] == "auto")) \
            and ("seats" not in d or (not trial and on and set(d["seats"]) <= {"reviewer", "judge"}))

class SplitSize(Shape):
    areas: float
    chars: float
    doneWhen: float
    files: float

class SplitSlice(Shape):
    covers: list[float]
    dependsOn: list[float]
    doneWhen: Strs
    title: str
    files: Strs = ABSENT
    landsAfter: list[float] = ABSENT
    contract: str = ABSENT

class SplitFirst(Shape):
    """The first invalid answer before the split judge was asked once more (splitask(), lib/slices.sh)."""
    why: str
    answer: str

class Split(Shape):
    """A split line's check (splitcheck(), lib/slices.sh)."""
    hash: str
    mode: Mode
    size: SplitSize
    verdict: Literal["under", "keep", "split", "invalid", "failed"]
    why: str
    slices: Annotated[list[SplitSlice], ALT] = ABSENT
    filed: ANums = ABSENT
    cards: AStrs = ABSENT
    held: Annotated[bool, ALT] = ABSENT
    resumed: AStr = ABSENT
    answer: AStr = ABSENT
    first: SplitFirst = ABSENT
    forced: Literal[True] = ABSENT
    labels: dict[str, Strs] = ABSENT

class KeptSplit(Shape):
    """An applied patch kept the issue whole without a size or text check."""
    mode: Mode
    verdict: Literal["kept"]
    why: str
    resumed: AStr = ABSENT

class EndedSplit(Shape):
    """A plan withdrawn without checking the issue again."""
    verdict: Literal["ended"]
    resumed: str
    why: str

class Amend(Shape):
    card: str | None
    entry: str
    new: Annotated[Strs, nonempty]
    old: Strs

class Decision(Shape):
    options: Annotated[Strs, lambda v: 2 <= len(v) <= 4]
    question: str

class PlanSplit(Shape):
    OPEN = True
    verdict: Literal["split"]
    slices: list

class Plan(Shape):
    cards: bool
    split: PlanSplit

class Replaced(Shape):
    files: Strs
    n: float
    open: Literal[True] = ABSENT

class SliceFiles(Shape):
    files: Annotated[Strs, nonempty]

class Handed(Shape):
    files: Annotated[Strs, nonempty]
    n: float
    to: Annotated[list[float], nonempty] = ABSENT

class Reported(Shape):
    file: str
    line: float
    text: str

class LintCommand(Shape):
    findings: float
    n: float
    result: str
    run: str
    sec: float
    corrected: float | None = ABSENT
    why: str | None = ABSENT
    reported: list[Reported] | None = ABSENT

class Lint(Shape):
    """A lint line (lintline(), lib/lint.sh)."""
    asInstalled: bool
    commands: list[LintCommand]
    gate: Literal["review", "land", "wait"] | None = ABSENT

class GrownSlice(Shape):
    dependsOn: list[float]
    doneWhen: Strs
    files: Strs
    title: str

class Grown(Shape):
    """A grown line (legacy records)."""
    files: float
    limit: float
    mode: Mode
    verdict: Literal["keep", "split", "invalid", "failed"]
    why: str
    core: AStrs = ABSENT
    slices: Annotated[list[GrownSlice], ALT] = ABSENT
    filed: ANums = ABSENT
    cards: AStrs = ABSENT
    withdrawn: ANums = ABSENT
    after: ANum = ABSENT
    answer: AStr = ABSENT


Step = Literal["picked", "split", "worktree", "deps", "brief", "start", "build", "review", "test", "github", "fix", "rebase", "filed",
               "landed", "closed", "blocked", "push", "pushed", "issue", "bugproof", "grown", "lint", "seats", "judge",
               "amend", "decision", "warm", "land", "fit", "loopend", "whole", "relnotes", "ask"]
# Past records still contribute to a card's cost.
PastCall = Literal["hiddenauthor"]
PAST_CALLS = get_args(PastCall)
STEPS = get_args(Step) + PAST_CALLS
# A land refused line's reason (landrefused(), lib/claim.sh) and a fit line's fitKind (fitrec(), lib/claim.sh).
REFUSALS = ("stale", "passed", "release", "turn", "contract", "redgone")
Fit = Literal["clean", "threeway", "union", "judge", "session"]
FITS = get_args(Fit)
# A picked line's origin, the card's source (the snapshot's cost by origin, pylib/snapshot/timerates.py, in this order).
Origin = Literal["github-issue", "split-slice", "review-followup", "main-red", "release-fix", "other"]
ORIGINS = get_args(Origin)


class ReleaseNoteDecision(Shape):
    kind: str
    text: str


class ReleaseNotes(Shape):
    built: Annotated[Strs, nonempty]
    decisions: list[ReleaseNoteDecision]


class CardRecord(Shape):
    """One line of the card records. The fields with no default are the ones every line has (NEED); each other one is
    a field the record check knows (FIELDS), of the type it tests whatever the step."""
    card: str
    issue: float
    reason: str
    result: str
    sha: str
    step: Literal[Step, PastCall]
    time: Date
    tokens: Tokens
    product: Any = ABSENT
    title: Any = ABSENT
    usage: Any = ABSENT
    kept: Any = ABSENT
    leftover: Any = ABSENT
    of: Any = ABSENT
    pass_: Any = key("pass", ABSENT)
    rounds: Any = ABSENT
    followups: Annotated[list[float | str], ALT] = ABSENT  # what its review filed (followups(), lib/followups.sh): an issue's number, a follow-up card's id
    asked: Annotated[list[float | str], ALT] = ABSENT  # what the owner's FILE answers filed (askedfiled(), lib/decision.sh; landfile(), lib/cardland.sh): an issue's number, a follow-up card's id
    outside: Annotated[list[Outside], nonempty] | None = ABSENT
    commitonly: Annotated[Strs, nonempty] | None = ABSENT  # findings only about the landed commit's message, never filed (commitonly(), lib/followups.sh)
    sec: ANum = ABSENT
    visible: AStr = ABSENT
    branch: AStr = ABSENT
    base: AStr = ABSENT
    created: AStr = ABSENT
    counts: Annotated[Counts, ALT] = ABSENT
    model: AStr = ABSENT
    effort: AStr = ABSENT
    cli: Annotated[Literal["claude", "codex", "opencode", "antigravity"], ALT] = ABSENT  # the seat's CLI of a session, review or judge (session1(), review(), judgecall())
    stats: ADict = ABSENT
    tests: Annotated[dict[str, float | None], ALT] = ABSENT
    diff: Annotated[Diff, ALT] = ABSENT
    limit: ANum = ABSENT
    depth: ANum = ABSENT
    spent: Annotated[Spent, ALT] = ABSENT
    unread: AStr = ABSENT
    retriedAt: Annotated[str, ALT, date] = ABSENT
    judgedAt: Annotated[str, ALT, date] = ABSENT
    pingedAt: Date = ABSENT
    head: AStr = ABSENT
    yesFrom: ANum = ABSENT
    contractWaived: AStr = ABSENT  # landed: the owner's reason to let it past the persisted-contract check (landone())
    passedOn: Annotated[str, commit] = ABSENT  # landed on a different parent from the one tested
    batchChecks: Literal[True] = ABSENT  # landed with checks due before push, or their failed push
    zeroTests: Literal[True] = ABSENT  # landed: with no linked test after it went back once for one (lib/zerotests.sh)
    landedDiffers: Literal[True] = ABSENT  # landed: its change is not the one its hidden tests ran on (hiddenlanded(), lib/hidden.sh)
    open: AStrs = ABSENT  # older cards that kept their issues open for unmet items
    notes: AStrs = ABSENT  # Done-when items to report when pushed (lib/dwopen.sh)
    paths: AStrs = ABSENT
    pid: ANum = ABSENT
    started: AStr = ABSENT
    offService: Literal[True] = ABSENT  # the card's process runs outside the machine's service (pidfields(), lib/records.sh)
    filing: Literal[True] = ABSENT  # landed: follow-ups filed next; blocked: that filing failed after it (landfile())
    ownerLand: Literal[True] = ABSENT  # landed: release all findings even if filing needs a retry
    tail: AStr = ABSENT
    firstTry: ADict = ABSENT
    doneWhen: Annotated[DoneWhen, ALT] = ABSENT
    doneWhenItems: Annotated[list[DoneWhenItem], ALT] = ABSENT
    doneWhenHolds: ANums = ABSENT
    excerpts: Annotated[list[Excerpt], ALT] = ABSENT
    batch: AStrs = ABSENT
    failures: Annotated[Failures, ALT] = ABSENT
    mutation: Annotated[list[MutationFile], ALT, mutscored] = ABSENT
    mutationResumes: ANum = ABSENT
    hidden: Hidden = ABSENT
    rerun: Annotated[Rerun, ALT] = ABSENT
    repo: AStr = ABSENT
    account: AStr = ABSENT
    reviewAccount: AStr = ABSENT
    accountSig: AStr = ABSENT
    reviewAccountSig: AStr = ABSENT
    engine: AStr = ABSENT
    stalls: ANum = ABSENT
    judge: ADict = ABSENT
    judgeSkipped: Literal["P0/P1"] = ABSENT
    patch: AStr = ABSENT
    main: AStr = ABSENT
    seen: AStr = ABSENT
    tree: AStr = ABSENT
    # A test line's says it reused a pass (a boolean); a review line's is the time of the review it reuses.
    reused: Annotated[bool | Date, ALT] = ABSENT
    cost: ANum = ABSENT
    survived: Annotated[list[Survived], ALT] = ABSENT
    sameClass: Literal[True] = ABSENT
    answers: Annotated[list[Answer], ALT] = ABSENT
    trust: Literal[True] = ABSENT
    # What a review read (card.sh cardreview()): the whole change, the fix alone (fixonly()) or a last review it reuses.
    scope: Literal["whole", "fix", "reused"] = ABSENT
    # A review of a port's difference from its kept patch, with no scope: a name of its own, which an older check does not
    # know and leaves for a newer reader, where a scope it does not know is bad.
    portDiff: Literal[True] = ABSENT
    wait: float | None = ABSENT
    slotWait: float | None = ABSENT
    # When a test step waited for slots (testrec(), lib/testrun.sh): [from, to] pairs of epoch seconds.
    slotWaitAt: Annotated[list[Annotated[list[float], span]], nonempty] | None = ABSENT
    runEnd: float | None = ABSENT  # when a test step's runs ended, epoch seconds (testrec(), lib/testrun.sh)
    carriedSec: Literal[True] = ABSENT  # main-red pass-through test line whose duration is on its preceding fail line
    run: float | None = ABSENT
    slotsFree: float | None = ABSENT
    selected: Annotated[Selected, ALT] = ABSENT
    ended: Annotated[Literal["passed", "failed", "killed", "timed out", "nothing selected"], ALT] = ABSENT
    list_: Annotated[ListRun, ALT] = key("list", ABSENT)
    coverage: Annotated[CoverageUnknown | Coverage, ALT] = ABSENT
    slow: Annotated[list[Slow], ALT] = ABSENT
    timed: Annotated[list[Timed], ALT] = ABSENT
    times: Annotated[dict[str, float], ALT] = ABSENT
    clocks: Annotated[dict[str, float], ALT] = ABSENT
    carried: AStrs = ABSENT
    partial: AStrs = ABSENT
    kind: Annotated[Literal["check", "transport"], ALT] = ABSENT
    # A failed push whose pre-push hook killed its checks at its own time budget (pushone(), lib/push.sh), kind
    # transport: a name of its own, as portDiff, which an older check leaves for a newer reader and retries as transport.
    timedOut: Literal[True] = ABSENT
    actions: Literal[True] = ABSENT
    actionsWait: Literal[True] = ABSENT
    actionsUrl: AStr = ABSENT
    actionsChosen: Annotated[float, lambda v: v >= 0 and whole(v)] = ABSENT
    githubReason: AStr = ABSENT
    retryAt: AStr = ABSENT
    # A failed Push anyway: it ran no test, so the files that failed are of the push before it (pushskipfailed(), lib/pushanyway.sh).
    stage: Literal["anyway"] = ABSENT
    # A fit line's kind: a name of its own, as portDiff, which an older check does not know and leaves for a newer
    # reader, where a kind it does not know (a push failure's kind) is bad.
    fitKind: Annotated[Fit, ALT] = ABSENT
    check: AStr = ABSENT
    failedChecks: AStrs = ABSENT
    excerpt: AStr = ABSENT
    why: Annotated[dict[str, Strs], ALT] = ABSENT
    wholeSuite: Annotated[Literal[True], ALT] = ABSENT
    ranCases: Annotated[dict[str, Strs], ALT] = ABSENT
    ranWhole: AStrs = ABSENT
    caseTotal: Annotated[float, lambda v: v > 0 and whole(v)] = ABSENT
    verdicts: Annotated[list[Verdict], ALT] = ABSENT
    mainRun: Annotated[MainRun, ALT] = ABSENT
    refused: Annotated[str, ALT, lambda v: v.startswith("refused full run: ")] = ABSENT
    mainRed: AStr = ABSENT
    testFile: str | None = ABSENT
    noIssue: str | None = ABSENT
    beyond: Annotated[Literal["main is red", "control now"], ALT] = ABSENT
    now: Literal[True] = ABSENT
    lane: Annotated[float, ALT, lambda v: v >= 1 and whole(v)] = ABSENT
    cardKind: Annotated[Literal["issue", "followup", "test", "red", "release", "hand", "heal"], ALT] = ABSENT
    origin: Annotated[Origin, ALT] = ABSENT
    lockSec: Annotated[float, lambda v: v >= 0] = ABSENT
    serverSec: Annotated[float, lambda v: v >= 0] = ABSENT
    queueReadAt: Date = ABSENT
    dependsOn: list[float | str] = ABSENT  # the picked line's: what the issue's Depends on lines named at the pick (depsback(), lib/pick.sh)
    overlap: Annotated[str, nonempty] = ABSENT  # partial coverage and evidence for the build brief
    overlapAhead: Annotated[str, nonempty] = ABSENT
    issue_key: Annotated[str, nonempty] = key("key", ABSENT)  # the picked line's: tracker issue key (e.g. ENG-42) when provided by the tracker
    url: str | None = ABSENT  # the picked line's: tracker issue URL (or null when offline/local) when provided by the tracker; github line's: run URL
    runId: AStr = ABSENT  # github line's: GitHub Actions run id
    commit: AStr = ABSENT  # github line's: commit SHA pushed to conveyor/ci/<card>
    skippedBy: AStr = ABSENT  # github line's: who skipped the card's GitHub checks
    workflow: AStr = ABSENT  # a failed github line's: the workflow file
    job: AStr = ABSENT  # a failed github line's: the first failed job
    jobStep: AStr = ABSENT  # a failed github line's: the step that failed in that job
    fixRound: Annotated[float, lambda v: v >= 1 and whole(v)] = ABSENT  # a failed github line's: the fix round it gets, of fixRounds
    fixRounds: Annotated[float, lambda v: v >= 1 and whole(v)] = ABSENT
    parent: Annotated[float, lambda v: v >= 1 and whole(v)] = ABSENT  # the picked line's: a local review follow-up's parent issue (fupickfields(), lib/splithelpers.sh)
    rootIssue: Annotated[float, lambda v: v >= 1 and whole(v)] = ABSENT  # the picked line's: a local review follow-up's root issue (splitroot(), lib/splithelpers.sh)
    reloadSec: Annotated[float, lambda v: v >= 0] = ABSENT
    answerAt: Annotated[dict, ALT, lambda v: set(v) == {"decided", "read", "kept"} and all(x is None or (isinstance(x, str) and date(x)) for x in v.values())] = ABSENT  # a build start line's times after a decision, null when not known (anstimes(), lib/decision.sh)
    bookSec: Annotated[float, lambda v: v >= 0] = ABSENT
    willcheckLockSec: Annotated[float, lambda v: v >= 0] = ABSENT
    willcheckSec: Annotated[float, lambda v: v >= 0] = ABSENT
    entry: AStr = ABSENT
    speed: Speed | None = ABSENT
    testedits: Annotated[list[TestEdit], ALT] = ABSENT
    route: Annotated[Literal["proxy", "subscription"], ALT] = ABSENT
    speedcheck: ANum = ABSENT
    retriedWhy: AStr = ABSENT
    retriedBy: AStr = ABSENT
    waitSec: ANum = ABSENT
    wide: Wide | None = ABSENT
    pr: ANum = ABSENT
    doneLines: AStrs = ABSENT
    ran: AStrs = ABSENT
    checks: Annotated[Literal[True], ALT] = ABSENT
    split: Split | KeptSplit | EndedSplit | None = ABSENT
    grown: Grown | None = ABSENT
    rollout: list[Rollout] | None = ABSENT
    notesMissing: str = ABSENT
    releaseNotes: ReleaseNotes | None = ABSENT
    plan: Plan | None = ABSENT
    pick: Pick | None = ABSENT
    lint: Lint | None = ABSENT
    stop: Literal["go", "max-reviews", "rebased", "test-fix", "lint-fix", "land", "repeat", "new-p2"] | None = ABSENT
    flaky: Flaky | None = ABSENT
    testsSkipped: Literal["owner", "Foreman"] = ABSENT  # pushed: who pushed it with Push anyway (pushone())
    waitFor: Literal["release", "turn", "part", "cap"] | None = ABSENT
    healsFix: bool = ABSENT
    log: AStr = ABSENT
    brokeMain: str | None = ABSENT
    class_: str | None = key("class", ABSENT)
    waitsOn: str | None = ABSENT
    resumed: ANum = ABSENT
    resumedFix: Annotated[bool, ALT] = ABSENT
    resumedEmpty: Annotated[bool, ALT] = ABSENT
    resumeLost: Annotated[bool, ALT] = ABSENT
    fixSession: Literal["resume", "fresh", "lost"] = ABSENT  # a review or test fix's session (session1(), lib/session.sh)
    fixResumeMiss: Literal["missing", "agent", "model", "account", "sig", "age", "ctx", "compacted", "tools", "empty-reply"] = ABSENT  # why fixSession was lost (fixresumemiss(), lib/claudelast.sh)
    attemptAccounts: list[str | None] = ABSENT  # completed-attempt account aliases (null: default login) for rollover history
    attemptReasons: list[str] = ABSENT  # per-attempt fixed reason labels aligned with attemptAccounts (never raw API text or emails)
    codexCorrection: CodexCorrection = ABSENT  # original counts and bounds from the historical correction
    buildPrompt: Literal["full", "lean"] = ABSENT  # the rule Build prompt a build session started with (session1())
    port: Literal[True] | None = ABSENT
    alsoUsed: Annotated[list[AlsoUsed], ALT] = ABSENT
    cacheFirst: Annotated[CacheFirst | CodexFirst, ALT] = ABSENT  # Claude {read, write} or Codex {input, cached} for the first request or, on Codex, the first available turn
    diag: Annotated[Diag, ALT] = ABSENT
    misses: Misses | None = ABSENT
    missModels: AStrs = ABSENT
    proofLines: ProofLines | None = ABSENT
    waits: Annotated[list[Wait], nonempty] = ABSENT
    before: Literal["review"] | None = ABSENT
    replaces: list[Replaced] | None = ABSENT
    slices: Annotated[list[SliceFiles], nonempty] | None = ABSENT
    handed: Annotated[list[Handed], nonempty] | None = ABSENT
    tip: Annotated[str, commit] | None = ABSENT
    done: Literal["main"] | None = ABSENT
    amend: Amend | None = ABSENT
    decision: Decision | None = ABSENT
    skipped: Literal["owner"] | None = ABSENT
    wontfix: str | None = ABSENT
    # The fields of a newer engine's line that this schema does not know (load()), as they were.
    extra: dict = field(default_factory=dict, metadata={"extra": True})


FIELDS = {k: tp for k, tp, *_ in spec(CardRecord)}
NEED = sorted(k for k, _, req, _ in spec(CardRecord) if req)


def card_rules(r):
    """The record check's rules that join a line's fields, on a line whose fields are each of their type."""
    g = r.get
    step, result, of = g("step"), g("result"), g("of")
    proof = (g("speed") or {}).get("outcome")
    if proof == "small gain":
        proof = "ok"
    start_file = step == "start" and of == "file"
    return all((step == k) == (g(k) is not None) for k in ("split", "amend", "decision", "lint", "grown")) and all((
        g("wide") is None or (step == "bugproof" and result == "wide"),
        step != "bugproof" or (result == "skipped" and g("speed") is None) or (result == "wide" and g("speed") is None and g("wide") is not None)
        or (g("speed") is not None and (result == proof if proof else result in ("ok", "fail"))),
        g("speed") is None or step == "bugproof",
        step != "start" or of in ("build", "review", "fix", "test", "github", "file", "land", "rebase", "split", "fit", "lint"),
        step != "judge" or (of in ("review", "split", "hollow") and result in ("ok", "failed")),  # split: depsback() (lib/pick.sh)
        step != "warm" or result in ("ok", "failed"),
        "notesMissing" not in r or (step == "landed" and bool(g("notesMissing").strip())),
        "releaseNotes" not in r or (step == "relnotes" and result == "ok" and g("releaseNotes") is not None),
        step != "relnotes" or (result == "ok" and "releaseNotes" in r) or (result == "failed" and bool(g("reason").strip())),
        step != "land" or (result == "refused" and g("reason") in REFUSALS and conform(float, g("sec")) and g("sec") >= 0),
        step != "fit" or (result in ("ok", "failed") and g("fitKind") in FITS and g("kind") is None and conform(float, g("sec")) and g("sec") >= 0),
        g("fitKind") is None or step == "fit",
        g("port") is None or step == "rebase",
        g("waitFor") is None or (step == "start" and ((of == "land" and g("waitFor") in ("release", "turn", "part")) or g("waitFor") == "cap")),
        "healsFix" not in r or g("waitFor") == "turn",
        # A split part shut as done on main lands with done "main", no commit and no product.
        "passedOn" not in r or (step == "landed" and g("done") is None),
        step != "landed" or (len(g("sha")) > 0 and isinstance(g("product"), bool) and g("done") is None)
        or (g("done") == "main" and g("sha") == "" and g("product") is None),
        all(g(k) is None or step == "landed" for k in ("done", "zeroTests")),
        all(g(k) is None or step == "filed" for k in ("outside", "commitonly", "asked")),
        g("offService") is None or step == "worktree" or (step == "start" and of == "split"),
        g("rollout") is None or step == "review" or (step == "landed" and len(g("rollout")) > 0),
        all(g(k) is None or step == "picked" for k in ("tip", "testFile", "noIssue")),
        (g("reused") is None or isinstance(g("reused"), bool)) if step == "test" else g("reused") in (None, False) or isinstance(g("reused"), str),
        "waits" not in r or step != "start" or (of in ("test", "land") and g("waitFor") is None),  # HOLDSWAITS, lib/waits.sh
        all(k not in r or step == "picked" for k in ("lockSec", "serverSec", "queueReadAt", "dependsOn", "overlap", "overlapAhead", "key", "parent", "rootIssue")),
        "url" not in r or step in ("picked", "github"),
        all(k not in r or step == "github" for k in ("runId", "commit", "skippedBy")),
        all(k not in r or (step == "github" and result == "fail") for k in ("workflow", "job", "jobStep", "fixRound", "fixRounds")),
        ("fixRound" in r) == ("fixRounds" in r),
        "reloadSec" not in r or step == "start", "answerAt" not in r or (step == "start" and of == "build"),
        "bookSec" not in r or step == "review",
        all(k not in r or step in ("build", "fix") for k in ("willcheckLockSec", "willcheckSec")),
        g("brokeMain") is None or step == "test",
        g("slotWaitAt") is None or step == "test",
        g("runEnd") is None or step == "test",
        g("carriedSec") is None or step == "test",
        g("class") is None or step == "blocked",
        g("waitsOn") is None or step == "blocked",
        g("before") is None or step == "test" or (step == "start" and of in ("test", "lint")),
        g("flaky") is None or step == "pushed",
        g("excerpt") is None or step == "push",
        "timedOut" not in r or (step == "push" and g("kind") == "transport"),
        "actions" not in r or step == "push",
        "actionsWait" not in r or (step == "push" and g("kind") == "transport"),
        "stage" not in r or step == "push",
        "trust" not in r or step == "review",
        "scope" not in r or step == "review",
        "pingedAt" not in r or step == "warm",
        "portDiff" not in r or (step == "review" and "scope" not in r),
        ("stop" in r) == ("pass" in r or "rounds" in r),
        (step != "loopend" or (result == "ok" and g("stop") == "new-p2")) and (g("stop") is None or (step in ("review", "filed", "loopend") and all(conform(float, g(k)) and g(k) >= 0 for k in ("pass", "rounds")))),  # loopend: new-p2 alone (cardfix(), lib/card.sh)
        g("skipped") is None or (step == "test" and result in ("skipped", "fail")),
        g("mutation") in (None, False) or step in ("test", "build", "fix"),
        "hidden" not in r or step == "test" or (step == "blocked" and isinstance(g("hidden"), dict) and g("hidden").get("seen") is True), "landedDiffers" not in r or step == "landed",
        g("mutationResumes") is None or g("mutationResumes") is False or (step in ("build", "fix") and g("mutation") not in (None, False) and g("mutationResumes") >= 0 and g("mutationResumes") == int(g("mutationResumes"))),
        g("proofLines") is None or step == "review",
        g("split") is None or result == {"split": "split", "ended": "ended"}.get(g("split")["verdict"], "kept"),
        g("amend") is None or result == "ok",
        g("decision") is None or result == "ok",
        g("wontfix") is None or (step == "build" and result == "ok"),
        all(g(k) is None or start_file for k in ("plan", "replaces", "handed")),
        g("slices") is None or (start_file and isinstance(g("replaces"), list)),
        g("lint") is None or result in ("pass", "findings", "error"),
        g("grown") is None or (result in ("kept", "split") and (g("grown")["verdict"] == "split") == (result == "split")),
    ))


def needok(r, k):
    return conform(FIELDS[k], r.get(k))


def good(r):
    """The record check's good: the line is one whole record of a known step."""
    try:
        return isinstance(r, dict) and set(r) <= set(FIELDS) and all(k in r for k in NEED) \
            and all(conform(FIELDS[k], v) for k, v in r.items()) and card_rules(r)
    except (TypeError, ValueError, KeyError, AttributeError):
        return False


def why(r):
    """The record check's why: the field refused, in the order it tries them: a name it does not know, a required one
    left out, the first whose removal makes the line pass, a required one other than the step not of its type, on a
    line of a step this schema does not know the first other field not of its type; else the step."""
    if not isinstance(r, dict):
        return "(not an object)"
    ks = sorted(r)
    s = r.get("step")
    return next(itertools.chain((k for k in ks if k not in FIELDS), (k for k in NEED if k not in r),
                                (k for k in ks if k not in NEED and good({x: v for x, v in r.items() if x != k})),
                                (k for k in NEED if k != "step" and not needok(r, k)),
                                (k for k in ks if isinstance(s, str) and s not in STEPS and k not in NEED and not conform(FIELDS[k], r[k]))), "step")


def kind(r):
    """The record check's kind: unknown when only a name this schema does not know refuses the line (a newer engine
    wrote it: a field, or a step whose line's other required fields pass and whose every known field is of its type),
    else bad."""
    if not isinstance(r, dict):
        return "bad"
    k = {x: v for x, v in r.items() if x in FIELDS}
    s = k.get("step")
    return "unknown" if good(k) or (isinstance(s, str) and s not in STEPS and all(needok(k, f) for f in NEED if f != "step")
                                     and all(conform(FIELDS[f], v) for f, v in k.items() if f != "step")) \
        else "bad"


def check(lines, decode=json.loads):
    """Each line the record check refuses, as (line number from 1, field, kind)."""
    out = []
    for n, line in enumerate(lines, 1):
        try:
            r = decode(line)
        except ValueError:
            out.append((n, "(not JSON)", "bad"))
            continue
        if not good(r):
            out.append((n, why(r), kind(r)))
    return out


def refused(r):
    """Why a card line must not be appended, naming its field; None when it may be (the module's docstring)."""
    if not isinstance(r, dict):
        return "not one JSON object"
    for k in sorted(r):
        if k not in FIELDS:
            return f"field {k}: not a field of a card line (misspelled?)"
        if not conform(FIELDS[k], r[k]):
            return wrongtype(k, FIELDS[k], r[k])
    return None


def load(r):
    """The line as a CardRecord (the module's docstring)."""
    if not isinstance(r, dict):
        raise SchemaError("(not an object)", "a card line is one JSON object")
    known = {}
    for k, tp, req, name in spec(CardRecord):
        v = r.get(k, ABSENT)
        if v is not ABSENT and not conform(tp, v) and not (k == "step" and isinstance(v, str)):
            raise SchemaError(k, wrongtype(k, tp, v))
        if v is not ABSENT or req:
            known[name] = v
    return CardRecord(**known, extra={k: v for k, v in r.items() if k not in FIELDS})
