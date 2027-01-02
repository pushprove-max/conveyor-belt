// SPDX-License-Identifier: Apache-2.0
// What /pulse shows, read from one fetch: the Conveyor snapshot (`conveyor.sh snapshot`) of every record the
// host file (~/.config/conveyor/host.json) names, the Fast lane's worktree, the Research lane's last session activity and
// the Board's usage limit. This module parses those texts and turns them into the lines each view draws; it reads nothing itself.
import { C, clockOf, cols, fitWidth, fmtSec, fmtStep, gauge, modelName, plain, resetIn, since, spread, tokens, usd, workMark } from './elements'
import type { Line, Seg } from './elements'
// The Board's one source of a card's pick place and of the open follow-ups (followups()): it sets DASH_FOLLOWUPS.
import '../.claude/dashboard/parts/app-followups.js'
// The Board's one source of a split's umbrella rules (splitUmbrella, splitNotBuilt): it sets DASH_SPLIT.
import '../.claude/dashboard/parts/app-split.js'
import '../.claude/dashboard/parts/app-worker.js'
// The Board's one source of when Push anyway is offered and what its second press says: it sets DASH_PUSH_ANYWAY.
import '../.claude/dashboard/parts/push-anyway.js'
// The Board's one read of a window's Cost by step, Time in each step and By model, which /pulse shares with the Board
// and the Desktop view (rateWinOf): it sets DASH_METRICS_READ.
import '../.claude/dashboard/parts/metrics-read.js'
// The shared remote check warning and link rules (httpsUrl(), ciWarningText(), redNames(), repairRows()): sets DASH_REMOTE_CI.
import '../.claude/dashboard/parts/remote-ci.js'
// The shared GitHub Actions view model and formatting helpers: sets DASH_GITHUB_RUNS.
import '../.claude/dashboard/parts/github-runs.js'

const remoteCiApi = (globalThis as unknown as { DASH_REMOTE_CI: {
  httpsUrl: (u: unknown) => string
} }).DASH_REMOTE_CI

export type GithubRunItem = {
  kind: string; rawKind?: string; unknownKind?: boolean; state: string; label?: string; dedupKey?: string
  repo: string; runId: string; card?: string | null; issue?: number | null; purpose?: string | null
  version?: string | null; workflow?: string | null; sha?: string; url?: string
  job?: string | null; step?: string | null; jobStep?: string | null; reason?: string; asOf?: string | null
  startedAt?: string | null; endedAt?: string | null; unresolved?: boolean; prep?: unknown
  machines?: { done: number | null; failed: number | null; running: number | null; configured: number | null } | null
  files?: { done: number | null; of: number | null; failed: unknown } | null
  rerun?: Record<string, unknown> | null; coverage?: string | null
  jobs?: { done: number; of: number } | null; done?: number | null; of?: number | null; unit?: string | null
  checks?: unknown[]; repair?: { name: string; card: string | null; title: string; chip: string; tone: string; text: string }[]
  cards?: number | null; inBand?: boolean
  inline?: { mode: string; state: string; sha: string; names: string[]; redNames: string[]; cards: number | null
    repair: { name: string; card: string | null; title: string; chip: string; tone: string; text: string }[]
    warning: { text: string; url: string; linkLabel: string; chip: string; tone: string } | null
    warningText: string; url: string; inBand: boolean; before?: string } | null
}
type GhProgress = { bar: { done: number; of: number; label: string } | null; chips: { tone: string; label: string }[] }
const ghRuns = (globalThis as unknown as { DASH_GITHUB_RUNS: {
  ACTIVE_STATES: Set<string>
  collect: (input: unknown, nowMs?: number) => GithubRunItem[]
  bandItems: (items: GithubRunItem[], nowMs?: number) => GithubRunItem[]
  expiresAtMs: (item: GithubRunItem) => number | null
  cardInline: (card: unknown, live: unknown) => { before: string; since: string | null; after: string; url: string } | null
  cardProgressOf: (card: unknown, live: unknown) => { done: number; of: number; count: string; longCount: string } | null
  pushInline: (ci: Loop['remoteCi'], cardOf?: (id: string) => unknown, repoUrl?: string) => NonNullable<GithubRunItem['inline']> | null
  pushDisplay: (ci: GithubRunItem['inline'], opts?: { markdown?: boolean }) => { chipTone: string; chipLabel: string; summary: string; useWarningDetail: boolean; linkUrl: string; linkLabel: string } | null
  bandSummary: (items: GithubRunItem[]) => string
  fixSummary: (f: unknown) => string
  tagOf: (item: GithubRunItem) => { label: string; tone: string; accent: string }
  titleOf: (item: GithubRunItem) => string
  progressOf: (item: GithubRunItem) => GhProgress | null
  detailOf: (item: GithubRunItem, opts?: { markdown?: boolean }) => string
} }).DASH_GITHUB_RUNS

export const pushInline = ghRuns.pushInline

// Look up a belt card's status summary for DASH_REMOTE_CI.repairRows(), matching units-data.js makeCardOf().
export const githubCardOf = (snap: Snap) => (cardId: string, repo = '') => {
  if (!cardId) return null
  const own = snap.own ?? ''
  const c = (snap.belt ?? []).find(x => (!repo || (x.repo || own) === repo) && (x.card === cardId || x.entry === cardId))
  if (!c) return null
  const at = c.step === 'github' ? 3 : (STEP_AT[c.step] ?? -1)
  const chip = c.githubFix ? 'Fixing'
    : c.step === 'github' ? 'Waiting on GitHub'
      : worker.step(c, STEP_NAMES[at]) || c.step || 'Building'
  return { title: c.title || '', chip, tone: c.githubFix ? 'warn' : 'info' }
}

// Normalized GitHub Actions items currently visible in Terminal Pulse for snap at now.
// Keeps real repo identity separate from boardFrom()'s empty-string own-project display convention.
export const githubRunsOf = (snap: Snap, now: number): GithubRunItem[] => {
  const own = snap.own ?? ''
  const recOf = (repo: string) => repo || own
  const cardOf = githubCardOf(snap)
  const ghProjects = snap.loops.map(l => {
    const repo = recOf(l.repo)
    const raw = (snap.githubRuns ?? []).find(r => recOf(r.repo) === repo)
    return {
      repo,
      repoUrl: l.repoUrl,
      cards: (snap.belt ?? []).filter(c => recOf(c.repo) === repo),
      suites: raw ? raw.suites : (snap.suites ?? []).filter(s => recOf(s.repo) === repo),
      fullTestRuns: raw?.fullTestRuns ?? [],
      githubJobs: raw ? raw.githubJobs : [],
      remoteCi: l.remoteCi,
    }
  })
  return ghRuns.bandItems(ghRuns.collect({ projects: ghProjects, cardOf }, now), now)
}

// Whether any visible GitHub Actions item draws a clock that advances with now (elapsed or `ago`), even on an empty belt.
export const hasActiveGithubRun = (snap: Snap, now: number): boolean =>
  githubRunsOf(snap, now).some(item => {
    const startMs = item.startedAt ? Date.parse(item.startedAt) : NaN
    const endMs = item.endedAt ? Date.parse(item.endedAt) : NaN
    return (ghRuns.ACTIVE_STATES.has(item.state) && Number.isFinite(startMs) && !Number.isFinite(endMs))
      || (!Number.isFinite(startMs) && Number.isFinite(endMs))
  })

// Whether any GitHub Actions item shown at shownAt crosses its expiry window by nowMs.
export const hasExpiredGithubRun = (snap: Snap, shownAt: number, nowMs: number): boolean =>
  nowMs > shownAt && githubRunsOf(snap, shownAt).some(item => {
    const exp = ghRuns.expiresAtMs(item)
    return typeof exp === 'number' && Number.isFinite(exp) && exp > shownAt && nowMs >= exp
  })

// Where the session sits, from `git rev-parse --git-dir --git-common-dir --show-toplevel`: the views are on by default
// in main, where the Foreman runs, off in every other worktree (a card's, a lane's).
export const seatFromGit = (stdout: string): { seat: 'main' | 'worker'; main: string } | null => {
  const [gitDir, common, top] = stdout.trim().split('\n')
  if (!gitDir || !common || !top) return null
  const main = common.replace(/\/\.git$/, '')
  return { seat: gitDir === common ? 'main' : 'worker', main }
}

// A card or an issue of one record. `repo` is '' for the session's own project (the fetch's own), else the record's
// name, so another project's #12 is never read as this one's.
// name: what a main-red fix card (issue 0) is shown as, "Main is red (<commit>)", as the snapshot gives it; else ''.
// part: a split part's place in its split, as the snapshot gives it (`part: {n, of}`); null when it gives none.
type Ref = { repo: string; issue: number; title: string; name?: string; part?: { n: number; of: number } | null }
type Card = Ref & { card: string }
// One finished review: counts is null for a review recorded before findings were counted (never zeros). judge is what
// the review's judge made of it: how many findings it accepted and declined, and go when the review's GO came
// from it declining every finding; null for a review the judge did not run on (the snapshot's {ran: false, why}).
const LEVELS = ['P0', 'P1', 'P2', 'P3'] as const
type Judged ={ accepted: number; declined: number; go: boolean }
export type Review = { round: number; verdict: string; counts: Record<(typeof LEVELS)[number], number> | null; fixed: boolean; judge: Judged | null }
// What Conveyor measured of a card, as the snapshot's `metrics` gives it: seconds of each part of its life, its
// diff, findings, weekly limit points, tokens and dollars. Every field a reading was not taken for is null, and is shown
// as missing, never as 0. null for the whole: a snapshot from before the measurements.
export type Metrics = {
  leadSec: number | null; cycleSec: number | null; queueSec: number | null; slotSec: number | null; buildSec: number | null; reviewSec: number | null
  fixSec: number | null; testSec: number | null; landSec: number | null; pushSec: number | null; waitMaxSec: number | null
  diff: { files: number; added: number; removed: number } | null; findings: Record<(typeof LEVELS)[number], number> | null; limitUsed: number | null
  reviews: number | null; rebuilds: number | null; retries: number | null; depth: number | null; followups: number | null; blockClass: string | null
  // usd is null when a step has no price (unpriced: how many; each step of the timeline says why); usdKnown, the
  // dollars of those that are priced (null from a snapshot that does not give them); estimate, true when one is an estimate.
  tokens: number | null; usd: number | null; unpriced: number | null; usdKnown: number | null; estimate: boolean; timeline: TimelineStep[]
}
// One finished step of a card, as the dashboard's detail shows it: seconds, tokens, dollars, the model it was priced
// at, findings (a review), test counts (a test run) and the session's own account (turns, API seconds, tool calls,
// refused calls, cache hits, the models that ran). unpriced: why it has no price (null when it has one).
export type TimelineStep = {
  step: string; result: string; sec: number | null; tokens: number | null; usd: number | null; model: string | null; effort: string | null; unpriced: string | null
  // estimate: true when its dollars are an estimate (its usage was read only in part, or not at all).
  estimate: boolean
  counts: Record<(typeof LEVELS)[number], number> | null
  tests: { files: number | null; total: number | null; passed: number | null; failed: number | null; skipped: number | null } | null
  stats: { turns: number | null; apiSec: number | null; tools: Record<string, number> | null; refused: number | null; cacheHit: number | null; models: string[] | null } | null
}
// When a card's work was first picked up: start (a card resumed from a kept patch counts the cards whose
// work it resumes: their first start), its own pickedAt, priorSec (those earlier cards' seconds) and totalSec (pick-up
// to the end; null while it is open, when the time since pickedAt is added). The time it sat queued is in none of them.
export type Times = { start: number | null; pickedAt: number | null; priorSec: number; totalSec: number | null }
// A blocked card is off the belt: its reviews and its track (the step it stopped in is failed, with the seconds that
// step ran) come with it here. parent: the issue whose card filed it as a follow-up (null for any other).
// The Foreman's note on a blocked card (the snapshot's foreman, foreman/note.sh): what it does about it, since when, and
// ask: the card waits for the owner's answer to a picker.
export type ForemanNote = { note: string; ask: boolean; since: number | null }
// waitsOn: on a blocked card, the sibling card it waits on (the snapshot's needsYou.blocked waitsOn), null when it
// waits on none, absent when the snapshot does not say (the Actions tab offers Retry fresh only on null). push: a
// failed push. Only a merged blocked fix (pushFix) can take card actions.
// check: on such a card, the check its push failed (needsYou.blocked check): it is not
// pushed again until a fix lands on main (checkheld(), conveyor/lib/push.sh). fixLanded: on such a card, set once its fix
// card has landed (needsYou.blocked fix.state landed), to that card ('' when the snapshot names none): the fix is on main.
// from: on a live feed's card, where its snapshot was read (boardOfFeed): the ssh target (empty for this machine, null when the feed
// does not name it) and the record's main; absent on the host's own board, which the host file names. Its files are
// read, and its actions sent, only there. shots: a card waiting for a yes to a visible change, its Before and After
// pictures (shotsPart).
export type Need = Card & Times & { yes: boolean; text: string; since: number | null; parent: number | null; reviews: Review[]; track: Track | null; metrics: Metrics | null; foreman?: ForemanNote | null; noForeman?: string; waitsOn?: string | null; push?: boolean; pushFix?: boolean; check?: string; fixLanded?: string; shots?: Shots; from?: { ssh: string | null; main: string } }
// The Before and After pictures of a card waiting for a yes to a visible change (Shots), from the snapshot's
// needsYou.waiting shots (yesshots(), conveyor/pylib/snapshot/parts.py) as the Board's shotsOf() reads them: only while
// they were kept for the card's patch as it is now (shots.patch is its patch), of the first screenshot whose name is of
// a kept PNG, the first with a Before where one has it. base: the full hash of the base commit, null when the snapshot
// gives none (the Before capture failed: beforeError); before: its Before screenshot (beforeFile), null where none was
// taken, its name is not of a kept PNG, or there is no base commit, as a picture with no commit could show any earlier
// main. None at all with no such screenshot.
export type Shots = { base: string | null; before: string | null; after: string }
const SHOT = /^[0-9a-f]{40,64}\.png$/
const shotsPart = (x: any): { shots?: Shots } => {
  const s = x?.shots
  if (!s || typeof s !== 'object' || typeof x.patch !== 'string' || x.patch === '' || s.patch !== x.patch || !Array.isArray(s.shots)) return {}
  const base = typeof s.baseCommit === 'string' && /^[0-9a-f]{40,64}$/.test(s.baseCommit) ? s.baseCommit : null
  const list = s.shots.filter((y: any) => typeof y?.file === 'string' && SHOT.test(y.file))
    .map((y: any) => ({ after: y.file as string, before: base && typeof y.beforeFile === 'string' && SHOT.test(y.beforeFile) ? y.beforeFile as string : null }))
  const pair = list.find((y: { before: string | null }) => y.before) ?? list[0]
  return pair ? { shots: { base, ...pair } } : {}
}
// The snapshot's track: the six steps Build, Review, Fix, Test, Land, Push, each done, now, skipped, failed or
// todo with its measured seconds (Review and Fix with their rounds n, Review with the rule's of, Push with the
// follow-ups filed). at is the step in progress (null on a card that has ended), label what it is doing, since when that
// began, reason why Push failed, kept how the card took up its issue's kept patch (its worktree line's reason: null
// when that line gives none). No time is estimated from past cards. A track of any other shape (an older loop's) is none.
// files: the test files run of all in the Test step, over: how many more ran than were selected (run is never above of), and now: the file that runs now and when it began; tests: its tests done of all, and failed (none until it gives them).
// list: the list of tests that step's run was given: the files its change touches (changed, files: how many) or the
// whole suite (null when the pack sets no test.list). grown: the files of its change before and after it was split for
// its size (null when it was not).
const STATES = ['done', 'now', 'skipped', 'failed', 'todo'] as const
export const STEP_NAMES = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'] as const
// replyFix: on Build, the fix the Done-when check on the build's reply started (track.jq): 'now' while it runs, 'done' after.
// lintFix: on Build, the review gate's lint fix after the build, the same; on Fix, 'now' while the landing gate's lint fix
// runs, or the review gate's after a review or test fix round; on Land, 'now' while the review gate's lint fix after a rebuild runs.
export type Step = { name: string; state: (typeof STATES)[number]; ready: boolean; sec: number | null; n: number | null; of: number | null; followups: number | null; replyFix: 'now' | 'done' | null; lintFix: 'now' | 'done' | null }
export type Track = { steps: Step[]; at: number | null; label: string; since: number | null; reason: string | null; kept: string | null; files: { run: number; of: number | null; over: number | null; now: { file: string; at: number | null } | null } | null; tests: { done: number; of: number; failed: number } | null; list: { mode: 'changed'; files: number } | { mode: 'whole' } | null; grown: { before: number; after: number } | null }
// reading is false while no token of the card has been read: its dollars are then "no reading yet", never $0; atEnd: in
// that time the running session's route reports no usage until its step ends: "cost shown when the step ends".
// tokens: the card's fresh tokens so far, both seats together (null when the snapshot does not give them).
// live: the running step as it streams: what it is doing now, its turns so far and when it last printed.
export type Live = { step: string; action: string; actionAt: number | null; turns: number | null; lastOutputAt: number | null; github?: Record<string, unknown> }
const worker = (globalThis as unknown as { DASH_WORKER: {
  words(action: string): string
  description(card: Belt, live: Live | null): string
  step(card: Belt, name: string | undefined): string
  current(card: Belt): Live | null
  clock(start: number | null, last: number | null, now: number): { text: string; warn: boolean }
} }).DASH_WORKER
// A card's dollars: usd, null while a step of it has no price; usdKnown, the dollars of its steps that are priced, and
// notPriced, how many are not (null and 0 from a snapshot that does not give them); estimate, true when a step is
// priced as an estimate (its usage was read only in part, or not at all).
export type Priced = { usd: number | null; usdKnown: number | null; notPriced: number; estimate: boolean }
export type Belt = Card & Times & Priced & { entry?: string; step: string; review: number | null; of: number | null; stepAt: number | null; model: string | null; tokens: number | null; reading: boolean; atEnd: boolean; parent: number | null; umbrella: number | null; reviews: Review[]; track: Track | null; metrics: Metrics | null; live: Live | null; waitsOn: Card | null; githubFix?: Record<string, unknown> }
// room: why the machine holds it back ("waiting for a machine slot: ..."), "" when it does not. release: the version
// of the release it waits for while the release limit keeps it off the belt, "" when it does not.
export type Queued = Ref & { priority: string; followup: boolean; retried: boolean; parent: number | null; umbrella: number | null; room: string; release: string }
// An open issue that depends on one still open: not picked until each of waitsFor has closed. states: why each of
// them does not move (the snapshot's waitsOn: held, blocked, building, queued, ...), by its number; none from an older engine.
export type Waiting = Ref & { waitsFor: number[]; states: Record<number, string>; umbrella: number | null }
// An open parent issue (one with GitHub sub-issues, its parts): done of all its parts are closed or built (landed with
// no card of them open: the snapshot counts them), notClosed of the done ones are still open on GitHub, and inFlight
// are those on the belt. A card, queued issue or waiting issue that is a part has umbrella: its parent's number.
export type Umbrella = Ref & { done: number; all: number; notClosed: number; inFlight: number[] }
// An open issue labelled awaiting-deploy: built and merged, waiting for your PROD deploy. since: when it got the label.
export type Deploy = Ref & { since: number | null }
// push: the state of its Push step (now while the push runs, failed when it failed or GitHub left the issue open).
// waits: what it waits for while no step of it runs (its track's label with at null: with push off, "Landed, waiting
// for Push landed"), else null. split: the umbrella of a split, closed on its split line (splitRoot), which landed
// nothing, so no landing count counts it; closed is true for it too. notBuilt: such an umbrella whose parts were filed
// (issues or cards with no issue), which still have to land: not already fixed (splitNotBuilt). asked: what the
// owner's FILE answers filed, each an issue number or the card id of a follow-up card.
export type Landed = Card & Times & Priced & { closed: boolean; split: boolean; notBuilt: boolean; at: number | null; reviews: number; rounds: Review[]; followups: (number | string)[]; asked: (number | string)[]; pushed: boolean | null; issueOpen: boolean; parent: number | null; push: Step['state'] | null; waits: string | null; metrics: Metrics | null }
// queue is null when no record's queue was read (gh did not list the issues); queueMore: a record gave its full ten,
// so more may wait behind them; readyMore: a record's pick order has an issue pick may take whose parent (or itself) its ten do not list. todayUsd is the dollars of today's priced steps, todayLeftOut how many
// steps of today it leaves out for having no price and todayEstimate how many of it are priced as an estimate; todayUsd is null when a record was not read or its price table
// could not be run. waits: the issues that wait on another, every record's.
// loops: each record's loop as its control record makes it: running, paused, stopped, "paused by guard"
// or "control record unreadable" ("" when the snapshot does not say), reason: why it picks nothing ("" when the
// snapshot gives none), and loop: whether its process runs. judgeDeclined: when each finding the judge declined was
// declined, from every record's declined list, each line once. suites: each record's whole-suite runs (the snapshot's
// suites: a release's suite, the full test), under way (ended null) or ended; rerun: while a release's failed cases run
// again, the pass under way ({pass, of, done: its files done, failed: its files failed, at: when it last moved}), else
// null. building: the running
// loop's cards counted against its builder cap (cap; null with no cap) at its last turn, every card on the belt but one
// that lands; null when no loop runs or the snapshot does not say. behind: the snapshot is behind its card records or
// loop.json (it carries recordsNow: `conveyor.sh snapshot`), as the Foreman takes it; now: then the running loop's count
// as loop.json gives it now, null when no loop process lives or the loop has not counted a turn yet (and when not
// behind). onBelt: the record's
// cards on the belt; landing: those of them the cap does not count: landing or landed, in Push, or parked; parked: those
// of landing that wait for the answer to a decision (absent with none). waiting: the
// loop's count of its cards that wait and do no work, on another card or for main to change (health.waitingCount;
// while behind, recordsNow's, the loop's count now, when it has one); null when the snapshot does not say. testSkip:
// the project's rule Skip the Test step (the snapshot's testSkip), null when the snapshot does not say (an older
// engine): true leaves the Test column out of its BUILD MATRIX (matrixTable()). landingPr: the number of the open
// landing pull request of Land as pr (landingPrOf()), absent with none; prWait: how many cards wait in it (its card
// count, never fewer than the cards prCardsOf() finds). Those cards are off the belt: the BUILD MATRIX has no row for them.
// followups: the follow-up cards among its cards on the belt (followupsOf()), for its ON THE BELT head (projectHead()).
export type RemoteCi = { mode: 'on' | 'off' | 'unconfigured' | 'unknown'; sha?: string; names?: string[]; state?: string; reason?: string; url?: string; unpushed?: number | null; checks?: unknown[]; repair?: Record<string, unknown>; cards?: number | null; landingParent?: Record<string, unknown> | null }
export type Loop = { repo: string; state: string; reason: string; loop: boolean | null; building: number | null; waiting: number | null; behind: boolean; now: number | null; cap: number | null; onBelt: number; landing: number; parked?: number; followups?: number; testSkip?: boolean | null; landingPr?: number; prWait?: number; machinePaused?: boolean | null
  mode?: 'run' | 'pause' | 'stop' | null; stays?: number
  full?: { command: boolean; running: boolean; suiteStarts?: boolean } | null
  remoteCi?: RemoteCi; repoUrl?: string
  // from: as a Need's, on each project but the session's own, also on the host's own board (boardOf, recordAt; an ssh of
  // null there: the fetch names no place). noPushCount, noSuites: the snapshot gives no list of
  // landed cards not pushed, or no suites (an older engine), so a count of 0 or no run is not what it says.
  from?: Need['from']; noPushCount?: boolean; noSuites?: boolean }
// machine: where a release's suite runs when that is not this machine ({kind: ssh or devbox, name, step: the step the run
// is at (start, setup, checkout, run, map, results, done), given: a devbox's lease went back}), else null. coverage:
// "running" while a release's run makes the coverage map after its suite; suiteResult: the suite's result (passed or
// failed) once it ended; both '' in a record from an older engine. step: a release's step (release-prep or release), ''
// when the record does not say; tag: for a release, the newest release tag on main (the snapshot's release.tag), ''
// when not read and for a full test: when Release without tests is offered (parts/release-skip.js) reads both, and
// closing: the run ended but still holds the release lock as it gives back its box (false from an older engine).
// suiteStarted: when a release's tests started (null before, and from an older engine); reusedWhole: a release that
// reused a pass of every file (its reused.ran is empty), so no test ran. waited: a release-prep of an older engine
// that waited on its notes card (its record's notes.card, relnoteswait(), kept when it is stopped): that run ran no test.
export type Suite = { repo: string; kind: string; version: string; step: string; tag: string; sha: string; since: number | null; ended: number | null; state: string; done: number | null; failed: number | null
  coverage: string; suiteResult: string; closing: boolean; suiteStarted: number | null; reusedWhole: boolean; waited: boolean; ownPass: boolean
  machine: { kind: string; name: string; step: string; given: boolean } | null
  rerun: { pass: number; of: number | null; done: number | null; failed: number; at: number | null } | null }
// A project's release notes drafts in the state folder (the snapshot's release.drafts: each version with a draft, kept
// there after its release too) and its newest release tag on main (release.tag, '' when none or not read); none from an
// older engine. The Actions tab's Release notes <version> line reads both (hooks/actions.ts).
export type Drafts = { repo: string; tag: string; versions: string[] }
// A project's push (the snapshot's health): running, the push in progress (pushing: stale when its process is gone and
// it did not end; stage, a key of PUSH_STAGE; line, the newest line of its log; search, the run in progress of the search
// for the landing that broke a file, else null), last, the last push that ended
// (pushLast: by loop, now for Push now, full for Push landed; started false when it never reached a commit, why then;
// ahead, the commits of main at its end the remote still lacks), unpushed, how many landed commits wait for a push, and
// anyway, what a second press of Push anyway does and the commit it pushes (null: not offered).
export type Push = {
  repo: string; unpushed: number; batch: boolean; unknown?: string; anyway?: { ask: string; at: string } | null
  running: { since: number | null; sha: string; stage: string; pid: number | null; log: string; line: string; sec: number | null; stale: boolean; search: PushSearch | null } | null
  last: { at: number | null; by: string; started: boolean; why: string; sha: string; ok: boolean; ahead: number | null; check: string; log: string; stopped: { by: string; why: string } | null } | null
}
// own: the session's own project, whose cards carry no project name ('' or absent: none is). session: its name also when
// own is '' because its snapshot did not read, or the live feed has it in another checkout or not at all ('' or absent:
// this checkout is no record of the host file). foremanHas: the blocked
// cards the Foreman works on (a note that is not a question to the owner), apart from needs. projects: every record of
// the host file in its order, its snapshot read or not (the METRICS lines' by project; absent: those of loops).
export type GithubRunInput = { repo: string; suites: unknown[]; githubJobs: unknown; fullTestRuns?: unknown[] }
export type Snap = { projects?: string[]; own?: string; session?: string; pushes?: Push[]; loops: Loop[]; needs: Need[]; foremanHas?: Need[]; belt: Belt[]; queue: Queued[] | null; order?: { repo: string; issue: number; umbrella: number | null }[]; queueMore: boolean; readyMore: boolean; waits: Waiting[]; held: [string, number][]; cards?: number; followups?: Followups; badDeps?: Ref[]; deploy: Deploy[]; landed: Landed[]; landedCount: number; todayUsd: number | null; todayLeftOut?: number; todayEstimate?: number; judgeDeclined: number[]; suites?: Suite[]; githubRuns?: GithubRunInput[]; drafts?: Drafts[]; umbrellas: Umbrella[]; unpushed?: { repo: string; issue: number }[]; kept?: { repo: string; at: number; why: string; every: number | null }[]; rates?: Rates[]; pipeline?: Pipeline[] }
// A follow-up held for a finding on a pipeline file, in Needs you (the snapshot's needsYou.pipeline). from: as a Need's.
export type Pipeline = { repo: string; issue: number; title: string; from?: Need['from'] }
export type Fast = { state: 'none' | 'unread' | 'norecord' | 'config' } | { state: 'ok'; branch: string; ahead: number; dirty: number; subject: string }
export type Research = { state: 'none' } | { state: 'ok'; lastAt: number | null }
// projectedPct: the limit file's projection.projectedPct, the used percent the limit reaches at the reset at the rates of
// the last 24 hours; absent when the file gives none.
export type CliLimit = { cli: 'claude' | 'codex' | 'antigravity'; label: string; pct: number | null; resetsAt: number | null; fiveHourPct?: number | null; fiveHourResetsAt?: number | null; readAt: number | null; stale: boolean; error?: string | null }
export type TodayCostPart = { name: string; usd: number | null; leftOut: number }
export type TodayCost = { usd: number | null; leftOut: number; estimate: number; partial: boolean; parts: TodayCostPart[] }
export type Limit = { pct: number | null; resetsAt: number | null; readAt: number | null; stale: boolean; projectedPct?: number; clis?: CliLimit[]; todayCost?: TodayCost }
// One window of the snapshot's metrics.rates (h24 or d7), for the METRICS lines: its figures per running hour, those of
// the period before (prev), and the Board's read (.claude/dashboard/parts/metrics-read.js) of the dollars, share and
// dollars per landed card of each model step (build, review, judge, fix), the median and 90th percentile of each step's
// time per landed card (those with a median), and the dollars per landed card of each model with its steps (the most
// first; past the fifth of more than six, one row `other`); and one entry a bucket, oldest first, with null figures for
// an idle bucket.
export type RateWin = { hours: number; runningHours: number; landed: number; usd: number | null; leftOut: number; estimate: number
  cardsPerHour: number | null; usdPerHour: number | null; perLandedUsd: number | null; cycleSec: number | null; firstReviewPass: number | null; blockRate: number | null
  byStep: { name: string; usd: number | null; share: number | null; per: number | null }[]; buckets: { cards: number | null; usd: number | null; per: number | null }[]
  stepSec: { name: string; p50: number; p90: number | null }[]
  models: { name: string; usd: number; tokens: number | null; estimate: boolean; steps: string[]; share: number | null }[]
  // exact: the period before has no step left out and none priced as an estimate (its dollars can be compared).
  prev: { landed: number | null; runningHours: number | null; usd: number | null; leftOut: number; estimate: number
    cardsPerHour: number | null; usdPerHour: number | null; perLandedUsd: number | null
    cycleSec: number | null; firstReviewPass: number | null; blockRate: number | null; exact: boolean } | null }
// A record's rates: its two windows and the figures of metrics.projection that need no limit.
export type Rates = { repo: string; h24: RateWin; d7: RateWin; queueEmptyHours: number | null; dayUsdAtMidnight: number | null }
// snap is null when no record's snapshot could be read; note then holds the note every view shows instead, with
// the Foreman indicator still under it.
// The Foreman indicator (foremanOf): null where no Foreman is expected; else listening or not, why not, and the line
// of details under it.
export type Foreman = { ok: boolean; why: string; detail: string }
// The plugin problems the Foreman noted (conveyor/foreman/stop.sh): how many, and the file they are in.
export type PluginBugs = { n: number; path: string }
// The test map (conveyor/lib/testmap.sh mapstate()): a run making it, with the test files run of how many and when it
// started; a run that failed and why; off; not made yet; or made, with the source and test files it maps and the
// commits it is behind main (null for a map the project keeps itself).
export type TestMap = { state: 'running'; done: number; of: number; started: number | null } | { state: 'failed'; why: string } | { state: 'off' } | { state: 'none' }
  | { state: 'made'; sources: number; tests: number; age: number | null }
// boardUrl: the Board's address on this machine (units.tsx nameBoardUrl), which the Actions tab's links start with.
// session: the session's own project as the last fetch that answered named it, known also with no snap ('' or absent: not named).
export type State = { now: number; snap: Snap | null; session?: string; note: string; notes: string[]; host: string; limit: Limit | null; fast: Fast; research: Research; foreman?: Foreman | null; pluginBugs?: PluginBugs | null; testMap?: TestMap | null; engine?: string | null; boardUrl?: string }

const time = (v: unknown) => { const t = typeof v === 'string' ? Date.parse(v) : NaN; return Number.isFinite(t) ? t : null }
const num = (v: unknown) => (typeof v === 'number' && Number.isFinite(v) ? v : null)
const filedIds = (v: unknown): (number | string)[] => Array.isArray(v) ? v.filter(n => num(n) !== null || (typeof n === 'string' && n !== '')) : []
const one = (v: unknown) => (typeof v === 'string' ? v.replace(/\s+/g, ' ').trim() : '')

// The fetch's answer (hooks/units-fetch.sh), one tab-separated line each: `paths <Research lane worktree> <home>
// <own>`, `fast <state> [<branch> <commits ahead of main> <tracked files changed> <first subject>]`, `host <name> <how>
// <exit> [<path looked at>...]` and then, for every record in the host file's order, `<repo> <its snapshot, or null>`.
// own: the repo of the record whose main is this checkout (with a build machine, the record named as its folder), the
// session's own project; empty when no record is. `how`
// is local (one machine, or a record of the host file is this checkout) or ssh, else the reason nothing was asked:
// nofile (with the paths of the host file looked at) or config. foreman: its line's fields after the word, where a Foreman is
// expected (the fetch says which); null where none is. foremanDir: the Foreman's folder, empty when none is named. pluginBugs: `pluginbugs <how many> <file>`, null when the Foreman
// noted none. testMap: `testmap <its state, JSON>` (testMapOf), null with no such line or one not understood. engine:
// `engine <line>`, the line that says the project runs an old engine on this machine; null when it does not. mapRec:
// `maprec <main>`, the main checkout of the record whose feed snapshot's testMap is this checkout's map; empty with none.
// mapHost: `maphost <ssh target>`, the machine whose feed alone carries that map (another can keep a checkout at the
// same path): the ssh target the fetch reads the map at, empty for this machine; null with no such line, as a fetch of
// an older engine prints none. ownAt: `ownat <ssh target> <main>`, where own holds (the target `act` runs at, empty for this machine):
// a feed's board takes own only from a feed of that machine whose record of that name is on that main (boardOfFeed);
// null with no such line, as a fetch of an older engine prints none. recordAt: each `recordat <repo> <ssh target> <main>`,
// where that record's snapshot was asked; a fetch of an older engine prints none.
export type OwnAt = { ssh: string; main: string }
export type Fetched = { research: string; home: string; own: string; ownAt: OwnAt | null; fast: Fast; foreman: string[] | null; foremanDir: string; pluginBugs: PluginBugs | null; testMap: TestMap | null; mapRec: string; mapHost: string | null; engine: string | null; host: { name: string; how: string; rc: number; looked: string[] } | null; records: { repo: string; json: unknown }[]; recordAt: Map<string, OwnAt> }
export const parseFetch = (stdout: string): Fetched | null => {
  const out: Fetched = { research: '', home: '', own: '', ownAt: null, fast: { state: 'unread' }, foreman: null, foremanDir: '', pluginBugs: null, testMap: null, mapRec: '', mapHost: null, engine: null, host: null, records: [], recordAt: new Map() }
  for (const line of stdout.split('\n')) {
    const f = line.split('\t')
    if (out.host) { if (f.length >= 2 && f[0]) out.records.push({ repo: f[0], json: f.slice(1).join('\t') }) }
    else if (f[0] === 'paths') [out.research, out.home, out.own] = [f[1] ?? '', f[2] ?? '', f[3] ?? '']
    else if (f[0] === 'fast' && f[1] === 'none') out.fast = { state: 'none' }
    else if (f[0] === 'fast' && f[1] === 'norecord') out.fast = { state: 'norecord' }
    else if (f[0] === 'fast' && f[1] === 'config') out.fast = { state: 'config' }
    else if (f[0] === 'fast' && f[1] === 'ok' && /^\d+$/.test(f[3] ?? '') && /^\d+$/.test(f[4] ?? '')) out.fast = { state: 'ok', branch: f[2], ahead: Number(f[3]), dirty: Number(f[4]), subject: one(f[5]) }
    else if (f[0] === 'foreman') out.foreman = f.slice(1)
    else if (f[0] === 'foremandir') out.foremanDir = f[1] ?? ''
    else if (f[0] === 'pluginbugs' && /^[1-9]\d*$/.test(f[1] ?? '') && f[2]) out.pluginBugs = { n: Number(f[1]), path: f[2] }
    else if (f[0] === 'testmap') out.testMap = testMapOf(f.slice(1).join('\t'))
    else if (f[0] === 'ownat' && f.length >= 3 && f[2]) out.ownAt = { ssh: f[1] ?? '', main: f.slice(2).join('\t') }
    else if (f[0] === 'recordat' && f.length >= 4 && f[1] && f[3]) out.recordAt.set(f[1], { ssh: f[2] ?? '', main: f.slice(3).join('\t') })
    else if (f[0] === 'maprec') out.mapRec = f.slice(1).join('\t')
    else if (f[0] === 'maphost') out.mapHost = f[1] ?? ''
    else if (f[0] === 'engine' && one(f.slice(1).join(' '))) out.engine = one(f.slice(1).join(' '))
    else if (f[0] === 'host') out.host = { name: f[1] ?? '', how: f[2] ?? '', rc: Number(f[3]), looked: f.slice(4).filter(Boolean) }
  }
  // An empty Research lane is one the host file does not name: the board still reads.
  return out.home ? out : null
}

export const testMapOf = (text: string): TestMap | null => {
  let j: any
  try { j = JSON.parse(text) } catch { return null }
  return testMapFrom(j)
}
// The map's state as an object: the fetch's line, or a feed snapshot's testMap.
const testMapFrom = (j: any): TestMap | null => {
  const n = (v: unknown) => (num(v) !== null && (v as number) >= 0 ? (v as number) : null)
  if (j?.state === 'running' && n(j.done) !== null && n(j.of) !== null) return { state: 'running', done: j.done, of: j.of, started: n(j.started) }
  if (j?.state === 'failed') return { state: 'failed', why: one(j.why) }
  if (j?.state === 'off' || j?.state === 'none') return { state: j.state }
  if (j?.state === 'made' && n(j.sources) !== null && n(j.tests) !== null) return { state: 'made', sources: j.sources, tests: j.tests, age: n(j.age) }
  return null
}

const reviewsOf = (v: unknown): Review[] => (Array.isArray(v) ? v : []).filter(x => x && typeof x === 'object').map((x: any): Review => ({
  round: num(x.round) ?? 0, verdict: one(x.verdict), fixed: x.fixed === true,
  counts: x.counts && typeof x.counts === 'object' && LEVELS.every(k => num(x.counts[k]) !== null) ? { P0: x.counts.P0, P1: x.counts.P1, P2: x.counts.P2, P3: x.counts.P3 } : null,
  judge: x.judge?.ran === true && num(x.judge.accepted) !== null && num(x.judge.declined) !== null ? { accepted: x.judge.accepted, declined: x.judge.declined, go: x.judge.go === true } : null,
}))
export const metricsOf = (v: any): Metrics | null => {
  if (!v || typeof v !== 'object') return null
  const d = v.diff, f = v.findings
  return {
    leadSec: num(v.leadSec), cycleSec: num(v.cycleSec), queueSec: num(v.queueSec), slotSec: num(v.slotSec), buildSec: num(v.buildSec), reviewSec: num(v.reviewSec),
    fixSec: num(v.fixSec), testSec: num(v.testSec), landSec: num(v.landSec), pushSec: num(v.pushSec), waitMaxSec: num(v.waitMaxSec),
    diff: d && typeof d === 'object' && [d.files, d.added, d.removed].every(x => num(x) !== null) ? { files: d.files, added: d.added, removed: d.removed } : null,
    findings: f && typeof f === 'object' && LEVELS.every(k => num(f[k]) !== null) ? { P0: f.P0, P1: f.P1, P2: f.P2, P3: f.P3 } : null,
    limitUsed: num(v.limit?.used), reviews: num(v.reviews), rebuilds: num(v.rebuilds), retries: num(v.retries), depth: num(v.depth), followups: num(v.followups),
    blockClass: one(v.blockClass) || null, tokens: num(v.tokens), usd: num(v.usd), unpriced: num(v.unpriced), usdKnown: num(v.usdKnown), estimate: v.estimate === true,
    timeline: (Array.isArray(v.timeline) ? v.timeline : []).filter((x: any) => x && typeof x === 'object').map((x: any): TimelineStep => {
      const t = x.tests && typeof x.tests === 'object' ? x.tests : null, st = x.stats && typeof x.stats === 'object' ? x.stats : null, c = x.counts
      const tools = st && st.tools && typeof st.tools === 'object' ? Object.fromEntries(Object.entries(st.tools).filter((e): e is [string, number] => num(e[1]) !== null)) : null
      return {
        step: one(x.step), result: one(x.result), sec: num(x.sec), tokens: num(x.tokens), usd: num(x.usd), model: one(x.model) || null, effort: one(x.effort) || null,
        unpriced: one(x.unpriced) || null, estimate: num(x.usd) !== null && !!one(x.estimate),
        counts: c && typeof c === 'object' && LEVELS.every(k => num(c[k]) !== null) ? { P0: c.P0, P1: c.P1, P2: c.P2, P3: c.P3 } : null,
        tests: t && { files: num(t.files), total: num(t.total), passed: num(t.passed), failed: num(t.failed), skipped: num(t.skipped) },
        stats: st && { turns: num(st.turns), apiSec: num(st.apiSec), tools, refused: num(st.refused), cacheHit: num(st.cacheHit),
          models: Array.isArray(st.models) ? st.models.filter((m: unknown): m is string => typeof m === 'string') : null },
      }
    }),
  }
}
const trackOf = (v: any): Track | null => {
  if (!v || typeof v !== 'object' || !Array.isArray(v.steps) || v.steps.length !== 6
    || !v.steps.every((x: any, i: number) => x && typeof x === 'object' && STATES.includes(x.state) && x.name === STEP_NAMES[i])) return null
  const at = num(v.at)
  return {
    steps: v.steps.map((x: any): Step => ({ name: one(x.name), state: x.state, ready: x.ready === true, sec: num(x.sec), n: num(x.n), of: num(x.of), followups: num(x.followups),
      replyFix: x.replyFix === 'now' || x.replyFix === 'done' ? x.replyFix : null, lintFix: x.lintFix === 'now' || x.lintFix === 'done' ? x.lintFix : null })),
    at: at !== null && v.steps[at] ? at : null, label: one(v.label), since: time(v.since), reason: one(v.reason) || null, kept: one(v.kept) || null,
    files: v.files && typeof v.files === 'object' && num(v.files.run) !== null ? { run: v.files.run, of: num(v.files.of), over: num(v.files.over),
      now: v.files.now && typeof v.files.now === 'object' && one(v.files.now.file) ? { file: one(v.files.now.file), at: time(v.files.now.at) } : null } : null,
    tests: v.tests && typeof v.tests === 'object' && [v.tests.done, v.tests.of, v.tests.failed].every(x => num(x) !== null) ? { done: v.tests.done, of: v.tests.of, failed: v.tests.failed } : null,
    list: v.list?.mode === 'changed' && num(v.list.files) !== null ? { mode: 'changed', files: v.list.files } : v.list?.mode === 'whole' ? { mode: 'whole' } : null,
    grown: v.grown && typeof v.grown === 'object' && num(v.grown.before) !== null && num(v.grown.after) !== null ? { before: v.grown.before, after: v.grown.after } : null,
  }
}
const timesOf = (x: any): Times => ({ start: time(x.start) ?? time(x.pickedAt), pickedAt: time(x.pickedAt), priorSec: num(x.priorSec) ?? 0, totalSec: num(x.totalSec) })
const parentOf = (x: any) => { const n = num(x.parent); return n !== null && n > 0 ? n : null }
// A snapshot landed row that is a split's umbrella: closed on its split line (split.result `split`, splitroot in
// conveyor/pylib/snapshot/metrics.py), which landed nothing (the Board's LANDING, panels/landed.js); such an umbrella
// with its parts filed as issues (split.filed) or cards (split.cards), still to land. The Board's rules, shared
// (parts/app-split.js). One that filed no part reads as already fixed.
const { splitUmbrella: splitRoot, splitNotBuilt } = (globalThis as unknown as { DASH_SPLIT: Record<'splitUmbrella' | 'splitNotBuilt', (x: any) => boolean> }).DASH_SPLIT
// How many of the landed rows ls are landings, as the snapshot's landedCount counts them: all but a split's umbrella.
const landings = (ls: Landed[]) => ls.filter(l => !l.split).length
// The parent issue of a part (the snapshot's umbrella: the issue it is a GitHub sub-issue of); null for one that is no part.
const umbrellaOf = (x: any) => { const n = num(x.umbrella); return n !== null && n > 0 ? n : null }
// The pick order's group of an entry: its parent issue when it is a part, else the issue itself. The READY band
// (pickCounts) and its `+` (readyMore) count each group once.
const groupOf = (x: { issue: number; umbrella: number | null }) => x.umbrella ?? x.issue
// A split part's place in its split (the snapshot's part: {n, of}, 1 <= n <= of, whole numbers); null for any other shape.
const partOf = (x: any) => {
  const n = num(x.part?.n), of = num(x.part?.of)
  return n !== null && of !== null && Number.isInteger(n) && Number.isInteger(of) && n >= 1 && n <= of ? { n, of } : null
}

const pricedOf = (x: any): Priced => ({ usd: num(x.usd), usdKnown: num(x.usdKnown), notPriced: num(x.notPriced) ?? 0, estimate: x.estimate === true })
const liveOf = (v: any): Live | null => (v && typeof v === 'object' ? {
  step: one(v.step), action: v.action ?? '', actionAt: time(v.actionAt), turns: num(v.turns), lastOutputAt: time(v.lastOutputAt),
  ...(v.github && typeof v.github === 'object' && !Array.isArray(v.github) ? { github: v.github } : {}),
} : null)

// The records' queues as one list. Each queue is already in the engine's pick order (a pinned issue can stand ahead of a
// higher priority one), so one record's issues keep their order; only the heads of the queues are compared: follow-ups
// first, then priority, then the place in its own queue (the stand-in for age), the first record winning a tie.
const mergeQueues = (queues: Queued[][]): Queued[] => {
  // Each queue reversed, so the next issue of a queue is popped from its end, with its place in the queue as its age.
  const rest = queues.map(q => q.map((x, at) => ({ x, at })).reverse())
  const out: Queued[] = []
  for (;;) {
    let best: { x: Queued; at: number } | undefined
    for (const q of rest) {
      const a = q[q.length - 1]
      if (a && (!best || Number(a.x.followup) - Number(best.x.followup) > 0 || (a.x.followup === best.x.followup && (a.x.priority.localeCompare(best.x.priority) < 0 || (a.x.priority === best.x.priority && a.at < best.at))))) best = a
    }
    if (!best) return out
    out.push(best.x)
    rest.find(q => q[q.length - 1] === best)?.pop()
  }
}
// The rule the pick (badrule in conveyor/pylib/snapshot/cards.py, baddeps in conveyor/lib/prompts.sh) gives an issue whose Depends on line
// is not a list of issues after the exact `Depends on:` (a list such as `Depends on: #7, #9` is not held): one with no
// #N, one with more after its #N (`Depends on: #12 13`), or a near form that names a #N (`Depends on #12`). The rule
// is a sentence that holds the whole line, up to 200 characters. /pulse counts these under BAD_DEPS, as one rule however the lines differ, and lists each issue in PICK
// ORDER's Waiting table with BAD_DEPS_ROW, which names the form and not a missing #N: the line itself is not shown.
const BAD_DEPS_RULE = /^the line "[\s\S]*", not a list of issues in the form #N$/
const BAD_DEPS = 'bad Depends on', BAD_DEPS_ROW = 'a Depends on line not in the form Depends on: #N'
const NO_BENEFIT = 'no live benefit'
// Older snapshots can still hold the long `no live benefit: ...` paragraph as the rule text.
const ruleLabel = (rule: string) => (BAD_DEPS_RULE.test(rule) ? BAD_DEPS : rule.startsWith(`${NO_BENEFIT}:`) ? NO_BENEFIT : rule)
const heldCounts = (skipped: unknown, holding: unknown, held: unknown): Record<string, number> => {
  const out: Record<string, number> = {}
  for (const x of Array.isArray(skipped) ? skipped : []) if (x && typeof x === 'object' && one((x as any).rule)) { const k = ruleLabel(one((x as any).rule)); out[k] = (out[k] ?? 0) + 1 }
  const splits = new Set<number>()
  for (const x of Array.isArray(held) ? held : []) {
    const r = Array.isArray(x?.reasons) && x.reasons.find((v: any) => v?.kind === 'split')
    if (!r || num(r.waiting) === null || num(x.issue) === null) continue
    splits.add(x.issue)
    const label = r.waiting ? `split: waits for ${r.waiting} part${r.waiting === 1 ? '' : 's'}`
      : 'split: ready to close'
    out[label] = (out[label] ?? 0) + 1
  }
  const n = (Array.isArray(holding) ? holding : []).filter(x => x && typeof x === 'object' && !splits.has(x.issue)).length
  if (n > 0) out.held = n
  return out
}
// The open follow-ups of a record, as the Board counts them (followups() of .claude/dashboard/parts/app-followups.js),
// of the snapshot's belt, its queue.cards in the control record's order (control.order, which the fetch and the feed
// keep) and its queued issues (queue.next and queue.order): belt, held and issues by their count, and next, the cards to
// build next, in pick order.
export type FollowCard = { repo: string; card: string; title: string; priority: string }
export type Followups = { belt: number; next: FollowCard[]; held: number; issues: number }
type FollowLists = { belt: unknown; cards: unknown; order: unknown; queue: unknown[] }
const boardFollowups = (globalThis as unknown as { DASH_FOLLOWUPS: { followups: (l: FollowLists) => Record<'belt' | 'next' | 'held' | 'issues', any[]> } }).DASH_FOLLOWUPS.followups
const followupsOf = (j: any, repo: string): Followups => {
  const list = (l: unknown): unknown[] => (Array.isArray(l) ? l : [])
  const f = boardFollowups({ belt: j.belt, cards: j.queue?.cards, order: j.control?.order, queue: [...list(j.queue?.next), ...list(j.queue?.order)] })
  return {
    belt: f.belt.length, issues: f.issues.length, held: f.held.length,
    next: f.next.map(x => ({ repo, card: one(x.card), title: one(x.title), priority: one(x.priority) })),
  }
}
type Rec = { drafts: Drafts; loop: Loop; needs: Need[]; foremanHas: Need[]; belt: Belt[]; queue: Queued[] | null; readyMore: boolean; order: { repo: string; issue: number; umbrella: number | null }[]; waits: Waiting[]; held: Record<string, number>; cards: number; followups: Followups; badDeps: Ref[]; deploy: Deploy[]; landed: Landed[]; landedCount: number; todayUsd: number | null; todayLeftOut: number; todayEstimate: number; judgeDeclined: { id: string; at: number }[]; suites: Suite[]; githubRuns: GithubRunInput; umbrellas: Umbrella[]; unpushed: number[]; push: Push; snapshotAt: number | null; rates: Rates | null; pipeline: Pipeline[] }
// One window of metrics.rates, or null when it is not an object with its hours, running hours and buckets. A bucket that
// is not an object, or that has no running hour, is idle: its figures are null.
const isObj = (v: any) => Boolean(v && typeof v === 'object' && !Array.isArray(v))
// The Board's read of a window's Cost by step, Time in each step and By model (DASH_METRICS_READ, imported above).
type MetricsRead = {
  stepCosts: (w: any) => { name: string; usd: number | null; share: number | null; per: number | null }[]
  stepTimes: (w: any) => { name: string; p50: number; p90: number | null }[]
  models: (w: any) => { id: string | null; usd: number; tokens: number | null; estimate: boolean; steps: string[]; share: number | null }[]
}
const metricsRead = (globalThis as unknown as { DASH_METRICS_READ: MetricsRead }).DASH_METRICS_READ
const rateWinOf = (x: any): RateWin | null => {
  if (!x || typeof x !== 'object' || num(x.hours) === null || num(x.runningHours) === null || !Array.isArray(x.buckets)) return null
  const t = x.totals && typeof x.totals === 'object' ? x.totals : {}
  const p = x.prev && typeof x.prev === 'object' ? x.prev : null, pt = isObj(p?.totals) ? p.totals : {}
  return {
    hours: x.hours, runningHours: x.runningHours, landed: num(x.landed) ?? 0, usd: num(x.usd), leftOut: num(x.leftOut) ?? 0, estimate: num(x.estimate) ?? 0,
    cardsPerHour: num(x.cardsPerHour), usdPerHour: num(x.usdPerHour), perLandedUsd: num(x.perLandedUsd),
    cycleSec: num(t.cycleSec?.p50), firstReviewPass: num(t.firstReviewPass), blockRate: num(t.blockRate),
    // /pulse writes a step's name in lower case, as its other lines.
    byStep: metricsRead.stepCosts(x).map(s => ({ name: s.name.toLowerCase(), usd: s.usd, share: s.share, per: s.per })),
    stepSec: metricsRead.stepTimes(x).map(s => ({ name: s.name.toLowerCase(), p50: s.p50, p90: s.p90 })),
    models: metricsRead.models(x).map(({ id, ...m }) => ({ ...m, name: id === null ? 'other' : modelName(id) })),
    buckets: x.buckets.map((b: any) => (b && typeof b === 'object' && (num(b.runningHours) ?? 0) > 0
      ? { cards: num(b.cardsPerHour), usd: num(b.usdPerHour), per: num(b.perLandedUsd) } : { cards: null, usd: null, per: null })),
    prev: p && { landed: num(p.landed), runningHours: num(p.runningHours), usd: num(p.usd), leftOut: num(p.leftOut) ?? 0, estimate: num(p.estimate) ?? 0,
      cardsPerHour: num(p.cardsPerHour), usdPerHour: num(p.usdPerHour), perLandedUsd: num(p.perLandedUsd),
      cycleSec: num(pt.cycleSec?.p50), firstReviewPass: num(pt.firstReviewPass), blockRate: num(pt.blockRate), exact: !num(p.leftOut) && !num(p.estimate) },
  }
}
// The snapshot's metrics.rates and metrics.projection; null for a snapshot from an engine with no rates, or with a window
// that rateWinOf does not read: no METRICS lines then.
const ratesOf = (m: any): Rates | null => {
  const h24 = rateWinOf(m?.rates?.h24), d7 = rateWinOf(m?.rates?.d7)
  if (!h24 || !d7) return null
  const p = m.projection && typeof m.projection === 'object' ? m.projection : {}
  return { repo: '', h24, d7, queueEmptyHours: num(p.queueEmptyHours), dayUsdAtMidnight: num(p.dayUsdAtMidnight) }
}
// A push's search from its record (pushupdate() in conveyor/lib/pushrun.sh): the files it looks at, the number of the
// run in progress, the most runs there can be, the run's commit, file and start; null between two runs.
type PushSearch = { files: number; run: number; of: number; commit: string; file: string; at: number | null }
const pushSearchOf = (r: any): PushSearch | null => {
  const f = r.files, run = num(f?.run), of = num(f?.of)
  return r.stage === 'search' && Array.isArray(f?.chosen) && run !== null && of !== null && one(f.commit)
    ? { files: f.chosen.length, run, of, commit: one(f.commit), file: one(f.now), at: time(f.started) } : null
}
const pushAnyway = (globalThis as unknown as { DASH_PUSH_ANYWAY: {
  offer: (h: { unpushed: any; pushing: any; last: any; error: any; fullTest: any }) => { ask: string; at: string } | null } }).DASH_PUSH_ANYWAY
const pushOf =(repo: string, j: any): Push => {
  const h = j.health
  const r = h?.pushing, l = h?.pushLast
  return {
    repo, batch: j.control?.rules?.pushbatch === true, unpushed: Array.isArray(h?.unpushed) ? h.unpushed.length : 0,
    unknown: one(r?.unknown),
    anyway: pushAnyway.offer({ unpushed: h?.unpushed, pushing: r, last: l, error: h?.pushError, fullTest: j.fullTest }),
    running: r && !r.unknown && typeof r === 'object' ? { since: time(r.since), sha: one(r.sha), stage: one(r.stage), pid: num(r.pid), log: one(r.log), line: one(r.line), sec: num(r.sec), stale: r.stale === true, search: pushSearchOf(r) } : null,
    last: l && typeof l === 'object' ? { at: time(l.time), by: one(l.by), started: l.started !== false, why: one(l.why), sha: one(l.sha), ok: l.ok === true, ahead: num(l.ahead), check: one(l.check), log: one(l.log), stopped: l.stopped ? { by: one(l.stopped.by), why: one(l.stopped.why) } : null } : null,
  }
}
// The open landing pull request of Land as pr, the snapshot's health.landingPr ({number, url, merge, cards, carried},
// null with none open; the Board's Merge reads it): its number when it is an object with a whole number above 0 and no
// merged time, with its card count (cards, a whole number, else 0) and the ids of the cards it carried from one closed
// unmerged (carried: none given, from an older engine, is []), else null (none, or a shape not read: carried that is
// not a list of ids).
const CI_STATES = new Set(['green', 'pending', 'red', 'missing', 'unavailable', 'none', 'unknown'])
// Validate remoteCi from a snapshot without defaulting missing or malformed payloads to green.
const remoteCiOf = (j: any): RemoteCi => {
  const raw = j && typeof j === 'object' && 'remoteCi' in j ? j.remoteCi : j?.health?.remoteCi
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return { mode: 'unknown', state: 'unknown', reason: 'remote CI status is unavailable' }
  const mode = raw.mode
  if (mode === 'off' || mode === 'unconfigured') return { mode }
  if (mode === 'unknown') return { mode: 'unknown', state: 'unknown', reason: one(raw.reason) || 'remote CI status is unavailable' }
  if (mode !== 'on') return { mode: 'unknown', state: 'unknown', reason: 'remote CI feed has an unrecognized mode' }
  const ok = typeof raw.state === 'string' && CI_STATES.has(raw.state)
    && Array.isArray(raw.names) && raw.names.every((x: unknown) => typeof x === 'string')
    && typeof raw.sha === 'string' && typeof raw.reason === 'string' && typeof raw.url === 'string'
    && (raw.state !== 'green' || raw.sha !== '')
  if (!ok) return { mode: 'on', state: 'unavailable', sha: one(raw.sha), names: [], reason: 'cached CI feed is malformed', url: '' }
  return { mode: 'on', state: raw.state, sha: raw.sha, names: [...raw.names], reason: raw.reason, url: raw.url,
    unpushed: typeof raw.unpushed === 'number' && Number.isInteger(raw.unpushed) && raw.unpushed >= 0 ? raw.unpushed : null,
    ...(Array.isArray(raw.checks) ? { checks: raw.checks } : {}),
    ...(raw.repair && typeof raw.repair === 'object' && !Array.isArray(raw.repair) ? { repair: raw.repair } : {}),
    ...(typeof raw.cards === 'number' && Number.isInteger(raw.cards) && raw.cards >= 0 ? { cards: raw.cards } : {}),
    ...(raw.landingParent && typeof raw.landingParent === 'object' && !Array.isArray(raw.landingParent) ? { landingParent: raw.landingParent } : {}) }
}
const landingPrOf = (h: any): { number: number; cards: number; carried: string[] } | null => {
  const p = h?.landingPr
  const carried = p?.carried ?? []
  return p && typeof p === 'object' && Number.isInteger(p.number) && p.number > 0 && (p.merged ?? null) === null
    && Array.isArray(carried) && carried.every((c: unknown) => typeof c === 'string' && c !== '')
    ? { number: p.number, cards: Number.isInteger(p.cards) && p.cards > 0 ? p.cards : 0, carried } : null
}
// The cards whose commit waits in that pull request until the owner merges it: the snapshot's pushedCards whose pushed
// line names it (pr), or that it carried from one closed unmerged (their pushed line names that one), each card once.
// They are off the belt (a card on it in Push still owes its push): the header counts them, and they have no row.
const prCardsOf = (j: any, pr: { number: number; carried: string[] }): number => {
  const seen = new Set<string>(), n = pr.number
  for (const p of Array.isArray(j.pushedCards) ? j.pushedCards : []) if (p && typeof p === 'object' && (p.pr === n || pr.carried.includes(p.card)) && one(p.card)) seen.add(p.card)
  return seen.size
}
// A belt card Stop now leaves running (halt() in conveyor/lib/runjobs.sh), as the Board counts it: stays in
// .claude/scripts/dashboard_panels.sh, a jq def this module cannot read, so kept in step with it. It has landed, is
// filing its follow-ups or landing, has filed them, or has filed the slices of a split (split.filed or split.cards,
// or track.grown). A card that waits at its land step (for the landing turn, room under the cap, a release or its
// seat's CLI) has no done.step (begun(), conveyor/pylib/snapshot/snapbelt.py): halt() stops it. One that has filed the
// slices of a split has done.step file, whatever it waits for: halt() leaves it running.
const stays = (x: any): boolean => x?.landed === true || ['file', 'land'].includes(x?.done?.step)
  || (Array.isArray(x?.track?.detail) && x.track.detail.some((d: any) => d?.name === 'follow-ups filed' && d?.state === 'done'))
  || (!!x?.split && typeof x.split === 'object' && !Array.isArray(x.split) && [x.split.filed, x.split.cards].some(l => Array.isArray(l) && l.length > 0))
  || (x?.track?.grown ?? null) !== null

const httpsRepo = (u: unknown): string | undefined => (typeof u === 'string' && /^https:\/\//.test(u) ? u : undefined)
// Real snapshots omit top-level repoUrl: fall back to the feed wrapper's repoUrl, then health.landingPr.url.
const repoUrlOf = (j: any, fallback?: string): string | undefined => {
  const direct = httpsRepo(j?.repoUrl) ?? httpsRepo(fallback)
  if (direct) return direct
  const prUrl = httpsRepo(j?.health?.landingPr?.url)
  const m = prUrl ? /^(https:\/\/[^/]+\/[^/]+\/[^/]+)\/pull\/\d+(?:[/?#].*)?$/.exec(prUrl) : null
  return m?.[1]
}
// One record's snapshot. null: it is not the object `conveyor.sh snapshot` prints, so nothing of it is shown.
// retried: the cards the live feed's last retried line of the host names (given back by a retry or a Hold: a snapshot
// can come long after it), whose Foreman's note that ended.
export const parseRecord = (repo: string, json: unknown, retried: string[] = [], fallbackRepoUrl?: string): Rec | null => {
  let j: any = json
  if (typeof json === 'string') try { j = JSON.parse(json) } catch { return null }
  const lists = [j?.needsYou?.waiting, j?.needsYou?.blocked, j?.belt, j?.landed]
  if (!lists.every(l => Array.isArray(l) && l.every((x: unknown) => x && typeof x === 'object')) || typeof j.queue !== 'object' || !j.queue || typeof j.cost !== 'object' || !j.cost) return null
  const card = (x: any): Card => ({ repo, card: one(x.card), issue: num(x.issue) ?? 0, title: one(x.title), name: one(x.name), part: partOf(x) })
  const next = Array.isArray(j.queue.next) ? j.queue.next.filter((x: unknown) => x && typeof x === 'object') : null
  // queue.order is the whole pick order; queue.next stops at ten. pickCounts needs the whole to tell a waiting part from one that is ready.
  // An issue the release limit keeps off the belt (its release) is left out: pick takes none of them, so it is not ready.
  const order = (Array.isArray(j.queue.order) ? j.queue.order : []).filter((x: any) => x && typeof x === 'object' && !one(x.release))
    .map((x: any) => ({ repo, issue: num(x.issue) ?? 0, umbrella: umbrellaOf(x) }))
  // readyMore: the whole order (queue.order) has an entry pick may take whose parent (or issue, when it is no part) the
  // listed ten do not show, as pickCounts keys them: while a release holds every issue there, none is; a further part of
  // a listed parent adds none. A record with no order (an older engine) has the ten listed alone.
  const listed = new Set((next ?? []).filter((x: any) => !one(x.release)).map((x: any) => groupOf({ issue: num(x.issue) ?? 0, umbrella: umbrellaOf(x) })))
  const readyMore = !!next && (Array.isArray(j.queue.order) ? order.some((x: { issue: number; umbrella: number | null }) => !listed.has(groupOf(x))) : next.length >= 10)
  // A blocked card with the Foreman's note: one it works on is the Foreman's (foremanHas), its note in place of the
  // block reason; one that waits for the owner's answer stays in needs with its note. A question's time is its askedAt:
  // its since names it for an answer, and can be no clock time (foremanwhy(), conveyor/lib/foremanfirst.sh).
  const noteOf = (f: any): ForemanNote | null => (f && typeof f === 'object' && one(f.note) ? { note: one(f.note), ask: f.ask === true, since: time(f.askedAt ?? f.since) } : null)
  const blocked = j.needsYou.blocked.map((x: any): Need => {
    const foreman = retried.includes(one(x.card)) ? null : noteOf(x.foreman)
    const pushFix = x.push === true && x.issue === 0 && x.card && x.fix?.state === 'blocked' && x.fix.card === x.card
    return { ...card(x), ...timesOf(x), yes: false, text: one(x.reason), since: time(x.since), parent: parentOf(x), reviews: reviewsOf(x.reviews), track: trackOf(x.track), metrics: metricsOf(x.metrics), foreman,
      ...(pushFix ? { pushFix: true } : {}),
      ...(NO_FOREMAN[one(x.foremanWhy)] && !x.push && !x.onMain && !retried.includes(one(x.card)) ? { noForeman: NO_FOREMAN[one(x.foremanWhy)] } : {}),
      ...(x.waitsOn === null || typeof x.waitsOn === 'string' ? { waitsOn: x.waitsOn } : {}), ...(x.push === true ? { push: true, ...(one(x.check) ? { check: one(x.check), ...(isObj(x.fix) && x.fix.state === 'landed' ? { fixLanded: one(x.fix.card) } : {}) } : {}) } : {}) }
  })
  const lp = landingPrOf(j.health), pr = lp && { ...lp, found: prCardsOf(j, lp) }
  const remoteCi = remoteCiOf(j)
  const repoUrl = repoUrlOf(j, fallbackRepoUrl)
  const follow = followupsOf(j, repo), parked = j.belt.filter((x: any) => x?.offCap === true && x?.step === 'decision').length
  return {
    // machinePaused: the machine's pause (health.machine, the same in every record): none set (null) is not paused, a
    // host file that does not read ({unread: true}) or a snapshot that does not say is null.
    loop: { repo, state: one(j.health?.state), reason: one(j.health?.reason), loop: typeof j.health?.loop === 'boolean' ? j.health.loop : null, building: num(j.health?.building),
      machinePaused: j.health?.machine === null ? false : j.health?.machine && typeof j.health.machine === 'object' && j.health.machine.unread !== true ? j.health.machine.paused === true : null,
      // mode: the control record's mode (run, pause or stop), as the Board's bar reads it; null when it does not read.
      // stays: the cards on the belt that Stop now leaves running (stays in .claude/scripts/dashboard_panels.sh).
      // full: the full test suite (fullTest): whether the pack names one, and whether a run holds its lock; null from
      // an engine with no fullTest. suiteStarts: the engine writes a release record's suiteStarted as its tests start;
      // the engine change that added it also added fullTest.runs, so a snapshot with no fullTest.runs has neither.
      mode: ['run', 'pause', 'stop'].includes(j.control?.mode) ? j.control.mode : null, stays: j.belt.filter(stays).length,
      full: j.fullTest && typeof j.fullTest === 'object' ? { command: j.fullTest.command === true, running: !!j.fullTest.running && typeof j.fullTest.running === 'object',
        suiteStarts: Array.isArray(j.fullTest.runs) } : null,
      ...(j.recordsNow && typeof j.recordsNow === 'object' ? { behind: true, now: num(j.recordsNow.building), waiting: num(j.recordsNow.waitingCount) ?? num(j.health?.waitingCount) }
        : { behind: false, now: null, waiting: num(j.health?.waitingCount) }), cap: num(j.health?.builderCap),
      onBelt: j.belt.length, landing: j.belt.filter((x: any) => x?.offCap === true || x?.step === 'push' || x?.step === 'issue').length, followups: follow.belt,
      ...(parked ? { parked } : {}),
      testSkip: typeof j.testSkip === 'boolean' ? j.testSkip : null, ...(pr ? { landingPr: pr.number, prWait: Math.max(pr.cards, pr.found) } : {}),
      remoteCi, ...(repoUrl ? { repoUrl } : {}),
      ...(Array.isArray(j.health?.unpushed) ? {} : { noPushCount: true }), ...(Array.isArray(j.suites) ? {} : { noSuites: true }) },
    needs: [
      ...j.needsYou.waiting.map((x: any): Need => ({ ...card(x), ...timesOf(x), yes: true, text: one(x.sentence), since: time(x.since), parent: parentOf(x), reviews: reviewsOf(x.reviews), track: trackOf(x.track), metrics: metricsOf(x.metrics), ...shotsPart(x) })),
      ...blocked.filter((n: Need) => !n.foreman || n.foreman.ask),
    ],
    foremanHas: blocked.filter((n: Need) => n.foreman && !n.foreman.ask),
    belt: j.belt.map((x: any): Belt => ({ ...card(x), ...timesOf(x), ...(one(x.entry) ? { entry: one(x.entry) } : {}), step: one(x.step), review: num(x.review), of: num(x.of), stepAt: time(x.stepAt), model: one(x.model) || null, tokens: num(x.tokens?.claude) === null || num(x.tokens?.codex) === null ? null : x.tokens.claude + x.tokens.codex, ...pricedOf(x), reading: x.reading === true, atEnd: x.atEnd === true, parent: parentOf(x), umbrella: umbrellaOf(x), reviews: reviewsOf(x.reviews), track: trackOf(x.track), metrics: metricsOf(x.metrics), live: liveOf(x.live), waitsOn: x.waitsOn && typeof x.waitsOn === 'object' && one(x.waitsOn.card) ? card(x.waitsOn) : null,
      ...(x.githubFix && typeof x.githubFix === 'object' && !Array.isArray(x.githubFix) ? { githubFix: x.githubFix } : {}) })),
    queue: next && next.map((x: any): Queued => ({ repo, issue: num(x.issue) ?? 0, title: one(x.title), priority: one(x.priority), followup: x.followup === true, retried: x.retried === true, parent: parentOf(x), umbrella: umbrellaOf(x), room: one(x.room), release: one(x.release) })),
    readyMore, order,
    // A record whose loop does not give the list (from an older engine, or GitHub did not list the issues) has none.
    // A forced issue is listed here too, marked forced, though it is in the pick order (queue.order): it waits on nothing.
    waits: (Array.isArray(j.queue.waiting) ? j.queue.waiting : []).filter((x: any) => x && typeof x === 'object' && x.forced !== true)
      .map((x: any): Waiting => ({ repo, issue: num(x.issue) ?? 0, title: one(x.title), umbrella: umbrellaOf(x), waitsFor: Array.isArray(x.waitsFor) ? x.waitsFor.filter((n: unknown): n is number => num(n) !== null) : [],
        states: Object.fromEntries((Array.isArray(x.waitsOn) ? x.waitsOn : []).filter((w: any) => w && num(w.issue) !== null && one(w.state)).map((w: any) => [w.issue, one(w.state)])) }))
      .filter((x: Waiting) => x.waitsFor.length > 0),
    // What the record holds back, counted: the issues its rules skip, by rule (queue.skipped), and the issues it holds (queue.holding).
    held: heldCounts(j.queue.skipped, j.queue.holding, j.open?.held),
    // How many cards with no GitHub issue wait to be picked (queue.cards); none when their record was not read.
    cards: Array.isArray(j.queue.cards) ? j.queue.cards.length : 0,
    followups: follow,
    // The issues skipped for a held Depends on line (BAD_DEPS_RULE, above), by number; one with no number shows in the count only.
    badDeps: (Array.isArray(j.queue.skipped) ? j.queue.skipped : []).filter((x: any) => x && typeof x === 'object' && num(x.issue) !== null && BAD_DEPS_RULE.test(one(x.rule)))
      .map((x: any): Ref => ({ repo, issue: num(x.issue) as number, title: one(x.title) })),
    // A record whose loop does not give the list (or whose issues GitHub did not list) has none to show.
    deploy: (Array.isArray(j.awaitingDeploy) ? j.awaitingDeploy : []).filter((x: unknown) => x && typeof x === 'object').map((x: any): Deploy => ({ repo, issue: num(x.issue) ?? 0, title: one(x.title), since: time(x.since) })),
    landed: j.landed.map((x: any): Landed => {
      const t = trackOf(x.track)
      return {
        ...card(x), ...timesOf(x), closed: x.step === 'closed', split: splitRoot(x), notBuilt: splitNotBuilt(x), at: time(x.time), ...pricedOf(x), reviews: num(x.reviews) ?? 0, rounds: reviewsOf(x.rounds),
        issueOpen: t?.steps[5].state === 'failed' && (t.reason ?? '').startsWith('GitHub did not close the issue'), push: t ? t.steps[5].state : null, waits: t && t.at === null && t.label ? t.label : null, parent: parentOf(x),
        followups: filedIds(x.followups),
        asked: filedIds(x.asked), pushed: typeof x.pushed === 'boolean' ? x.pushed : null,
        metrics: metricsOf(x.metrics),
      }
    }),
    // Every card landed today: landed holds only the newest of them and the older ones still on the belt. A snapshot from an older engine has no count,
    // so its landing rows are the count; the count is never fewer than those rows (a split's umbrella landed nothing).
    landedCount: Math.max(num(j.landedCount) ?? 0, j.landed.filter((x: any) => !splitRoot(x)).length),
    todayUsd: num(j.cost.today),
    // A snapshot from an older engine has no count: its today is null whenever a step was unpriced.
    todayLeftOut: num(j.cost.todayLeftOut) ?? 0,
    todayEstimate: num(j.cost.todayEstimate) ?? 0,
    // The declined list's lines by the judge: those the Board's panel shows (declined) and the dismissed or built ones
    // (declinedRest), for a finding dismissed since was still declined.
    judgeDeclined: [j.declined, j.declinedRest].flatMap(l => (Array.isArray(l) ? l : []))
      .filter((x: any) => x && typeof x === 'object' && x.by === 'judge' && time(x.time) !== null)
      .map((x: any) => ({ id: one(x.id), at: time(x.time) as number })),
    drafts: { repo, tag: one(j.release?.tag), versions: (Array.isArray(j.release?.drafts) ? j.release.drafts : []).filter((v: unknown): v is string => typeof v === 'string') },
    // A snapshot from an older engine has no suites.
    suites: (Array.isArray(j.suites) ? j.suites : []).filter((x: unknown) => x && typeof x === 'object')
      .map((x: any): Suite => ({ repo, kind: one(x.kind), version: one(x.version), step: one(x.step), tag: x.kind === 'release' ? one(j.release?.tag) : '', sha: one(x.sha), since: time(x.since), ended: time(x.ended), state: one(x.state), done: num(x.done), failed: num(x.failed),
        coverage: one(x.coverage), suiteResult: one(x.suiteResult), closing: x.closing === true, suiteStarted: time(x.suiteStarted),
        reusedWhole: !!x.reused && typeof x.reused === 'object' && Array.isArray(x.reused.ran) && x.reused.ran.length === 0,
        // relsuite writes the timeout list even when empty. relstart keeps no such list from a passed prep.
        ownPass: x.suiteResult === 'passed' && Array.isArray(x.timedout),
        waited: !!x.notes && typeof x.notes === 'object' && typeof x.notes.card === 'string' && x.notes.card !== '',
        machine: x.machine && typeof x.machine === 'object' && (x.machine.kind === 'ssh' || x.machine.kind === 'devbox') && one(x.machine.name)
          ? { kind: x.machine.kind, name: one(x.machine.name), step: one(x.machine.step), given: x.machine.kind === 'devbox' && one(x.machine.step) === 'done' && one(x.machine.lease) !== '' } : null,
        rerun: x.rerun && typeof x.rerun === 'object' && num(x.rerun.round) !== null ? { pass: x.rerun.round, of: num(x.rerun.of), done: num(x.rerun.files?.done),
          failed: Array.isArray(x.rerun.files?.failed) ? x.rerun.files.failed.length : 0, at: time(x.rerun.at) } : null })),
    githubRuns: {
      repo,
      suites: (Array.isArray(j.suites) ? j.suites : []).filter((x: unknown) => x && typeof x === 'object'),
      githubJobs: j.health?.githubJobs && typeof j.health.githubJobs === 'object' ? j.health.githubJobs : null,
      fullTestRuns: Array.isArray(j.fullTest?.runs) ? j.fullTest.runs : [],
    },
    // Each open parent issue (open.umbrellas); none when GitHub did not list the issues, or from an older engine.
    umbrellas: (Array.isArray(j.open?.umbrellas) ? j.open.umbrellas : []).filter((x: any) => x && typeof x === 'object' && num(x.issue) !== null)
      .map((x: any): Umbrella => ({ repo, issue: x.issue, title: one(x.title), done: num(x.done) ?? 0, all: num(x.all) ?? 0, notClosed: num(x.notClosed) ?? 0,
        inFlight: Array.isArray(x.inFlight) ? x.inFlight.filter((n: unknown): n is number => num(n) !== null) : [] })),
    // The open issues whose card landed while push is off, not pushed yet (open.held, a card reason notPushed): on any
    // day, as landed holds only today's landings.
    unpushed: (Array.isArray(j.open?.held) ? j.open.held : []).filter((x: any) => x && num(x.issue) !== null && Array.isArray(x.reasons)
      && x.reasons.some((r: any) => r && r.kind === 'card' && r.notPushed === true)).map((x: any) => x.issue as number).sort((a: number, b: number) => a - b),
    push: pushOf(repo, j),
    // When the kept snapshot was made (null from a snapshot that does not say).
    snapshotAt: time(j.snapshotAt),
    rates: ratesOf(j.metrics),
    // The follow-ups held for a finding on a pipeline file (needsYou.pipeline): none when GitHub did not list the issues.
    pipeline: (Array.isArray(j.needsYou.pipeline) ? j.needsYou.pipeline : []).filter((x: any) => x && typeof x === 'object' && num(x.issue) !== null && x.issue > 0)
      .map((x: any): Pipeline => ({ repo, issue: x.issue as number, title: one(x.title) })),
  }
}

const CANNOT = 'units: the Conveyor snapshot cannot be read'
const WHY: Record<string, string> = { nofile: 'this machine has no host file', config: 'the host file is not understood' }
// The snapshot of every record as one board, or the one line saying why there is none. A record that cannot be read
// gets a note and, when available, its labelled snapshot from the down feed. A cut fetch supplies no records.
export const boardOf = (f: Fetched | null, cut: string | null = null, kept: Feed | null = null): Pick<State, 'snap' | 'note' | 'notes' | 'host'> => {
  const none = (why: string, host = '') => ({ snap: null, note: `${CANNOT} (${why})`, notes: [], host })
  if (cut) return none(cut, f?.host?.name ?? '')
  if (!f) return none('the fetch did not run')
  if (!f.host) return none('the fetch did not finish')
  const { name, how, rc, looked } = f.host
  if (how === 'nofile' && looked.length) return none(`${WHY.nofile} at ${looked.join(' or ')}`, name)
  if (how !== 'local' && how !== 'ssh') return none(WHY[how] ?? 'the fetch did not finish', name)
  if (how === 'ssh' && rc === 255) return none(`${name} is unreachable`, name)
  if (rc === 124 || rc === 137) return none(`${name} did not answer in time`, name)
  const ssh = f.ownAt?.ssh ?? f.mapHost
  const matching = kept && (ssh === null ? kept.host === name && kept.local === (how === 'local') : sameMachine(kept, ssh))
  const b = boardFrom(name, f.records, f.own, matching ? kept : null, f.ownAt)
  // Another project's push block acts only where its snapshot was asked (boardFrom gives a kept feed's its own from). With
  // no recordat line (an older engine's fetch) no place is known, and its press is refused (units-actions.tsx send).
  if (b.snap) b.snap.loops = b.snap.loops.map(l => (l.repo === b.snap?.session || l.from ? l : { ...l, from: f.recordAt.get(l.repo) ?? { ssh: null, main: '' } }))
  return b
}

// The dashboard collector's live feed: its units-feed.json (stream.json with each snapshot cut to what /pulse draws),
// which it rewrites with each change Conveyor's host streams and at least every 10 s.
// `{host, local, ssh, records: [{repo, main, snap, retried}], stream: {live, heardAt, error}}` (main: the record's main checkout,
// empty when the feed names none; retried: the cards its host's last retried line names, held or not, [{card, ...}]; local: true on
// one machine; ssh: the ssh target its snapshots come from, empty on one machine or from a Board of an older engine;
// rebuilding: from stream.rebuilding, each record whose host's snapshot is rebuilding past its time limit, with lag the
// seconds its kept snapshot is behind; an entry with no repo or no lag of 0 or more is dropped);
// null when the file is not that, or holds no snapshot of every record yet.
// A record's readAt: when its snapshot began, by this machine's clock (the Board's, dashboard_stream.py began()); null
// when the feed does not say. clocked: the Board says a build machine's clock line moved that readAt (false from an
// older Board, whose readAt over ssh is the host's date). live: whether this record's own stream is live (defaults to
// stream.live when an older Board omits it).
export type Beats = Record<string, { readAt: string; at: string }>
type ProjectRead = { repo: string; json: unknown; retried?: string[]; readAt?: number | null; beat?: Beats[string]; live?: boolean; repoUrl?: string }
// A beat dates only the successful read it names, even if a newer feed arrived before the next draw.
export const confirmedAt = (at: number, why: string, beat?: Beats[string]) =>
  !why && beat && time(beat.readAt) === at ? Math.max(at, time(beat.at) ?? at) : at
export type Feed = { host: string; local: boolean; ssh: string; records: (ProjectRead & { main: string; clocked?: boolean })[]; live: boolean; heardAt: number | null; error: string
  rebuilding?: { repo: string; lag: number }[] }
export const parseStream = (text: string): Feed | null => {
  let j: any
  try { j = JSON.parse(text) } catch { return null }
  if (!j || typeof j !== 'object' || !Array.isArray(j.records) || !j.records.length || !j.stream || typeof j.stream !== 'object') return null
  if (!j.records.every((r: any) => r && typeof r === 'object' && typeof r.repo === 'string')) return null
  return { host: one(j.host), local: j.local === true, ssh: one(j.ssh), records: j.records.map((r: any) => ({ repo: r.repo, main: typeof r.main === 'string' ? r.main : '', json: r.snap, readAt: time(r.readAt), clocked: r.clocked === true,
    live: Object.hasOwn(r, 'live') ? r.live === true : j.stream.live === true,
    beat: j.stream.beats?.[r.repo], repoUrl: httpsRepo(r.repoUrl),
    retried: Array.isArray(r.retried) ? r.retried.flatMap((x: any) => (x && typeof x === 'object' && one(x.card) ? [one(x.card)] : [])) : [] })), live: j.stream.live === true, heardAt: time(j.stream.heardAt), error: one(j.stream.error),
    rebuilding: Array.isArray(j.stream.rebuilding) ? j.stream.rebuilding.flatMap((x: any) => (x && typeof x === 'object' && one(x.repo) && (num(x.lag) ?? -1) >= 0 ? [{ repo: one(x.repo), lag: x.lag as number }] : [])) : [] }
}
// The note of a feed's record whose snapshot is rebuilding more than a minute behind (Feed rebuilding): its
// counts still come live (recordsNow), its other parts are as old as the kept snapshot.
export const rebuildingNote = (repo: string, lag: number) => `units: the ${repo} snapshot is rebuilding (${Math.floor(lag / 60)}m behind; counts are live)`
// The repo a note of rebuildingNote's form names, as its first group; no match for any other note (paneNote).
const REBUILDING = /^units: the (.+) snapshot is rebuilding \(\d+m behind; counts are live\)$/
// The board from the live feed, as from a fetch; a feed that is down says so under it, with when the host was last heard.
// own: the session's own project, as the fetch names it. testMap: the snapshot's test map (its testMap, the map's state
// as the fetch's testmap line gives it) of the record whose main is mapRec, the main the fetch's maprec line names (a
// repo name alone can name another checkout's record there), which can be own's record, on a build machine too, in a feed of the
// machine the fetch's maphost line names (mapHost): a feed at that ssh target, or, with none, a feed of one machine
// (local), as another build machine can keep a checkout at the same path. Host names are not compared: one machine can
// have two. A fetch of an older engine (fetchPath in units.tsx runs the project's engine) prints no maphost line
// (mapHost null): it matched the feed's record by path alone and names no machine. units.tsx mapOfOwn then takes the
// map's lines from the plugin's own fetch (map mode, which reads the map itself), so mapHost is null here only when the plugin's fetch did not
// answer, or answered with no map, or when a current fetch (the
// project's or the plugin's) names no record: hooks/units-fetch.sh prints no maprec or maphost line, only its own
// testmap line, for a feed of another machine, with no record of this checkout's name, or when the host file is
// absent or not understood, even with a live feed of one machine (local). With no maprec line no record is looked
// up; with one and no maphost line the feed's map is never taken, not even from a feed of one machine (local): the session's host file can point at another
// build machine with a checkout at the same path, and, when a maprec line named a record of a live feed whose snapshot
// has a map (so the older fetch read none), a note says how to get a newer engine (OLD_MAP_FETCH: v1.12.0, the first
// whose fetch prints maphost), and the board's testMap is null: laid over the state (units.tsx boardPart), it clears a
// map a poll read while the stream was down, which the note says is not shown. With no such record, a feed of another machine, or
// a feed whose stream is down or whose record is rebuilding (its snapshot is old), the board has no testMap: the fetch's testmap line gives the map
// then, feed or not. So does a record whose snapshot began (its readAt: by this machine's clock, as the Board moves a
// build machine's snapshotAt by that machine's clock; with none, a feed of one machine's snapshotAt) before mapAt, when the fetch that read the map began (null: no
// fetch read one), or, with mapAt, a build machine's record whose readAt the Board does not say is moved (clocked): a
// stream that comes back prints its kept snapshot as live, not rebuilding, and that snapshot's map is older than the fetch's. ownAt: the fetch's ownat line; own is the board's only in a feed of that ssh target (empty: a feed
// of one machine) whose record named own is on that main, as the actions go to that machine: a feed that comes, or
// changes machine or main, between fetches is drawn with no fetch, so it is checked here on each build, not by the
// fetch. A fetch of an older engine names own with no ownat line: no project gets the keys then, with OLD_OWN_FETCH.
const sameMachine = (f: Feed, ssh: string | null) => (ssh === null ? false : ssh ? f.ssh === ssh : f.local)
// A live build machine's feed (of the machine mapHost names) whose record of mapRec has a readAt the Board does not
// say is on its own clock (clocked): boardOfFeed does not date its map after a fetch read one. An older fetch skips
// its own read for that map, so units.tsx collect then reads it with the plugin's map fetch.
export const undatedMap = (f: Feed | null, mapRec: string, mapHost: string | null) =>
  !!f && !f.local && sameMachine(f, mapHost) && f.records.some(x => x.main === mapRec && (x.live ?? f.live) && x.clocked !== true)
// Both notes say how the project gets a newer engine for each way its pack's plugin names one (docs/setup.md): a
// project that follows releases or main has no plugin.commit, and adding one would pin it to that commit.
const newerEngine = (to: string) => `a project that follows releases or main gets a newer engine when its loop, a hook or conveyor.sh take takes one; with plugin.commit in .conveyor/project.json, move it to ${to}`
export const OLD_MAP_FETCH = `units: the test map is not shown: this project's engine is too old to say which machine the map is on; ${newerEngine('a commit of v1.12.0 or later')}`
export const OLD_OWN_FETCH = `units: no project gets the keys on the live feed's board: this project's engine is too old to say which machine its record is on; ${newerEngine('a newer engine')}`
const feedFrom = (f: Feed, repo: string) => ({ ssh: f.local ? '' : f.ssh || null, main: f.records.find(r => r.repo === repo)?.main ?? '' })
const downNote = (f: Feed, what = 'the board') => `units: the live stream is down${f.error ? ` (${f.error})` : ''}; ${what} is as ${f.host || 'the host'} was ${f.heardAt ? `at ${clockOf(f.heardAt)}` : 'last heard'}`
export const boardOfFeed = (f: Feed, own: string, mapRec: string, mapHost: string | null, ownAt: OwnAt | null = null, mapAt: number | null = null): Pick<State, 'snap' | 'note' | 'notes' | 'host'> & Partial<Pick<State, 'testMap'>> => {
  const mine = ownAt && sameMachine(f, ownAt.ssh) && f.records.some(r => r.repo === own && r.main === ownAt.main) ? own : ''
  const b = boardFrom(f.host, f.records, mine)
  // A card's pictures are found, and its actions (a held pipeline change's too) sent, on the machine and main
  // its snapshot was read at, not where the session's host file points.
  const from = (repo: string) => feedFrom(f, repo || mine)
  if (b.snap) b.snap.needs = b.snap.needs.map(n => ({ ...n, from: from(n.repo) }))
  if (b.snap?.pipeline) b.snap.pipeline = b.snap.pipeline.map(p => ({ ...p, from: from(p.repo) }))
  // The own project's loop needs none: mine holds only when its record is on the machine and main its actions go to.
  if (b.snap) b.snap.loops = b.snap.loops.map(l => (l.repo === mine ? l : { ...l, from: from(l.repo) }))
  // The session's project keeps its push block also when this feed has it in another checkout, or not at all.
  if (b.snap) b.snap.session = own
  if (own && !ownAt) b.notes.push(OLD_OWN_FETCH)
  // stream.rebuilding holds only records whose own stream is up: another record's feed that is down does not hide one.
  b.notes.unshift(...(f.rebuilding ?? []).filter(x => x.lag > 60).map(x => rebuildingNote(x.repo, x.lag)))
  if (!f.live) b.notes.unshift(downNote(f))
  const r = mapRec ? f.records.find(x => x.main === mapRec && (x.live ?? f.live)) : undefined
  // The older fetch read no map when the snapshot's testMap is an object (its skip test).
  const tm = (r?.json as any)?.testMap
  if (r && mapHost === null && tm && typeof tm === 'object') {
    b.notes.push(OLD_MAP_FETCH)
    return { ...b, testMap: null }
  }
  // A record rebuilding on its kept snapshot (stream.rebuilding) has an old map, as a down stream's: the fetch reads it.
  if (!r || !sameMachine(f, mapHost) || f.rebuilding?.some(x => x.repo === r.repo)) return b
  // A snapshot that began before the fetch read its own map (a kept one a stream that came back printed) has an older map.
  // A build machine's feed is dated only when the Board says a clock line moved its readAt (clocked): an older Board's,
  // or one read before any clock line, is the host's date, which a host clock that runs ahead puts after mapAt. The
  // fetch's map stays over an undated one, and the fetch reads the map at each poll for it (units-fetch.sh; with an
  // older fetch, units.tsx collect).
  if (mapAt !== null && undatedMap(f, mapRec, mapHost)) return b
  // With no readAt (an older Board), a feed of one machine dates its snapshot by its own snapshotAt, on this clock.
  const began = r.readAt ?? (f.local ? time((r.json as any)?.snapshotAt) : null)
  if (mapAt !== null && began !== null && began < mapAt) return b
  return { ...b, testMap: testMapFrom((r.json as any)?.testMap) }
}

// The cards of own, the session's own project, carry no project name (laneCard finds the Fast lane's card among them);
// every other record's carry its repo. With no own (this checkout is no record's), every card carries its name.
const boardFrom = (name: string, records: ProjectRead[], own: string, kept: Feed | null = null, ownAt: OwnAt | null = null): Pick<State, 'snap' | 'note' | 'notes' | 'host'> => {
  const none = (why: string) => ({ snap: null, note: `${CANNOT} (${why})`, notes: [] as string[], host: name })
  const session = own
  const read = records.map(r => ({ ...r, rec: parseRecord(own && r.repo === own ? '' : r.repo, r.json, r.retried, r.repoUrl) }))
  const failed = read.filter(r => !r.rec)
  if (failed.length === read.length) return none(`${name} gave no snapshot`)
  const notes = failed.map(r => `units: the ${r.repo} snapshot cannot be read`)
  // Only replace failed host records. Keep their feed origin for pictures and actions.
  if (kept) for (const r of failed) {
    const old = kept.records.find(x => x.repo === r.repo)
    if (!old) continue
    if (r.repo === own && old.main !== ownAt?.main) own = ''
    const rec = parseRecord(r.repo === own ? '' : r.repo, old.json, old.retried, old.repoUrl)
    if (!rec) continue
    const from = feedFrom(kept, r.repo)
    for (const row of [...rec.needs, ...rec.pipeline, ...(r.repo === own ? [] : [rec.loop])]) row.from = from
    Object.assign(r, old, { rec })
    notes.push(downNote(kept, `the ${r.repo} snapshot`))
  }
  const recs = read.map(r => r.rec).filter((r): r is Rec => !!r)
  for (const r of read) if (r.rec && !r.rec.queue) notes.push(`units: the ${r.repo} queue was not read (GitHub did not list the issues)`)
  const queues = recs.map(r => r.queue).filter((q): q is Queued[] => !!q)
  const held = new Map<string, number>()
  for (const r of recs) for (const [k, n] of Object.entries(r.held)) held.set(k, (held.get(k) ?? 0) + n)
  const at = (t: number | null) => t ?? 0
  return {
    note: '', notes, host: name,
    snap: {
      own: own && read.some(r => r.rec && r.repo === own) ? own : '',
      session,
      // The feed can be live while the snapshot stays old. Its readAt is on the Board's clock.
      kept: read.flatMap(r => {
        const read = r.readAt ?? r.rec?.snapshotAt
        const json = r.json as any
        const why = r.live === false ? 'The live feed is down.' : json?.summaryBuilding === true ? 'Conveyor is building the card summaries again.'
          : json?.snapshotFailed ? 'The last refresh failed.' : ''
        const at = read == null ? null : confirmedAt(read, why, r.beat)
        return r.rec && at != null ? [{ repo: r.repo, at, why, every: num(json?.snapshotEvery) }] : []
      }),
      loops: read.flatMap(r => (r.rec ? [{ ...r.rec.loop, repo: r.repo }] : [])),
      // Your yes first, then the blocked cards; in each, the one waiting longest first.
      needs: recs.flatMap(r => r.needs).sort((a, b) => Number(b.yes) - Number(a.yes) || at(a.since) - at(b.since)),
      // The blocked cards the Foreman has, the one blocked longest first.
      foremanHas: recs.flatMap(r => r.foremanHas).sort((a, b) => at(a.since) - at(b.since)),
      belt: recs.flatMap(r => r.belt),
      // The records' pick orders as one list: each record's own order stands (see mergeQueues).
      queue: queues.length ? mergeQueues(queues) : null,
      order: recs.flatMap(r => r.order),
      queueMore: queues.some(q => q.length >= 10),
      readyMore: recs.some(r => r.readyMore),
      waits: recs.flatMap(r => r.waits),
      held: [...held].sort((a, b) => a[0].localeCompare(b[0])),
      badDeps: recs.flatMap(r => r.badDeps),
      cards: recs.reduce((n, r) => n + r.cards, 0),
      followups: { belt: recs.reduce((n, r) => n + r.followups.belt, 0), next: recs.flatMap(r => r.followups.next),
        held: recs.reduce((n, r) => n + r.followups.held, 0), issues: recs.reduce((n, r) => n + r.followups.issues, 0) },
      deploy: recs.flatMap(r => r.deploy),
      unpushed: recs.flatMap(r => r.unpushed.map(issue => ({ repo: r.loop.repo, issue }))),
      // Every record's, with its count of landed commits not pushed (the Actions tab's Push landed); pushLines draws
      // those with a push running or ended.
      pushes: recs.map(r => r.push),
      landed: recs.flatMap(r => r.landed).sort((a, b) => at(b.at) - at(a.at)),
      landedCount: recs.reduce((n, r) => n + r.landedCount, 0),
      // A record that was not read spent an unknown amount today, so the total is partial, like an unpriced step.
      todayUsd: failed.length || recs.some(r => r.todayUsd === null) ? null : Math.round(recs.reduce((n, r) => n + (r.todayUsd as number), 0) * 100) / 100,
      todayLeftOut: recs.reduce((n, r) => n + (r.todayLeftOut ?? 0), 0),
      todayEstimate: recs.reduce((n, r) => n + (r.todayEstimate ?? 0), 0),
      // Records that keep their state under one folder share a declined list, so a line is counted once by its id.
      judgeDeclined: [...new Map(recs.flatMap(r => r.judgeDeclined).map((d, i) => [d.id || `#${i}`, d.at])).values()],
      suites: recs.flatMap(r => r.suites),
      githubRuns: read.flatMap(r => (r.rec ? [{ ...r.rec.githubRuns, repo: r.repo }] : [])),
      drafts: recs.map(r => r.drafts),
      umbrellas: recs.flatMap(r => r.umbrellas),
      pipeline: recs.flatMap(r => r.pipeline),
      // Each record's rates, in the host file's order, by the record's name.
      rates: read.flatMap(r => (r.rec?.rates ? [{ ...r.rec.rates, repo: r.repo }] : [])),
      projects: read.map(r => r.repo),
    },
  }
}

// The 7-day usage limit, from the Board's limit file (limit.json, `{"limit": {usedPct, resetsAt, readAt, reading}, "projection":
// {projectedPct, ...}}`), which the Board writes beside data.js from its health panel's `panels.health.data.limit` and
// its metrics panel's limit projection. null when it holds no limit; projectedPct only when the projection gives one.
export const parseLimit = (text: string): Limit | null => {
  try {
    const j = JSON.parse(text), l = j?.limit
    const pct = num(l?.usedPct)
    const resetsAt = time(l?.resetsAt)
    const projectedPct = num(j?.projection?.projectedPct)
    const clis: CliLimit[] = []
    const claudeRows = Array.isArray(j?.claude) ? j.claude.filter((c: unknown): c is Record<string, unknown> => Boolean(c && typeof c === 'object')) : []
    if (claudeRows.length) {
      for (const c of claudeRows) {
        const acct = typeof c.account === 'string' && c.account ? c.account : null
        const label = claudeRows.length > 1 && acct ? `Claude (${acct})` : 'Claude'
        clis.push({
          cli: 'claude', label, pct: num(c.usedPct), resetsAt: time(c.resetsAt),
          readAt: time(c.readAt), stale: c.reading === 'stale',
          error: typeof c.error === 'string' ? c.error : null,
        })
      }
    } else if (pct !== null) {
      clis.push({ cli: 'claude', label: 'Claude', pct, resetsAt, readAt: time(l?.readAt), stale: l?.reading === 'stale' })
    }
    const cxRows = Array.isArray(j?.codexAccounts)
      ? j.codexAccounts.filter((c: unknown): c is Record<string, unknown> => Boolean(c && typeof c === 'object'))
      : []
    const pushCodex = (c: Record<string, unknown>, label: string) => {
      const cxFive = c.fiveHour && typeof c.fiveHour === 'object' ? c.fiveHour as Record<string, unknown> : null
      const err = typeof c.error === 'string' && c.error ? c.error : null
      clis.push({
        cli: 'codex', label, pct: num(c.usedPct), resetsAt: time(c.resetsAt),
        fiveHourPct: num(cxFive?.usedPct), fiveHourResetsAt: time(cxFive?.end),
        readAt: time(c.readAt), stale: Boolean(err), error: err,
      })
    }
    if (cxRows.length) {
      for (const c of cxRows) {
        const acct = typeof c.account === 'string' && c.account ? c.account : null
        pushCodex(c, cxRows.length > 1 && acct ? `Codex (${acct})` : 'Codex')
      }
    } else if (j?.codex && typeof j.codex === 'object') {
      pushCodex(j.codex as Record<string, unknown>, 'Codex')
    }
    if (j?.antigravity && typeof j.antigravity === 'object') {
      type AgGroup = { name: string; usedPct?: unknown; resetsAt?: unknown; fiveHour?: { usedPct?: unknown; end?: unknown } | null }
      const ag = j.antigravity, groups: unknown[] = Array.isArray(ag.groups) ? ag.groups : []
      // limit_summary() (conveyor/pylib/snapshot/panels.py) filters Antigravity groups using configured seat models.
      const shown = groups.filter((g): g is AgGroup =>
        Boolean(g && typeof g === 'object' && typeof (g as { name?: unknown }).name === 'string'))
      if (shown.length) {
        for (const g of shown) {
          clis.push({
            cli: 'antigravity', label: shown.length > 1 ? `Antigravity (${g.name})` : 'Antigravity',
            pct: num(g.usedPct), resetsAt: time(g.resetsAt),
            fiveHourPct: num(g.fiveHour?.usedPct), fiveHourResetsAt: time(g.fiveHour?.end),
            readAt: time(ag.readAt), stale: Boolean(ag.error), error: typeof ag.error === 'string' ? ag.error : null,
          })
        }
      } else {
        clis.push({
          cli: 'antigravity', label: 'Antigravity',
          pct: null, resetsAt: null,
          readAt: time(ag.readAt), stale: Boolean(ag.error), error: typeof ag.error === 'string' ? ag.error : null,
        })
      }
    }
    let todayCost: TodayCost | undefined
    if (j?.todayCost && typeof j.todayCost === 'object' && !Array.isArray(j.todayCost)) {
      const tc = j.todayCost as Record<string, unknown>
      const usdOk = tc.usd === null || num(tc.usd) !== null
      const loOk = Number.isInteger(tc.leftOut) && (tc.leftOut as number) >= 0
      const estOk = tc.estimate === undefined || (Number.isInteger(tc.estimate) && (tc.estimate as number) >= 0)
      const partOk = tc.partial === undefined || typeof tc.partial === 'boolean'
      const rawParts = tc.parts === undefined ? [] : tc.parts
      const partsOk = Array.isArray(rawParts) && rawParts.every((p: unknown) =>
        p && typeof p === 'object' && !Array.isArray(p)
        && typeof (p as Record<string, unknown>).name === 'string'
        && ((p as Record<string, unknown>).usd === null || num((p as Record<string, unknown>).usd) !== null)
        && Number.isInteger((p as Record<string, unknown>).leftOut) && ((p as Record<string, unknown>).leftOut as number) >= 0)
      if (usdOk && loOk && estOk && partOk && partsOk) {
        todayCost = {
          usd: tc.usd === null ? null : num(tc.usd),
          leftOut: tc.leftOut as number,
          estimate: (tc.estimate as number | undefined) ?? 0,
          partial: Boolean(tc.partial),
          parts: (rawParts as Record<string, unknown>[]).map(p => ({
            name: p.name as string,
            usd: p.usd === null ? null : num(p.usd),
            leftOut: p.leftOut as number,
          })),
        }
      }
    }
    if (!clis.length && !todayCost) return null
    return {
      pct, resetsAt, readAt: time(l?.readAt), stale: l?.reading === 'stale',
      ...(projectedPct === null ? {} : { projectedPct }),
      ...(todayCost ? { todayCost } : {}),
      clis,
    }
  } catch { return null }
}

// ---- what the views say ----

// A card with no issue that follows from another work, named by its kind and parent, as its name says (conveyor's
// tcadd() labels): `fu #N` for a review follow-up, `sp #N (n/of)` for a split part (`sp #N` when its row has no
// part, or the whole would pass SPLIT_ID_MAX), `test <file>` for a Tests page card
// (the test file's name without its folder and extension, cut to fit the matrix's ID column), `red <commit's first 7>`
// for a main-red fix card; its title is the work itself. null for any other card.
// Every ID fits ID_MAX columns but a split part's, which the owner let take up to SPLIT_ID_MAX for its (n/of).
const ID_MAX = 12
const SPLIT_ID_MAX = 16
const splitId = (n: string | undefined, c: Ref) => {
  const long = c.part ? `sp #${n} (${c.part.n}/${c.part.of})` : ''
  return long && long.length <= SPLIT_ID_MAX ? long : `sp #${n}`
}
const KINDS: [RegExp, (m: RegExpExecArray, c: Ref) => string][] = [
  [/^Review follow-up of #(\d+)$/, m => `fu #${m[1]}`],
  [/^Split part of #(\d+)$/, (m, c) => splitId(m[1], c)],
  [/^Tests page: (.+)$/, m => `test ${(m[1]?.split('/').pop() ?? '').replace(/\.test\.[^.]+$|\.[^.]+$/, '').slice(0, ID_MAX - 5)}`],
]
// A finding's title without its tags ([P1], [E2], [cleanup]), the place cut to the file's base name and the line:
// "[P2] [E1] conveyor/lib/auto.sh:239 The build host can ..." reads "auto.sh:239 The build host can ...". Any other title is kept.
// findingParts: its place ('' when it names none) and its words apart.
const findingParts = (title: string): { place: string; words: string } => {
  const bare = title.replace(/^(?:\[(?:P[0-3]|[A-Za-z]+[0-9]+|cleanup)\]\s*)+/, '')
  const m = /^(\S+?):(\d+(?:-\d+)?)\s+(.+)$/.exec(bare)
  return m ? { place: `${m[1]?.split('/').pop()}:${m[2]}`, words: m[3] ?? '' } : { place: '', words: bare }
}
const findingTitle = (title: string): string => {
  const f = findingParts(title)
  return f.place ? `${f.place} ${f.words}` : f.words
}
const kindOf = (c: Ref): { id: string; title: string } | null => {
  for (const [re, id] of KINDS) { const m = re.exec(c.name ?? ''); if (m) return { id: id(m, c), title: findingTitle(c.title) } }
  // A main-red fix card: its Title is its name, "Main is red (<commit>)"; the snapshot's title, which lists the failing cases, is not shown.
  const red = /^Main is red \(([0-9a-f]+)\)/.exec(c.name ?? '')
  return red?.[1] ? { id: `red ${red[1].slice(0, 7)}`, title: c.name ?? '' } : null
}
// A card by its issue; a card with no issue by its kind and parent (kindOf, repo before it, as before an issue number), else by its name; a branch by its title.
const named = (c: Ref) => { const k = kindOf(c); return k ? `${c.repo ? `${c.repo} ` : ''}${k.id}` : c.name ? `${c.repo ? `${c.repo} ` : ''}${c.name}` : '' }
const ref = (c: Ref) => (c.issue ? `${c.repo}#${c.issue}` : named(c) || c.title || 'a branch')
const titleOf = (c: Ref) => kindOf(c)?.title ?? c.title
export const nameOf = (c: Ref) => (c.issue || c.name ? `${ref(c)}${titleOf(c) ? ` ${titleOf(c)}` : ''}` : c.title || 'a branch with no issue')
// The round in progress, as the track names it ("review 2 of 3", "fix after review 1", "tests", "landing"). A review
// past the rule's count (after a landing conflict or a test fix) is named by its number alone.
export const stepOf = (b: Belt) => b.track?.label || (b.step === 'review' && b.review ? `review ${b.review}${b.of && b.review <= b.of ? ` of ${b.of}` : ''}` : b.step || 'step unknown')
// Why a blocked card has no Foreman (the snapshot's foremanWhy), in the words the Board shows for it (BLOCKED_SAYS,
// .claude/dashboard/parts/needs-actions.js).
const NO_FOREMAN: Record<string, string> = { 'no Foreman runs': 'Foreman not running', 'the Foreman did not respond': 'no response from the Foreman' }
const whatOf = (n: Need) => (n.yes ? `your yes: ${n.text || 'a visible change'}` : n.foreman?.ask ? `waits for your answer: ${n.foreman.note}` : `${n.noForeman || 'blocked'}: ${n.text || 'no reason recorded'}`)
const count = (n: number, word: string) => `${n} ${word}${n === 1 ? '' : 's'}`
// Dollars priced, `~` before them when a step is priced as an estimate, and the steps left out for having no price
// after them: `$4.12`, `~$4.12`, `$4.10 + 1 step not priced`. The priced part is never shown as the whole. short, for
// a narrow column, gives the gap as `+` alone (`$4.10+`); the caller shows the whole text where there is room for it.
const priceText = (v: number, gap: number, estimate: boolean, short = false) =>
  `${estimate ? '~' : ''}${usd(v)}${!gap ? '' : short ? '+' : ` + ${count(gap, 'step')} not priced`}`
// A card's dollars as priceText gives them; null when a step has no price and the snapshot gives no known dollars.
const cardDollars = (p: Priced, short = false): string | null => (p.usd !== null ? priceText(p.usd, 0, p.estimate)
  : p.usdKnown !== null && p.notPriced > 0 ? priceText(p.usdKnown, p.notPriced, p.estimate, short) : null)
const cost = (p: Priced, short = false): Seg => ({ t: cardDollars(p, short) ?? 'cost partial', c: C.cost })
// The known dollars and the gap on a line of their own, from column `at`, or further left where the text would not
// fit there: in full, else as `$4.10 + 1 not priced` where the full text is wider than the pane. Never cut.
const gapRow = (v: number, gap: number, estimate: boolean, at: number, w: number): Line => {
  const full = priceText(v, gap, estimate), t = cols(full) <= w || !gap ? full : `${estimate ? '~' : ''}${usd(v)} + ${gap} not priced`
  return fitWidth([{ t: ' '.repeat(Math.max(0, Math.min(at, w - cols(t)))) }, { t, c: C.cost }], w)
}
// Under a table row whose Cost column gives the short form (`$4.10+`): the known dollars and the gap (gapRow); nothing
// when the card has no gap.
const gapLine = (p: Priced, at: number, w: number): Line[] => (p.usd === null && p.usdKnown !== null && p.notPriced > 0
  ? [gapRow(p.usdKnown, p.notPriced, p.estimate, at, w)] : [])
// Under a table row in a pane too narrow for its Cost column: the card's dollars (`~$4.12`), or the known dollars and
// the gap, as gapRow gives them; `cost partial` when the snapshot gives no dollars known.
const dollarsLine = (p: Priced, at: number, w: number): Line[] => {
  if (p.usd !== null) return [gapRow(p.usd, 0, p.estimate, at, w)]
  const gap = gapLine(p, at, w)
  return gap.length ? gap : [fitWidth([{ t: ' '.repeat(at) }, cost(p)], w)]
}
// The day's dollars: the full Conveyor total from limit.json when present, else the snapshot's priced card steps.
const dayCostOf = (snap: Snap, limit: Limit | null = null): { usd: number | null; leftOut: number; estimate: boolean } =>
  (limit?.todayCost
    ? { usd: limit.todayCost.usd, leftOut: limit.todayCost.leftOut, estimate: limit.todayCost.estimate > 0 }
    : { usd: snap.todayUsd, leftOut: snap.todayLeftOut ?? 0, estimate: (snap.todayEstimate ?? 0) > 0 })
const dayDollars = (snap: Snap, short = false, limit: Limit | null = null): string | null => {
  const dc = dayCostOf(snap, limit)
  return dc.usd === null ? null : priceText(dc.usd, dc.leftOut, dc.estimate, short)
}
// A card's measurements, as the dashboard's per-card detail gives them, in two lines: where its time went,
// then what it made and cost. A reading that was not taken reads "missing", never 0. [] for a snapshot without them.
export const metricsText = (m: Metrics | null): string[] => {
  if (!m) return []
  const sec = (v: number | null) => (v === null ? 'missing' : fmtStep(v))
  const n = (v: number | null) => (v === null ? 'missing' : String(v))
  const found = m.findings ? LEVELS.filter(k => m.findings![k] > 0).map(k => `${m.findings![k]} ${k}`).join(', ') || 'none' : 'missing'
  return [
    [`lead ${sec(m.leadSec)}`, `cycle ${sec(m.cycleSec)}`, `queued ${sec(m.queueSec)}`, `slot wait ${sec(m.slotSec)}`, `build ${sec(m.buildSec)}`, `review ${sec(m.reviewSec)}`,
      `fix ${sec(m.fixSec)}`, `tests ${sec(m.testSec)}`, `landing ${sec(m.landSec)}`, `to push ${sec(m.pushSec)}`, `waiting on you ${sec(m.waitMaxSec)}`].join(' · '),
    [m.diff ? `${count(m.diff.files, 'file')} +${m.diff.added} −${m.diff.removed}` : 'diff missing', `findings ${found}`, `reviews ${n(m.reviews)}`, `rebuilds ${n(m.rebuilds)}`,
      `retries ${n(m.retries)}`, `depth ${n(m.depth)}`, `follow-ups ${n(m.followups)}`, `limit ${m.limitUsed === null ? 'missing' : `${m.limitUsed} pts`}`,
      `${m.tokens === null ? 'missing' : tokens(m.tokens)} tokens`,
      cardDollars({ usd: m.usd, usdKnown: m.usdKnown, notPriced: m.unpriced ?? 0, estimate: m.estimate }) ?? (m.unpriced ? `cost partial: ${count(m.unpriced, 'step')} not priced` : 'cost missing'),
      ...(m.blockClass ? [`blocked: ${m.blockClass}`] : [])].join(' · '),
  ]
}
// One step of a card's timeline: `build · 10m · 1.0M tokens · $2.00 · claude-sonnet-5-5 high · turns 3 · API 3s ·
// tools Bash 2, Read 1 · refused 1 · cache hits 97% · ran claude-opus-5-5`; a review adds its findings, a test run its
// counts. A reading that was not taken reads "missing"; dollars that are an estimate read `~$2.00`.
export const timelineText = (s: TimelineStep): string => {
  const n = (v: number | null) => (v === null ? 'missing' : String(v))
  const parts = [`${s.step}${s.result && s.result !== 'ok' ? ` ${s.result}` : ''}`, s.sec === null ? 'missing' : fmtStep(s.sec),
    `${s.tokens === null ? 'missing' : tokens(s.tokens)} tokens`, s.usd !== null ? priceText(s.usd, 0, s.estimate) : `not priced: ${s.unpriced || 'no reason given'}`]
  if (s.model) parts.push(s.model + (s.effort ? ` ${s.effort}` : ''))
  if (s.counts) parts.push(`findings ${LEVELS.filter(k => s.counts![k] > 0).map(k => `${s.counts![k]} ${k}`).join(', ') || 'none'}`)
  if (s.tests) parts.push(`tests ${n(s.tests.passed)} passed, ${n(s.tests.failed)} failed, ${n(s.tests.skipped)} skipped of ${n(s.tests.total)} (${n(s.tests.files)} files)`)
  if (s.stats) {
    const st = s.stats, tools = st.tools ? Object.entries(st.tools) : null
    parts.push(`turns ${n(st.turns)}`)
    if (s.step !== 'review') parts.push(`API ${st.apiSec === null ? 'missing' : fmtStep(st.apiSec)}`)
    parts.push(`tools ${tools === null ? 'missing' : tools.length ? tools.map(([k, v]) => `${k} ${v}`).join(', ') : 'none'}`)
    if (s.step !== 'review') parts.push(`refused ${n(st.refused)}`, `cache hits ${st.cacheHit === null ? 'missing' : `${Math.round(st.cacheHit * 1000) / 10}%`}`,
      `ran ${st.models === null ? 'missing' : st.models.join(', ') || 'none'}`)
  }
  return parts.join(' · ')
}
// Parts joined with " · " (or `sep`) and wrapped at the width, never cut: a later field must not fall off a narrow
// terminal. A wrapped line is indented two more when it fits. A part wider than a line is broken at its ", ", then at
// its spaces (joined by a space, as in the part); a word wider than a line is broken between characters (pieces).
const wrapParts = (parts: string[], w: number, lead: string, sep = ' · ', style: Omit<Seg, 't'> = { d: true }): Line[] => {
  const out: Line[] = []
  let cur = ''
  const add = (p: string, join: string) => {
    const next = cur ? `${cur}${join}${p}` : `${lead}${p}`
    if (cur && cols(next) > w) {
      out.push([{ ...style, t: cur }])
      cur = cols(`${lead}  ${p}`) <= w ? `${lead}  ${p}` : `${lead}${p}`
    } else cur = next
  }
  for (const p of parts) {
    if (cols(`${lead}${p}`) <= w) add(p, sep)
    else p.split(', ').forEach((q, i, l) => pieces(i < l.length - 1 ? `${q},` : q, w - cols(lead) - 2).forEach((x, j) => add(x, i || j ? ' ' : sep)))
  }
  if (cur) out.push([{ ...style, t: cur }])
  return out.map(l => fitWidth(l, w))
}
// The two lines of metricsText, then one line a finished step (its timeline), each wrapped.
const metricsLines = (m: Metrics | null, w: number): Line[] => [
  ...metricsText(m).flatMap(t => wrapParts(t.split(' · '), w, '    ')),
  ...(m ? m.timeline.flatMap(s => wrapParts(timelineText(s).split(' · '), w, '      ')) : []),
]

// A review's findings by level, "1 P1, 2 P2"; '' when none were counted.
const findingsOf = (r: Review, sep = ', ') => (r.counts ? LEVELS.filter(k => r.counts![k] > 0).map(k => `${r.counts![k]} ${k}`).join(sep) : '')
// `R1 NO-GO  1 P1, 2 P2`, `R2 GO`: a finished review with its findings by level, or its verdict alone.
export const reviewText = (r: Review): string => {
  const found = findingsOf(r)
  return `R${r.round} ${r.verdict || 'no verdict'}${found ? `  ${found}` : ''}`
}
// The judge on a card's latest review: `judge: 2 accepted, 1 declined`, marked when the GO came only from its
// declining every finding. '' when the judge did not run on that review.
const judgeText =(rs: Review[]): string => {
  const j = rs.at(-1)?.judge
  return j ? `judge: ${j.accepted} accepted, ${j.declined} declined${j.go ? ' · GO from declines only' : ''}` : ''
}
// How a card took up its issue's kept patch, as its start line says (track.kept), dim and cut at the width: [] when
// that line gives no reason.
const keptLine = (t: Track | null, w: number, pad: string): Line[] => (t && t.kept ? [fitWidth([{ t: `${pad}${t.kept}`, d: true }], w)] : [])
const judgeLine = (rs: Review[], w: number, pad: string): Line[] => {
  const t = judgeText(rs)
  return t ? [fitWidth([{ t: `${pad}${t}`, d: true }], w)] : []
}

// A card's six steps joined into one track: a done step has its check mark and a filled join, the
// step in progress is lit (▶, bold), a step to come is dim, a skipped step has a dash, a failed one is red with ✗.
// What was measured goes in: a step that ran more than once its count (`Review 2 of 3`, `Fix 2`, as the
// dashboard names them) and a done step the time it took (`✓ Build 16m`). When the width is short the joins narrow
// first (`━`), then a count reads `2/3`, then the times give way from the last done step back, and only then the
// counts; the six steps are never cut. At the panel's 62 columns a card in its tests keeps every time and count; what
// a narrower or fuller track has no room for, trackLines shows on a line under it.
const stepCount = (st: Step, short: boolean): string => {
  const n = st.n ?? 0
  if (n < 1 || (n === 1 && st.state !== 'now')) return ''
  if (st.name === 'Review') return ` ${n}${st.of !== null && n <= st.of ? (short ? `/${st.of}` : ` of ${st.of}`) : ''}`
  return st.name === 'Fix' ? ` ${n}` : ''
}
// A reply-check fix is Build's, never Fix's (the dashboard's names): "▶ Build · reply check fix", "✓ Build · reply check fixed".
// The review gate's lint fix after the build is Build's too: "▶ Build · lint fix", "✓ Build · lint fixed"; the landing
// gate's is a Fix round: "▶ Fix 2: lint findings" (track.jq lintFix). The review gate's after a fix round is that Fix
// round's, the same; after a rebuild it is Land's: "▶ Land · lint fix".
// Build also says when the card was split for its size (track.jq grown): ' · split for its size, 5 → 2 files'.
const stepNote = (st: Step, t: Track): string =>
  st.ready && st.state === 'now' ? ': getting ready'
  : st.name === 'Fix' ? (st.lintFix === 'now' && st.state === 'now' ? ': lint findings' : '')
  : st.name === 'Land' ? (st.lintFix === 'now' && st.state === 'now' ? ' · lint fix' : '')
  : st.name !== 'Build' ? '' : (st.replyFix === 'now' && st.state === 'now' ? ' · reply check fix' : st.replyFix === 'done' && st.state === 'done' ? ' · reply check fixed' : '')
    + (st.lintFix === 'now' && st.state === 'now' ? ' · lint fix' : st.lintFix === 'done' && st.state === 'done' ? ' · lint fixed' : '')
    + (t.grown ? ` · split for its size, ${t.grown.before} → ${t.grown.after} files` : '')
const trackFit = (t: Track, w: number): { segs: Seg[]; count: 'full' | 'short' | null; times: number } => {
  const done = t.steps.flatMap((st, i) => (st.state === 'done' && st.sec !== null ? [i] : []))
  // wide: the joins ` ━━ ` (else `━`); count: 'full', 'short' or none; times: how many done steps, from the first, keep their time.
  const build = (wide: boolean, count: 'full' | 'short' | null, times: number): Seg[] => {
    const timed = new Set(done.slice(0, times))
    const segs: Seg[] = [{ t: ' ' }]
    t.steps.forEach((st, i) => {
      if (i) segs.push(st.state === 'todo' ? { t: wide ? ' ── ' : '─', c: C.dim } : { t: wide ? ' ━━ ' : '━', c: st.state === 'failed' ? C.bad : C.ok })
      const name = `${st.name}${count ? stepCount(st, count === 'short') : ''}`, note = count ? stepNote(st, t) : ''
      if (st.state === 'done') segs.push({ t: `✓ ${name}${timed.has(i) ? ` ${fmtStep(st.sec as number)}` : ''}${note}`, c: C.ok })
      else if (st.state === 'now') segs.push({ t: `▶ ${name}${note}`, c: C.work, b: true })
      else if (st.state === 'skipped') segs.push({ t: `– ${name}`, c: C.dim })
      else if (st.state === 'failed') segs.push({ t: `✗ ${name}`, c: C.bad, b: true })
      else segs.push({ t: name, c: C.dim })
    })
    return segs
  }
  const all = done.length
  const ladder: Array<[boolean, 'full' | 'short' | null, number]> = [
    [true, 'full', all], [false, 'full', all], [false, 'short', all],
    ...Array.from({ length: all }, (_, k): [boolean, 'short', number] => [false, 'short', all - 1 - k]),
    [true, null, 0], [false, null, 0],
  ]
  for (const [wide, count, times] of ladder) {
    const segs = build(wide, count, times)
    if (cols(plain(segs)) <= w) return { segs, count, times }
  }
  return { segs: fitWidth(build(false, null, 0), w), count: null, times: 0 }
}
// The track, then, when the width made it drop a done step's time or a step's count, those steps whole on a dim line
// under it (`    Test 16m · Land 16m`), wrapped at the width: every measured time and count stays on the view.
export const trackLines = (t: Track, w: number, lead = ''): Line[] => {
  const fit = trackFit(t, w - cols(lead))
  const timed = new Set(t.steps.flatMap((st, i) => (st.state === 'done' && st.sec !== null ? [i] : [])).slice(0, fit.times))
  const dropped = t.steps.flatMap((st, i) => {
    const time = st.state === 'done' && st.sec !== null && !timed.has(i) ? ` ${fmtStep(st.sec)}` : ''
    const n = fit.count === null ? stepCount(st, false) : '', note = fit.count === null ? stepNote(st, t) : ''
    return time || n || note ? [`${st.name}${n}${time}${note}`] : []
  })
  return [[...(lead ? [{ t: lead }] : []), ...fit.segs], ...(dropped.length ? wrapParts(dropped, w, '    ') : [])]
}
// The step a blocked card stopped in and how long it ran: "failed at Build (step 1 of 6) after 12m". '' for a card
// that failed no step (it waits for a yes) or whose track was not given.
export const stoppedOf = (t: Track | null): string => {
  const i = t ? t.steps.map(st => st.state).lastIndexOf('failed') : -1
  if (!t || i < 0) return ''
  const st = t.steps[i]
  return `failed at ${st.name} (step ${i + 1} of ${t.steps.length})${st.sec === null ? '' : ` after ${fmtStep(st.sec)}`}`
}
// What the card is doing, as the measured time in its step says it: "fixing 2m", "pushing 51s".
const DOING = ['building', 'reviewing', 'fixing', 'testing', 'landing', 'pushing']
const doingText = (t: Track | null, since: number | null, now: number): string => {
  const at = t && t.at !== null ? t.at : null
  if (t?.label === 'lint' || (at === 3 && t?.steps[at]?.ready)) return t.label
  const s = since === null ? null : fmtStep(Math.max(0, Math.round((now - since) / 1000)))
  if (at === 5 && t!.steps[5].state === 'failed') return `push failed${s ? ` ${s}` : ''}`
  // The follow-ups are filed before the landing, as part of Land, so the track never steps back.
  if (at === 4 && t!.label === 'filing follow-ups') return `filing follow-ups${s ? ` ${s}` : ''}`
  // A session asked the owner a decision (track.jq): no step runs, so the step's verb would read as a stuck session.
  if (at !== null && t!.label === 'waiting for your decision') return `${t!.label}${s ? ` ${s}` : ''}`
  // A Test step on its second run or later: s is this run's time, and the time of all its runs (the earlier ones', the
  // step's sec, and this one's) is said apart: "testing 11m · 3rd run, 2h 6m in all" (#433).
  const n = at === 3 ? t!.steps[3].n : null
  const runs = n !== null && n > 1 && since !== null ? ` · ${nth(n)} run, ${fmtStep((t!.steps[3].sec ?? 0) + Math.max(0, Math.round((now - since) / 1000)))} in all` : ''
  return at === null ? (s ? `${s} in this step` : '') : `${DOING[at]}${s ? ` ${s}` : ''}${runs}`
}
const nth = (n: number) => `${n}${[11, 12, 13].includes(n % 100) ? 'th' : ['th', 'st', 'nd', 'rd'][n % 10] || 'th'}`
// A follow-up's title is the finding it was filed for ("[P2] .claude/dashboard/panels/board.js:40 The board shows a
// stale snapshot when ..."); its short title says what it fixes: the file's name and the finding's first words ("Board:
// Board shows a stale snapshot"). A title that is not a finding is kept, and cut at the width where it is shown.
export const shortTitle = (title: string): string => {
  // The level, then any tags ([E1], [cleanup]: the Board's HEAD_RE takes the same), then the place.
  const m = /^(?:\[P[0-3]\](?:\s*\[(?:[A-Za-z]+[0-9]+|cleanup)\])*\s+)?(\S+?\.[A-Za-z0-9]+):\d+(?:-\d+)?\s+(.+)$/.exec(title)
  if (!m) return title
  const base = (m[1].split('/').pop() ?? m[1]).replace(/\.[^.]+$/, '').replace(/[-_.]+/g, ' ').trim()
  const first = m[2].split(/[.;:,]\s|\s[—–-]\s|\.$/)[0].replace(/^(the|a|an)\s+/i, '').trim()
  const words = first.split(/\s+/).slice(0, 6).join(' ')
  if (!base || !words) return title
  return `${base.charAt(0).toUpperCase()}${base.slice(1)}: ${words.charAt(0).toUpperCase()}${words.slice(1)}`
}
// A time of day, with the date when it is not today's.
const whenOf = (t: number, now: number) => {
  const d = new Date(t), n = new Date(now)
  return d.toDateString() === n.toDateString() ? clockOf(t) : `${d.toLocaleString('en-US', { month: 'short' })} ${d.getDate()} ${clockOf(t)}`
}
// A card's overall time: the earlier cards' seconds and its own from its pick-up to its end, or to now while it is open.
const overallOf = (x: Times, now: number): number | null =>
  x.totalSec !== null ? x.totalSec : x.pickedAt === null ? null : x.priorSec + Math.max(0, Math.round((now - x.pickedAt) / 1000))

// The card that lands the Fast lane's branch, found as `conveyor.sh land-branch` names it: a branch named as a card
// id of the own project (c<time>-<project>-<issue>) lands as that issue; any other branch, a number in its name or
// not, lands as issue 0 under its first commit's subject. A board with no own project (a feed's board that dropped it:
// boardOfFeed) has no card of this checkout to find, so it says nothing of the card rather than `not landed`.
export const laneCard = (s: State): string => {
  if (!s.snap || !s.snap.own || s.fast.state !== 'ok' || !s.fast.ahead) return ''
  const tag = (s.snap.own ?? '').replace(/[^A-Za-z0-9]/g, '-')
  const n = Number((tag && new RegExp(`^c\\d{8}T\\d{6}-${tag}-([1-9]\\d{0,8})$`).exec(s.fast.branch)?.[1]) || 0)
  const subject = s.fast.subject.slice(0, 200)
  const mine = (c: Card) => !c.repo && c.issue === n && (n > 0 || c.title === subject)
  const belt = s.snap.belt.find(mine)
  if (belt) return `card on the belt: ${stepOf(belt)}`
  if (s.snap.needs.some(mine)) return 'card needs you'
  const landed = s.snap.landed.find(mine)
  return landed ? `card ${landed.closed ? 'closed' : 'landed'}${landed.at ? ` ${clockOf(landed.at)}` : ''}` : 'not landed'
}
export const fastText = (s: State): string => {
  const f = s.fast
  if (f.state === 'none') return 'no worktree on this machine'
  if (f.state === 'unread') return 'not read: git did not answer'
  if (f.state === 'norecord') return 'not read: the host file has no record of this checkout'
  if (f.state !== 'ok') return `not read: ${WHY.config}` // config, the one state left
  if (!f.ahead && !f.dirty) return 'nothing open'
  return [
    ...(f.ahead ? [`${count(f.ahead, 'commit')} ${f.branch === 'HEAD' ? 'on no branch' : `on ${f.branch}`}${f.subject ? `: ${f.subject}` : ''}`] : []),
    ...(f.dirty ? [`${count(f.dirty, 'file')} uncommitted`] : []),
    laneCard(s),
  ].filter(Boolean).join(' · ')
}
// The Foreman indicator for the session `sid`, from the fetch's foreman fields: <session the role mark names> <waiter
// pid> <its commit, - from a checkout> <its session> <1: that waiter runs> <the commit the project runs now> <each
// watcher name:up|starting|down> <the waiter's state, lib.sh waiter_state: listening, starting again, or down: <why>> <since
// when the watcher is down, or empty>.
// Listening: this session holds the role, and its waiter runs from the install the project runs now with every
// watcher up or starting. With no waiter running, the state says whether one is starting again (it ended under a minute ago) or
// is down and why, after "watcher: down since <time>" when the fetch knows the time. An install is old only when both commits are named and differ: a waiter from a
// checkout, or a project that names no commit, never moves (waiter.sh moved).
const COMMIT = /^[0-9a-f]{40}$/
export const foremanOf = (f: string[] | null, sid: string): Foreman | null => {
  if (!f) return null
  const [mark = '', pid = '', commit = '', wsid = '', live = '', cur = '', watch = '', state = '', since = ''] = f
  const watchers = watch.split(' ').filter(Boolean).map(w => w.split(':'))
  const cli = /^fm-(.+)-[0-9a-f]{32}$/.exec(mark)?.[1] || 'claude'
  const running = live === '1' && !!mark && wsid === mark
  const detail = [
    `role: ${mark ? cli + ' ' + mark : 'no session'}${mark && mark === sid ? ' (this one)' : ''}`,
    running || live === '1' ? `waiter ${pid} on ${COMMIT.test(commit) ? commit.slice(0, 7) : 'a checkout'}${running ? '' : ` for ${wsid || 'no session'}`}` : 'no waiter',
    ...(watchers.length ? [`watchers: ${watchers.map(([n, st]) => `${n} ${st}`).join(', ')}`] : []),
    ...(f[9] ? [f[9]] : []),
  ].join(' · ')
  // A watcher the waiter has not started yet or starts again (starting, hooks/units-fetch.sh) is not down; any state
  // but up and starting is.
  const down = watchers.find(([, st]) => st !== 'up' && st !== 'starting')
  const waiter = state === 'starting again' ? 'waiter starting again' : state.startsWith('down: ') ? `waiter ${state}` : 'no waiter running'
  const why = cli === 'claude' && (!sid || mark !== sid) ? 'not the Foreman session'
    : !running ? (live !== '1' && since ? `watcher: down since ${since} (${waiter})` : waiter)
    : COMMIT.test(commit) && COMMIT.test(cur) && commit !== cur ? 'waiter on an old install'
    : down ? (since ? `watcher: down since ${since} (${down[0]})` : `watcher down: ${down[0]}`)
    : ''
  return { ok: !why, why, detail }
}
const foremanText = (m: Foreman) => (m.ok ? 'Foreman listening' : `Foreman not listening: ${m.why}`)
// The details wrapped at the width after a " · " or ", ", never cut: a watcher's state must not fall off a narrow
// pane. A wrapped line is indented two more; only one piece wider than the whole line is cut.
const foremanDetail = (detail: string, w: number): Line[] => {
  const out: string[] = []
  let cur = '  '
  for (const p of detail.split(/(?<=, | · )/)) {
    if (cur.trim() && cols(`${cur}${p}`.trimEnd()) > w) { out.push(cur.trimEnd()); cur = '    ' }
    cur += p
  }
  out.push(cur.trimEnd())
  return out.map(t => fitWidth([{ t, d: true }], w))
}
const PULSE = '/pulse'
// The plugin problems' file as a file:// URL, which the terminal opens, indented two. The URL itself is never cut or
// broken, as a cut URL opens the wrong file: /pulse shows it whole. The pane (pane) draws a Link with no label to it
// only when the whole URL fits: a terminal with no hyperlinks draws a labeled Link as the label and then the whole URL.
// When it does not fit, a short line points to /pulse; Desktop, which wraps text and takes no file:// Link, shows the
// whole URL as text there (dt).
const bugsLink = (bugs: PluginBugs, w: number, pane: boolean): Line => {
  const url = `file://${encodeURI(bugs.path)}`
  if (!pane) return [{ t: `  ${url}`, d: true }]
  return cols(url) <= w - 2 ? [{ t: '  ', d: true }, { t: url, u: url, d: true }]
    : [{ t: '  ', d: true }, { t: plain(fitWidth([{ t: `its file: see ${PULSE}` }], w - 2)), dt: url, d: true }]
}
// The indicator and the lines under it. None where no Foreman is expected. The plugin problems the Foreman noted
// follow, with a link to their file (bugsLink): only the owner can fix or file them in the plugin's repository.
// pane: the lines are the pane's.
export const foremanModel = (s: State, w: number, pane = false): Line[] => [
  ...(s.foreman ? [
    [{ t: foremanText(s.foreman), c: s.foreman.ok ? C.ok : C.you, b: !s.foreman.ok }],
    ...foremanDetail(s.foreman.detail, w),
  ] : []),
  ...(s.pluginBugs ? [
    fitWidth([{ t: `${s.pluginBugs.n} plugin problem${s.pluginBugs.n === 1 ? '' : 's'} noted`, c: C.you, b: true }], w),
    bugsLink(s.pluginBugs, w, pane),
  ] : []),
]

// The test map's one line, in /pulse and the pane: while a run makes it, how many of its test files have run and for
// how long, with a bar at the right edge (kept whole, the text cut first); else its state. None when neither the fetch nor the feed gave one.
export const testMapModel = (s: State, w: number): Line[] => {
  const m = s.testMap
  if (!m) return []
  if (m.state === 'running') {
    const took = m.started === null ? '' : ` · ${fmtSec(Math.max(0, Math.round(s.now / 1000 - m.started)))}`
    return [spread([{ t: `Test map: ${m.done} of ${m.of} test files${took}`, c: C.work }], gauge(m.of ? (100 * m.done) / m.of : 0), w)]
  }
  const line: Line = m.state === 'failed' ? [{ t: `Test map: failed${m.why ? `: ${m.why}` : ''}`, c: C.bad }]
    : m.state === 'off' ? [{ t: 'Test map: off', d: true }]
    : m.state === 'none' ? [{ t: 'Test map: not made yet · run /conveyor-belt:setup to make it', c: C.you }]
    : [{ t: `Test map: ${m.sources} source, ${count(m.tests, 'test file')}${m.age === null ? '' : m.age ? ` · ${count(m.age, 'commit')} behind main` : ' · up to date with main'}`, d: true }]
  return [fitWidth(line, w)]
}

// The old-engine line, in /pulse and the pane, as doctor prints it: wrapped at the width between words and never cut,
// so the command that fixes it can be copied whole (a path wider than the view stays whole on its own line). A
// wrapped line is indented two. None when the fetch printed none.
export const engineModel = (s: State, w: number): Line[] => {
  if (!s.engine) return []
  const out: string[] = []
  let cur = ''
  for (const word of s.engine.split(' ')) {
    const next = cur ? `${cur} ${word}` : `${out.length ? '  ' : ''}${word}`
    if (cur.trim() && cols(next) > w) { out.push(cur); cur = `  ${word}` } else cur = next
  }
  if (cur) out.push(cur)
  return out.map((t): Line => [{ t, c: C.bad }])
}

// The Research lane's run is its newest Claude session in the lane's worktree: working while that session wrote in the
// last five minutes.
const WORKING_MS = 5 * 60_000
export const researchText = (s: State): string => {
  const r = s.research
  if (r.state === 'none') return 'no worktree on this machine'
  if (r.lastAt === null) return 'no run recorded'
  const ago = since(r.lastAt, s.now)
  return `${s.now - r.lastAt < WORKING_MS ? 'working' : 'idle'} · last activity ${ago} ago`
}

const head = (t: string, n: number, c: string = C.head): Line => [{ t, c, b: true }, ...(n ? [{ t: ` (${n})`, c }] : [])]
const empty = (t: string): Line => [{ t: `  ${t}`, d: true }]
// One item: a mark, a name, details after it and a value at the right edge. The name gives way first.
const item = (mark: Seg, name: Seg, details: Seg[], right: Seg[], w: number): Line => {
  const fixed = cols(mark.t) + 1 + cols(plain(details)) + (right.length ? cols(plain(right)) + 2 : 0)
  return spread([mark, { t: ' ' }, ...fitWidth([name], Math.max(8, w - fixed)), ...details], right.length ? right : null, w)
}

const todaySeg = (snap: Snap, short = false, limit: Limit | null = null): Seg => { const d = dayDollars(snap, short, limit); return d === null ? { t: 'today partial', c: C.cost } : { t: `today ${d}`, c: C.cost, b: true } }
// The first of the right parts given, widest first, that spread() keeps at w columns (it drops one wider than w - 3)
// and that leaves the left part given beside it whole (spread() cuts the left to make room for the right: at 40
// columns, `today $4.50 + 2 steps not priced` would cut `/pulse · shop paused` to six columns); the last when none is.
const fitting = (rights: Seg[][], w: number, left: Line = []): Seg[] =>
  rights.find(r => cols(plain(r)) + 3 <= w && cols(plain(left)) + cols(plain(r)) + 2 <= w) ?? (rights.at(-1) as Seg[])
// A loop that is not picking, as its control record makes it: `shop paused`, `shop: no loop process`.
// Nothing while every loop runs.
const loopText = (snap: Snap): string => snap.loops
  .map(l => (l.loop === false ? `${l.repo}: no loop process` : l.state && l.state !== 'running' ? `${l.repo} ${l.state}${l.reason ? `: ${l.reason}` : ''}` : ''))
  .filter(Boolean).join(' · ')
// A project's cards that take a slot, for its head in ON THE BELT and BUILD MATRIX (slotsOf()). A card that lands or
// has landed, in Push, is the one kind on the belt that takes no slot. While the snapshot is behind, the count is
// loop.json's now (now): the kept belt can still hold a
// card's old row beside the cards started since, which would count it twice. When now is unknown while a loop process
// lives (loop true, health.loop: a loop that restarted has written loop.json with no counts, sayself() in lib/run.sh, until its
// first turn), the count is null, drawn `?`: the kept health.building and the kept belt can still count a card that
// has finished since. When now is unknown and no loop runs here (a snapshot made where the loop does not run has no
// loop.json to read), the count is health.building, then the belt's cards that take a slot:
// never 0 for a count nobody knows. The Board counts it so only while the snapshot is behind its card records
// (recordsNewer), not when only loop.json is newer. When not behind, the count is the larger of health.building and the
// belt's cards that take a slot: health.building is the loop's count at its last write of loop.json, which a turn that
// fills many slots leaves below the belt (slotCount(), BUILD MATRIX's count too). With no health.building (no loop
// runs), every card on the belt; with a cap, less the cards in Push, which the head names `landing not counted`.
const slotCount = (l: Loop): number | null => (l.behind ? l.now ?? (l.loop === true ? null : l.building ?? l.onBelt - l.landing)
  : l.building === null ? l.onBelt - (l.cap !== null ? l.landing : 0) : Math.max(l.building, l.onBelt - l.landing))
// The head's follow-ups figures (followupsOf()), every follow-up counted once, the follow-up issues queued among them:
// `follow-ups 6 (2 on the belt · 2 queued · 1 held)`, as parts to wrap whole; none without one.
const followParts = (snap: Snap): string[] => {
  const f = snap.followups
  const all = f ? f.belt + f.next.length + f.held + f.issues : 0
  return f && all ? [`follow-ups ${all} (${f.belt} on the belt`, `${f.next.length} queued`, `${f.held} held)`] : []
}
const loopSegs = (snap: Snap): Seg[] => (loopText(snap) ? [{ t: ' · ' }, { t: loopText(snap), c: C.you, b: true }] : [])

// The head: /pulse, today's cost and the host (the cost on a line of its own, or its gap on one, when the width
// is short: headerModel); then the weekly limit with its reset, and the counts on the belt and queued, and the
// follow-ups figures (followParts()).
const queuedText = (snap: Snap) => (snap.queue === null ? 'queue not read' : `${snap.queue.length}${snap.queueMore ? '+' : ''} queued`)
const isLimitOld = (c: CliLimit, now: number): boolean => {
  const rAt = c.pct !== null ? c.resetsAt : (c.fiveHourResetsAt ?? c.resetsAt)
  return c.stale || (rAt !== null && rAt <= now) || c.readAt === null || now - c.readAt > 15 * 60 * 1000
}
const limitClisOf = (s: State): CliLimit[] => (!s.limit ? [] : Array.isArray(s.limit.clis) ? s.limit.clis
  : [{ cli: 'claude', label: 'Claude', pct: s.limit.pct, resetsAt: s.limit.resetsAt, readAt: s.limit.readAt, stale: s.limit.stale }])
const cliSegs = (c: CliLimit, now: number, withReset = false): Seg[] => {
  const hasFive = c.pct === null && c.fiveHourPct !== null && c.fiveHourPct !== undefined
  const value = c.pct !== null ? c.pct : hasFive ? c.fiveHourPct! : null
  if (value === null) return [{ t: `${c.label} not read`, d: true }]
  const rAt = c.pct !== null ? c.resetsAt : (c.fiveHourResetsAt ?? null)
  const r = withReset && rAt !== null ? resetIn(rAt, now) : ''
  return [
    { t: `${c.label} ${Math.round(value)}%${hasFive ? ' (5h)' : ''}${isLimitOld(c, now) ? ' (old)' : ''}`, c: value >= 90 ? C.you : C.cost },
    ...(r ? [{ t: ` · resets ${r}`, d: true }] : []),
  ]
}
const limitLine = (s: State): Line => {
  const clis = limitClisOf(s)
  if (!clis.length) return [{ t: 'weekly limit not read', d: true }]
  return [
    { t: 'weekly: ', d: true },
    ...clis.flatMap((c, i) => (i ? [{ t: ', ', d: true }, ...cliSegs(c, s.now)] : cliSegs(c, s.now, clis.length === 1))),
  ]
}
const limitLines = (s: State, w: number): Line[] => {
  const clis = limitClisOf(s)
  if (!clis.length) return wrapParts(['weekly limit not read'], w, '', ' ', { d: true })
  if (clis.length <= 1) return wrapParts(plain(limitLine(s)).split(' · '), w, '', ' · ', { d: true })
  const parts = clis.map((c, i) => `${i === 0 ? 'weekly: ' : ''}${plain(cliSegs(c, s.now))}`)
  return wrapParts(parts, w, '', ', ', { d: true })
}
const limitMetersModel = (s: State, w: number): Line[] => {
  const clis = limitClisOf(s)
  if (!clis.length) return [fitWidth([{ t: 'Weekly: not read', d: true }], w)]
  const rows: Line[] = [[{ t: 'Weekly', d: true }]]
  for (const c of clis) {
    const hasWeek = c.pct !== null
    const hasFive = !hasWeek && c.fiveHourPct !== null && c.fiveHourPct !== undefined
    const right: Line = hasWeek
      ? [...gauge(c.pct!), { t: ` ${Math.round(c.pct!)}%`, c: Math.round(c.pct!) >= 90 ? C.you : C.cost }]
      : hasFive
        ? [...gauge(c.fiveHourPct!), { t: ` ${Math.round(c.fiveHourPct!)}% (5h)`, c: Math.round(c.fiveHourPct!) >= 90 ? C.you : C.cost }]
        : [{ t: 'not read', d: true }]
    if (cols(c.label) + cols(plain(right)) + 4 <= w) rows.push(spread([{ t: `  ${c.label}` }], right, w))
    else rows.push(...wrapParts([c.label], w, '  ', ' ', {}), spread([], right, w))
    if (!hasWeek && !hasFive) {
      if (c.error) rows.push(...wrapParts([c.error], w, '    '))
      continue
    }
    const rAt = hasWeek ? c.resetsAt : (c.fiveHourResetsAt ?? null)
    const r = rAt !== null ? resetIn(rAt, s.now) : ''
    if (isLimitOld(c, s.now)) {
      const age = c.readAt !== null ? `old reading ${since(c.readAt, s.now)} ago` : 'old reading'
      rows.push(...wrapParts([age, c.error, r ? `resets ${r}` : ''].filter((x): x is string => Boolean(x)), w, '    '))
    } else if (r) {
      rows.push(...wrapParts([`resets ${r}`], w, '    '))
    }
  }
  return rows
}
export const headerModel = (s: State, snap: Snap, w: number): Line[] => {
  const limit = limitLine(s), counts = `${snap.belt.length} on belt · ${queuedText(snap)}`, fu = followParts(snap)
  const limitWrapped = (): Line[] => (cols(plain(limit)) <= w ? [limit] : limitLines(s, w))
  // A board is only drawn from a snapshot the host just gave: the host named here answered. The day's dollars stay where
  // the host and they do not both fit beside /pulse and a loop that is not picking (spread() drops a right part that
  // is too wide): alone, then in the short form (`$4.10+`) with the host and alone. When not even that fits beside them,
  // the day's dollars go on a line of their own under them, so a paused loop is never cut. With the short form, the
  // day's known dollars and gap go whole on a line of their own under it (gapRow), as in the pane.
  const host: Seg[] = [{ t: '  ' }, { t: '●', c: C.ok }, { t: ` ${s.host}` }]
  const left: Line = [{ t: PULSE, c: C.head, b: true }, ...loopSegs(snap)]
  const beside = fitting([[todaySeg(snap, false, s.limit), ...host], [todaySeg(snap, false, s.limit)], [todaySeg(snap, true, s.limit), ...host], [todaySeg(snap, true, s.limit)]], w, left)
  const fits = cols(plain(beside)) + 3 <= w && cols(plain(left)) + cols(plain(beside)) + 2 <= w
  const day = fits ? beside : fitting([[todaySeg(snap, false, s.limit)], [todaySeg(snap, true, s.limit)]], w)
  const dc = dayCostOf(snap, s.limit)
  const dayGap = dc.usd !== null && dc.leftOut > 0 && !plain(day).startsWith(`today ${dayDollars(snap, false, s.limit)}`)
    ? [gapRow(dc.usd, dc.leftOut, dc.estimate, w, w)] : []
  return [
    spread(left, fits ? day : null, w),
    ...(fits ? [] : [spread([], day, w)]),
    ...dayGap,
    // The follow-ups figures after the counts where the limit stays whole beside them; else on lines of their own
    // under the head, wrapped between whole figures.
    ...((fu.length && cols(plain(limit)) + cols(`${counts} · ${fu.join(' · ')}`) + 2 > w)
      ? (cols(plain(limit)) + cols(counts) + 2 > w
        ? [...limitWrapped(), ...wrapParts([counts, ...fu], w, '')]
        : [spread(limit, [{ t: counts, d: true }], w), ...wrapParts(fu, w, '')])
      : cols(plain(limit)) + cols([counts, ...fu].join(' · ')) + 2 > w
        ? [...limitWrapped(), ...wrapParts([counts, ...fu], w, '')]
        : [spread(limit, [{ t: [counts, ...fu].join(' · '), d: true }], w)]),
  ]
}

// One card of NEEDS YOU or FOREMAN HAS IT: its mark, name and age (right), and what it waits on (what). Short: one line,
// the name kept to under half of it so what it waits on shows; when the Foreman's note does not fit on it, the name
// and age on a line, the note wrapped under it, then the step it stopped in. Full: that whole, on its own line, then the card's details.
// The step it stopped in and how long that step ran: the card is off the belt, so it is said here.
const needLines = (n: Need, w: number, short: boolean, mark: Seg, right: Seg[], what: string): Line[] => {
  const name: Seg = { t: nameOf(n), c: C.name, b: true }
  const stopped = stoppedOf(n.track)
  // Short, with the Foreman's note: the note before the step, as the line is cut at its end and the note (a question
  // to the owner, or what the Foreman does) is what the line is read for.
  const step: Seg[] = stopped ? [{ t: ` · ${stopped}`, c: C.bad }] : [], said: Seg[] = [{ t: ` · ${what}` }]
  if (short) {
    const one = spread([mark, { t: ' ' }, ...fitWidth([name], Math.max(8, Math.floor(w * 0.45))), ...(n.foreman ? [...said, ...step] : [...step, ...said])], right.length ? right : null, w)
    // A note the line cuts (a 32-column dock): the name and age on the line, then the note whole, wrapped at its
    // spaces under it, then the step: what the Foreman does, or that the card waits for an answer, is never cut.
    if (!n.foreman || plain(one).includes(` · ${what}`)) return [one]
    return [item(mark, name, [], right, w), ...wrapParts(what.split(' '), w, '    ', ' ', {}), ...(stopped ? [fitWidth([{ t: `    ${stopped}`, c: C.bad }], w)] : [])]
  }
  return [
    item(mark, name, [], right, w),
    [{ t: `    ${what}` }],
    ...(stopped ? [[{ t: `    ${stopped}`, c: C.bad }] as Line] : []),
    // Its six steps, as on the belt; then one line a finished review, and the judge on the latest.
    ...(n.track ? trackLines(n.track, w, '   ') : []),
    ...n.reviews.map((r): Line => fitWidth([{ t: `    ${reviewText(r)}`, c: r.verdict === 'GO' ? C.ok : C.you }], w)),
    ...judgeLine(n.reviews, w, '    '),
    ...keptLine(n.track, w, '    '),
    ...metricsLines(n.metrics, w),
  ]
}
// One card of NEEDS YOU, as NEEDS YOU and the Needs you tab's card Button draw it.
export const needLinesOf = (s: State, n: Need, w: number, short: boolean): Line[] => {
  const age = since(n.since, s.now)
  return needLines(n, w, short, n.yes ? { t: '◆', c: C.you } : { t: '✗', c: C.bad }, age ? [{ t: age, c: n.yes ? C.you : C.bad }] : [], whatOf(n))
}
export const needsModel = (s: State, snap: Snap, w: number, short: boolean): Line[] => snap.needs.length ? [
  head('NEEDS YOU', snap.needs.length, C.you),
  ...snap.needs.flatMap((n): Line[] => needLinesOf(s, n, w, short)),
] : [[{ t: 'NEEDS YOU', c: C.head, b: true }, { t: '  nothing', d: true }]]

// FOREMAN HAS IT: the blocked cards the Foreman works on, each with its note and the note's age in place of the block
// reason, and the same details as in NEEDS YOU, apart from it: they wait for the Foreman, not for the owner. No lines
// when there is none.
export const foremanHasModel = (s: State, snap: Snap, w: number, short: boolean): Line[] => {
  const mine = snap.foremanHas ?? []
  return mine.length ? [
    head('FOREMAN HAS IT', mine.length),
    ...mine.flatMap((n): Line[] => {
      const age = since(n.foreman?.since ?? null, s.now)
      return needLines(n, w, short, { t: '●', c: C.work }, age ? [{ t: age, c: C.work }] : [], `Foreman: ${n.foreman?.note ?? ''}`)
    }),
  ] : []
}

// A card's reference on its row (titled): `repo#12 `, or its name.
const refText = (c: Ref) => (c.issue ? `${c.repo}#${c.issue} ` : c.name ? `${named(c)} ` : '')
// The first of the right parts given, widest first, that leaves a card's row (titled) its lead and reference whole
// beside it; the last when none does. fitting() counts no left part, and spread() cuts the left to make room for the
// right: at 40 columns, `GO r1  $4.10 + 1 step not priced` left 6 columns for the time, check mark and issue.
const fittingBeside = (c: Ref, lead: Seg[], rights: Seg[][], w: number): Seg[] =>
  rights.find(fitsBeside(cols(plain(lead)) + cols(refText(c)), w)) ?? (rights.at(-1) as Seg[])
// Whether a right part fits beside a row's left part of keep columns, two spaces between them, in w columns.
const fitsBeside = (keep: number, w: number) => (r: Seg[]) => keep + cols(plain(r)) + 2 <= w
// A card's issue and short title in bold with what it came from ("↳ #12"), the figures on the right whole: the
// title is what gives way.
const titled = (c: Ref & { parent: number | null }, lead: Seg[], right: Seg[], w: number, bold = true): Line => {
  const ref: Seg = { t: refText(c), c: C.name, b: bold }
  const parent: Seg[] = c.parent ? [{ t: ` ↳ #${c.parent}`, d: true }] : []
  const fixed = cols(plain(lead)) + cols(ref.t) + cols(plain(parent)) + (right.length ? cols(plain(right)) + 2 : 0)
  const title = fitWidth([{ t: kindOf(c)?.title || shortTitle(c.title) || (c.issue ? '' : 'a branch with no issue'), c: C.name, b: bold }], Math.max(6, w - fixed))
  return spread([...lead, ref, ...title, ...parent], right.length ? right : null, w)
}
// A card's cost so far: its dollars, "no reading yet" before any token is read ("cost shown when the step ends" when the
// running session's route reports no usage until then), with a step not priced the known dollars and the gap (cost()).
const costOf = (b: Belt): Seg => (!b.reading ? { t: b.atEnd ? 'cost shown when the step ends' : 'no reading yet', d: true } : cost(b))
// The finished reviews on one line: one round as its verdict and counts, several each as R1, R2, ...
const verdicts = (rs: Review[]): Seg[][] => rs.map(r => {
  const f = findingsOf(r, ' ')
  return [{ t: rs.length > 1 ? `R${r.round} ` : '', d: true }, { t: r.verdict || 'no verdict', c: r.verdict === 'GO' ? C.ok : C.you }, ...(f ? [{ t: ` ${f}`, c: C.you }] : [])]
})

// Older snapshots name the holder of the landing turn at Land or in the queue for the next batch.
// Show its ID in the tables (idOf: `#1590`, `fu #1590`, `red 19e3b6e`). Use waitsOn when it names that card
// id; the live text streams in between snapshots, so waitsOn can still name the card that had the turn before: then
// the belt's card of that id (belt), else the card id alone (idOf: `card 8`). null for any other
// live text. The ID comes first and the kind of wait next (`lands` or `next`): WORKER ACTIVITY cuts the text before
// the clock on the right, and at 40 columns a row of a part (`#1593 of #1600`) leaves about 11 columns of it.
const turnWait = (b: Belt, belt: Belt[]): { id: string, kind: string, text: string } | null => {
  const m = /^(?:waiting for card (\S+) to land first\b|queued for the next batch: card (\S+) has the landing turn\b)/.exec(b.live?.action ?? '')
  if (!m) return null
  const held = (m[1] ?? m[2]) as string
  const who: Card = b.waitsOn?.card === held ? b.waitsOn : belt.find(x => x.card === held && x.repo === b.repo) ?? { repo: b.repo, card: held, issue: 0, title: '' }
  const id = idOf(who), kind = m[1] ? 'lands' : 'next'
  return { id, kind, text: m[1] ? `${id} ${kind} first (landing turn)` : `${id} ${kind} batch (has the landing turn)` }
}
// The running step's live fields: `    now Running tests · 3 turns · last output 4s ago`. None when it streams nothing.
// The Test step runs no model, so in place of its turns it shows how far the tests are: the file that runs now and its
// time on it, `file 2 of 3: conveyor/tests/b.test.sh, 4m, 2 failed` (#433: the cases of the files that ended are no
// total), else `142 of 205 tests · 2 failed`, else `3 of 6 test files` (and ` · 15 more files than selected` when more ran), else nothing.
// belt: the snapshot's cards on the belt, where a card waiting for the landing turn finds the card that has it (turnWait).
const liveLine = (b: Belt, belt: Belt[], now: number, w: number): Line[] => {
  const l = worker.current(b)
  if (!l || (!l.action && l.turns === null && l.lastOutputAt === null)) return []
  const ago = l.lastOutputAt === null ? '' : fmtStep((now - l.lastOutputAt) / 1000)
  const t = b.track, tests = t?.tests, files = t?.files
  const progress = t?.at !== 3 ? (l.turns === null ? '' : count(l.turns, 'turn'))
    : files?.now && files.of !== null ? `file ${Math.min(files.run + 1, files.of)} of ${files.of}: ${files.now.file}${files.now.at === null ? '' : `, ${fmtStep(Math.max(0, (now - files.now.at) / 1000))}`}${tests?.failed ? `, ${tests.failed} failed` : ''}`
    : tests ? `${tests.done} of ${tests.of} tests${tests.failed ? ` · ${tests.failed} failed` : ''}`
    : files ? `${files.run}${files.of === null ? '' : ` of ${files.of}`} test files${files.over ? ` · ${count(files.over, 'more file')} than selected` : ''}` : ''
  // The Test step's list: the changed tests (how many files) or the whole suite.
  const list = t?.at !== 3 || !t.list ? '' : t.list.mode === 'changed' ? `changed: ${count(t.list.files, 'file')}` : 'whole suite'
  const parts = [l.action ? `now ${turnWait(b, belt)?.text || worker.words(l.action)}` : '', list, progress, ago ? `last output ${ago} ago` : ''].filter(Boolean)
  return [fitWidth([{ t: `    ${parts.join(' · ')}`, d: true }], w)]
}

// The step line, one line a card: `Review · step 2 of 6 · round 1`, the step's name once and where the card is in its
// steps (6, or 5 when its project skips Test: loop testSkip, stepShown, as BUILD MATRIX), then two spaces and a 10-cell
// bar of the steps done (gauge, as WORKER ACTIVITY draws its bar). The steps done are those the track (statesOf, as
// BUILD MATRIX) marks done or skipped, never every step before the current one: a Test before the first Review leaves
// Review and Fix to come. All in the warning colour when the step has run 10 minutes or more by stepAt (the card
// record's time, never a proof's start). While the step runs (state now, no Test preparation or waitsOn) the text is the label of a
// Progress with no value (a spinner before it); a card that waits for your decision, for another card, or whose Push
// failed shows it as plain text. The text is cut to the width first; the bar shows only whole, and only while the step's
// name still fits beside it. On Desktop (desk, onDesktop) the line is one Progress with a value: label the step's name,
// valueText `step 2 of 6 · round 1`, and no text bar. None for a step the card does not name.
const SLOW_STEP_MS = 10 * 60_000
// The columns the terminal's spinner and its gap add to a Progress label, past the run's leading space.
const SPIN_COLS = 2
const stepBars = (b: Belt, snap: Snap, now: number, w: number): Line[] => {
  const at = b.track && b.track.at !== null ? b.track.at : STEP_AT[b.step]
  if (at === undefined || !STEP_NAMES[at]) return []
  // A card of the open project has no repo: its loop is snap.own's, as BUILD MATRIX groups it (matrixModel).
  const shown = stepShown(snap.loops.find(l => l.repo === (b.repo || (snap.own ?? '')))?.testSkip === true)
  const states = statesOf(b)
  const max = STEP_NAMES.filter(shown).length
  const done = states.filter(shown).filter(st => st === 'done' || st === 'skipped').length
  const valueText = `step ${Math.min(done + 1, max)} of ${max}${b.review ? ` · round ${b.review}` : ''}`
  const c = b.stepAt !== null && now - b.stepAt >= SLOW_STEP_MS ? C.you : undefined
  const step = b.track?.steps[at]
  const label = b.step === 'github' ? 'GitHub' : b.step === 'lint' || b.step === 'fit' ? worker.step(b, STEP_NAMES[at]) : STEP_NAMES[at] + (step?.ready && b.track ? stepNote(step, b.track) : '')
  const runs = states[at] === 'now' && !(at === 3 && step?.ready) && !b.waitsOn
  const text = ` ${label} · ${valueText}`, room = w - (runs ? SPIN_COLS : 0)
  const bar: Seg[] = [{ t: '  ' }, ...gauge(max ? (100 * done) / max : 0)].map(x => ({ ...x, ...(c ? { c } : {}), desk: null }))
  const withBar = room - cols(plain(bar)) >= cols(` ${label}…`)
  // The text is cut on its own: fitWidth on the whole line would copy the Progress onto its `…`, and draw it twice.
  const lead = plain(fitWidth([{ t: text }], withBar ? room - cols(plain(bar)) : room))
  const desk = { label, value: done, max, valueText }
  return [[{ t: lead, c, ...(runs ? { p: { label: lead.slice(1) } } : {}), desk }, ...(withBar ? bar : [])]]
}
// ON THE BELT: four lines a card and a blank line between cards. 1: the issue and its short title
// in bold, then when it was picked up, its overall time so far and its cost, right-aligned. 2: the step line
// (stepBars), which the pane draws as a spinner and a bar. 3: the six steps as one track. 4: the round ("round 1 of
// 3"), each finished round's verdict with its counts, and the measured time in the step it is in. No time is
// estimated. In /pulse, a latest review the judge ran on adds its counts on a dim line. While a step streams, its live
// fields follow on a dim line of their own.
// A belt card's title line: the issue and its short title in bold, then when it was picked up, its overall time so far
// and its cost, right-aligned. Where the cost in full does not fit beside the issue, it is `$4.10+`, its known dollars
// and gap on a line under it. ON THE BELT's in /pulse and in the pane.
const beltTitle = (s: State, b: Belt, w: number): Line[] => {
  const all = overallOf(b, s.now)
  const times: Seg[] = [...(b.start !== null ? [{ t: `${whenOf(b.start, s.now)} · `, d: true }] : []), ...(all !== null ? [{ t: `${fmtSec(all)} · `, d: true }] : [])]
  const right = fittingBeside(b, [{ t: ' ' }], [[...times, costOf(b)], ...(b.reading ? [[...times, cost(b, true)], [cost(b, true)]] : [])], w)
  return [titled(b, [{ t: ' ' }], right, w), ...(right.at(-1)?.t === costOf(b).t ? [] : gapLine(b, 3, w))]
}
// ON THE BELT's head of a project, the right side of its section(): `bookstore · 1/7 slots` (slotsOf(), its waiting
// parts where they fit), then `1 landing not counted` for its cards in Push when its loop gives a cap (not for
// those parked on a decision, Loop parked), then the follow-up cards among its cards (Loop followups): `bookstore · 6/8 slots · 1 follow-up`. section() (spread) cuts
// `ON THE BELT` to make room for its right side and drops one too wide whole, so none of it is lost: where it does
// not fit beside `ON THE BELT`, the project and its slots stay on the right, each later count (waiting parts, landing,
// follow-ups, in that order) that still fits beside them stays there too, and the rest go on dim lines under the head;
// where the project and its slots do not fit, the head is `ON THE BELT` alone and all of them go on the dim lines
// (wrapParts).
const BELT_HEAD = 'ON THE BELT'
const projectHead = (l: Loop, w: number): Line[] => {
  const room = w - cols(BELT_HEAD) - 2
  const lands = l.landing - (l.parked ?? 0)
  const more = [...waitPartsOf(l), ...(l.cap !== null && lands ? [`${lands} landing not counted`] : []), ...(l.followups ? [count(l.followups, 'follow-up')] : [])]
  let head = `${l.repo} · ${slotsOf(l, false)}`
  if (cols(head) > room) return [section(BELT_HEAD, '', w), ...wrapParts([l.repo, slotsOf(l, false), ...more], w, '  ')]
  const under: string[] = []
  for (const p of more) { if (cols(`${head} · ${p}`) <= room) head = `${head} · ${p}`; else under.push(p) }
  return [section(BELT_HEAD, head, w), ...wrapParts(under, w, '  ')]
}
// ON THE BELT, drawn as BUILD MATRIX is (matrixModel): a section() head for each project with cards on the belt, own
// project first and a blank line between two, that project's cards under it (cards()); then a dim line for each idle
// project. With no card on the belt, the first project's head and `the belt is empty`.
const beltSections = (snap: Snap, w: number, cards: (list: Belt[]) => Line[]): Line[] => {
  const { full, idle } = projectGroups(snap)
  return [
    ...(full.length ? full.flatMap((g, i) => [...(i ? [[] as Line] : []), ...projectHead(g.l, w), ...cards(g.cards)])
      : [...(idle[0] ? projectHead(idle[0].l, w) : [section(BELT_HEAD, '', w)]), empty('the belt is empty')]),
    ...(full.length ? idle : idle.slice(1)).map(g => idleLine(g.l, w)),
  ]
}
// The pane's On the belt tab (paneParts belt): GITHUB ACTIONS when active, then ON THE BELT with each card's title line,
// step line (spinner and bar in stepBars), and inline GitHub progress/failure/URL lines when present. The track, rounds
// and live fields are BUILD MATRIX's and WORKER ACTIVITY's, in the Board tab.
const paneBelt = (s: State, snap: Snap, w: number): Line[] => {
  const gh = githubActionsModel(s, snap, w)
  return [
    ...(gh.length ? [...gh, []] : []),
    ...beltSections(snap, w, list => list.flatMap(b => [...beltTitle(s, b, w), ...stepBars(b, snap, s.now, w), ...cardGithubLines(b, w, ' ')])),
  ]
}
export const beltModel = (s: State, snap: Snap, w: number, short: boolean, frame: number): Line[] =>
  beltSections(snap, w, list => list.flatMap((b, i): Line[] => {
    const t = b.track
    const rv = t?.steps[1]
    // The review round in progress, or the one just reviewed while it is fixed; past the reviews, none.
    const round = t && t.at !== null && t.at <= 2 && rv && rv.of !== null ? (t.at === 1 ? rv.n : b.reviews.length) : null
    const parts: Seg[][] = [...(round ? [[{ t: `round ${round} of ${rv!.of}`, d: true }] as Seg[]] : []), ...verdicts(b.reviews)]
    const doing = doingText(t, t?.since ?? b.stepAt, s.now)
    const tail: Seg[] = doing ? [{ t: doing, c: t?.steps[5].state === 'failed' && t.at === 5 ? C.bad : C.work }] : []
    // The verdicts give way from the oldest, never in the middle of one.
    let shown = parts
    const width = (p: Seg[][]) => cols(plain(p.flat())) + Math.max(0, p.length - 1) * 3 + 1 + (tail.length ? cols(plain(tail)) + 3 : 0)
    while (shown.length > 1 && width(shown) > w) shown = shown.slice(1)
    const joined: Seg[] = [{ t: ' ' }, ...(shown !== parts ? [{ t: '… · ', d: true }] : []), ...shown.flatMap((p, k) => (k ? [{ t: ' · ', d: true }, ...p] : p))]
    const third: Line = shown.length ? spread(joined, tail.length ? tail : null, w) : [{ t: ' ' }, ...tail]
    return [
      ...(i ? [[] as Line] : []),
      ...beltTitle(s, b, w),
      ...stepBars(b, snap, s.now, w),
      ...cardGithubLines(b, w, ' '),
      ...(t ? trackLines(t, w) :[[{ t: ` ${workMark(frame)} ${stepOf(b)}`, c: C.work }] as Line]),
      ...(t || b.reviews.length ? [third] : []),
      ...(short ? [] : judgeLine(b.reviews, w, '   ')),
      ...(short ? [] : keptLine(t, w, '   ')),
      // A failed Push says why: the push's error, or that GitHub kept the issue open; cut at the width.
      ...(t && t.at === 5 && t.steps[5].state === 'failed' && t.reason ? [fitWidth([{ t: `   ✗ ${t.reason}`, c: C.bad }], w)] : []),
      ...liveLine(b, snap.belt, s.now, w),
    ]
  }))

// An issue waited on, with why it does not move when the snapshot says: `#967 (held)`.
const waitRef = (x: Waiting, n: number) => `#${n}${x.states[n] ? ` (${x.states[n]})` : ''}`
// Every issue the waiting ones wait on, once each (a project's own), lowest first, with its state; the last ends in no comma.
// With waiting issues in more than one project each ref names its project (`own` for the open project, whose repo is ''),
// as two projects can wait on a #80 each.
const waitedOn = (ws: Waiting[], own: string) => {
  const seen = new Map<string, [number, string]>()
  const named = new Set(ws.map(x => x.repo)).size > 1
  for (const x of ws) for (const n of x.waitsFor) if (!seen.has(`${x.repo}#${n}`) || x.states[n]) seen.set(`${x.repo}#${n}`, [n, `${named ? x.repo || own : ''}${waitRef(x, n)}`])
  return [...seen.values()].sort((a, b) => a[0] - b[0]).map(([, r], i, l) => (i < l.length - 1 ? `${r},` : r))
}

// The open issues whose card landed while push is off and that wait for the push: done, not open work, on any day
// (LANDED TODAY lists only today's). One line, wrapped at its issues: `landed, not pushed: #12 · #15`.
const unpushedLines = (snap: Snap, w: number, lead: string): Line[] => {
  const l = snap.unpushed ?? []
  return l.length ? wrapParts(['landed, not pushed:', ...l.map((x, i) => `${x.repo}#${x.issue}${i < l.length - 1 ? ' ·' : ''}`)], w, lead, ' ', { d: true }) : []
}

// A part of a wrapped line cut into pieces of at most `room` columns, at its spaces, so wrapParts never cuts it: a
// word wider than the line (a log path) is broken between whole characters (graphemes), so an emoji and its
// variation selector stay on one line.
const GRAPHEMES = new Intl.Segmenter(undefined, { granularity: 'grapheme' })
const pieces = (t: string, room: number): string[] => {
  if (room < 1 || cols(t) <= room) return [t]
  const out: string[] = []
  let cur = ''
  for (const word of t.split(' ')) {
    const next = cur ? `${cur} ${word}` : word
    if (cols(next) <= room) { cur = next; continue }
    if (cols(word) <= room) { out.push(cur); cur = word; continue }
    // A word wider than the line goes on from where the line is.
    if (cur && cols(cur) < room) cur += ' '
    else if (cur) { out.push(cur); cur = '' }
    for (const { segment: ch } of GRAPHEMES.segment(word)) { if (cur && cols(cur + ch) > room) { out.push(cur); cur = '' } cur += ch }
  }
  return cur ? [...out, cur] : out
}
// A note (a fetch that failed, a record not read, the pane's first wait) wrapped at its spaces to the pane's width
// (a word wider than the pane broken between whole characters, by pieces), never cut:
// the terminal wraps a line wider than a dock, and a cut note loses its reason.
export const noteLines = (t: string, w: number, style: Omit<Seg, 't'> = { c: C.you }): Line[] => pieces(t, w).map(p => fitWidth([{ ...style, t: p }], w))
// The pane's body line (its keyed Box, one a line) at the top of a window scrolled `offset` screen rows down, at w
// columns: each line takes one screen row (the pane cuts or wraps a line to its width before it draws it). An offset
// past the last line gives the last line; no lines give 0.
export const rowAt = (ls: Line[], offset: number) => Math.max(0, Math.min(Math.floor(offset), ls.length - 1))
// A note in the pane. A rebuilding note (rebuildingNote) is a Progress with no value labelled with its whole text
// while the snapshot says its project's loop builds (it runs, and its building count, loop.json's now while the
// snapshot is behind, less its waiting count is above 0: building counts every card that holds a slot, a card that
// waits for its CLI seat or for another card too, and such a card does no work): the terminal draws a spinner, Desktop
// its running mark. With no build, no loop of that project, or no counts yet (the loop.json of a loop that has just
// started: a card from before the restart can still build), it is the plain note in the warning colour (noteLines).
const paneNote = (snap: Snap, n: string, w: number): Line[] => {
  const repo = REBUILDING.exec(n)?.[1]
  const l = repo === undefined ? undefined : snap.loops.find(x => x.repo === repo)
  const builds = !!l && l.loop === true && ((l.behind ? l.now ?? l.building : l.building) ?? 0) - (l.waiting ?? 0) > 0
  return builds ? [[{ t: n, p: { label: n } }]] : noteLines(n, w)
}

// What the pick held back, a count a rule, wrapped at its counts, never cut: at 40 columns four rules are wider than
// the pane, and a cut line drops the last count. `held back: 1 follow-ups · 1 P0 · 1 P1 · 1 P2`. A count whose rule
// is wider than the line (a long label name) goes on over lines, at its spaces, and a word in it wider than the line
// is broken between whole characters (pieces).
// The count of the waiting cards with no GitHub issue, which the queue's rows do not hold.
const cardLines = (snap: Snap, w: number, lead: string): Line[] =>
  snap.cards ? wrapParts(['cards with no GitHub issue:', `${snap.cards} waiting`], w, lead, ' ') : []
const heldLines = (snap: Snap, w: number, lead: string): Line[] =>
  snap.held.length ? wrapParts(['held back:', ...snap.held.flatMap(([label, n], i, l) => pieces(`${n} ${label}${i < l.length - 1 ? ' ·' : ''}`, w - cols(lead) - 2))], w, lead, ' ') : []

// Each project's push, so a slow push is told from a stuck one. In progress: what runs (its stage, PUSH_STAGE, as
// pushing() in conveyor/lib/push.sh writes it; none is the hook's), since when, on which commit, its process and the time it
// has taken, then the run of the search for the landing that broke a file (its number and commit, a bar of the runs done,
// its file and time), then the newest line of its output; stale, with its log, when its process is gone and it did not end.
// Else the last push that ended, for an hour, or while landed commits still wait for a push and it did not work:
// pushed, or failed with the failed check and its log, or started no push; and main still ahead of the remote after
// it. Each part wraps to a line of its own rather than be cut: a part wider than the line goes on more lines, at its
// spaces, and a word wider than the line (a log path) is broken.
const LAST_PUSH_MS = 3_600_000
const PUSH_STAGE: Record<string, string> = { worktree: 'Getting the worktree ready', choosing: 'Choosing the test files',
  checking: 'Checking which test files can be skipped',
  retry: 'Checking failures', search: 'Finding the cause',
  tests: 'tests before the push running', ready: 'getting the push ready (worktree, dependencies, test slot)',
  hook: 'pre-push hook running', push: 'push running with no pre-push hook', ended: 'git push ended, finishing the push', pushed: 'pushed, waiting for GitHub' }
const ghToneColor = (tone: string): string | undefined =>
  tone === 'bad' ? C.bad : tone === 'warn' ? C.you : tone === 'ok' ? C.ok : tone === 'info' ? C.work : undefined

const githubUrlLines = (rawUrl: unknown, w: number, lead: string): Line[] => {
  const url = remoteCiApi.httpsUrl(rawUrl)
  if (!url) return []
  const room = Math.max(1, w - cols(lead))
  if (cols(url) <= room) return [[{ t: lead, d: true }, { t: url, u: url, d: true }]]
  return pieces(url, room).map(p => fitWidth([{ t: `${lead}${p}`, d: true }], w))
}

const gaugeLines = (done: number, of: number, label: string, w: number, lead: string): Line[] => {
  const bar = gauge(of > 0 ? (100 * done) / of : 0)
  if (cols(lead) + 10 + 1 + cols(label) <= w) return [[{ t: lead }, ...bar, { t: ` ${label}`, d: true }]]
  const room = Math.max(1, w - cols(lead))
  return [[{ t: lead }, ...bar], ...pieces(label, room).map(p => fitWidth([{ t: `${lead}${p}`, d: true }], w))]
}

const cardGithubLines = (b: Belt, w: number, lead: string): Line[] => {
  if (b.step !== 'github' && !b.githubFix) return []
  const indent = `${lead} `
  const room = Math.max(1, w - cols(indent))
  const inline = ghRuns.cardInline(b, b.live)
  const prog = ghRuns.cardProgressOf(b, b.live)
  const said = inline ? [inline.before, inline.after].filter(Boolean).join(' · ') : ''
  const style = b.githubFix ? { c: C.you } : { d: true }
  const url = inline?.url || (b.live?.github as { url?: unknown } | undefined)?.url || (b.githubFix as { url?: unknown } | undefined)?.url
  return [
    ...(prog ? gaugeLines(prog.done, prog.of, prog.longCount, w, indent) : []),
    ...(said ? pieces(said, room).map(p => fitWidth([{ ...style, t: `${indent}${p}` }], w)) : []),
    ...githubUrlLines(url, w, indent),
  ]
}

// GITHUB ACTIONS band below NEEDS YOU (auto-hidden when idle), using native Seg, 10-cell gauge(), and pieces() wrapping.
export const githubActionsModel = (s: State, snap: Snap, w: number): Line[] => {
  const items = githubRunsOf(snap, s.now)
  if (!items.length) return []
  const summary = ghRuns.bandSummary(items)
  const headLines = summary && cols('GITHUB ACTIONS') + 2 + cols(summary) <= w
    ? [section('GITHUB ACTIONS', summary, w)]
    : [section('GITHUB ACTIONS', '', w), ...(summary ? wrapParts(summary.split(' · '), w, '  ', ' · ') : [])]
  const multi = snap.loops.length > 1
  const rows = items.flatMap((item): Line[] => {
    const tag = ghRuns.tagOf(item)
    const title = ghRuns.titleOf(item)
    const startMs = item.startedAt ? Date.parse(item.startedAt) : NaN
    const endMs = item.endedAt ? Date.parse(item.endedAt) : NaN
    const clock = Number.isFinite(startMs) && !Number.isFinite(endMs)
      ? fmtStep((s.now - startMs) / 1000)
      : Number.isFinite(startMs) && Number.isFinite(endMs)
        ? fmtStep(Math.max(0, (endMs - startMs) / 1000))
        : Number.isFinite(endMs) ? `${fmtStep((s.now - endMs) / 1000)} ago` : ''
    const leadSegs: Seg[] = [
      { t: `[${tag.label}]`, c: ghToneColor(tag.tone), b: true },
      ...(multi && item.repo ? [{ t: ` ${item.repo}`, d: true }] : []),
    ]
    const metaParts = [title, item.sha || '', clock].filter(Boolean)
    const metaText = metaParts.join(' · ')
    const tagText = `[${tag.label}]`
    const leadLines: Line[] = cols(plain(leadSegs)) <= w
      ? [fitWidth(leadSegs, w)]
      : [
          ...noteLines(tagText, w, { c: ghToneColor(tag.tone), b: true }),
          ...(multi && item.repo ? noteLines(item.repo, Math.max(1, w - 2), { d: true }).map(l => [{ t: '  ', d: true }, ...l]) : []),
        ]
    const headRow: Line[] = metaText && cols(plain(leadSegs)) + 1 + cols(metaText) <= w
      ? [fitWidth([...leadSegs, { t: ` ${title}` }, ...(item.sha ? [{ t: ` · ${item.sha}`, d: true }] : []), ...(clock ? [{ t: ` · ${clock}`, d: true }] : [])], w)]
      : [...leadLines, ...(metaParts.length ? wrapParts(metaParts.flatMap(p => pieces(p, Math.max(1, w - 2))), w, '  ') : [])]
    const prog = ghRuns.progressOf(item)
    const detail = ghRuns.detailOf(item, { markdown: false })
    return [
      ...headRow,
      ...(prog?.bar ? gaugeLines(prog.bar.done, prog.bar.of, prog.bar.label, w, '  ') : []),
      ...(prog?.chips.length ? flowSegs([{ t: '  ', d: true }], prog.chips.map(ch => ({ t: ch.label, c: ghToneColor(ch.tone) })), w) : []),
      ...(detail ? pieces(detail, Math.max(1, w - 2)).map(p => fitWidth([{ t: `  ${p}`, d: true }], w)) : []),
      ...(item.url ? githubUrlLines(item.url, w, '  ') : []),
    ]
  })
  return [...headLines, ...rows]
}

const remoteCiLines = (snap: Snap, loop: Loop | undefined, repo: string, w: number, lead: string): Line[] => {
  if (!loop?.remoteCi) return []
  const ci = ghRuns.pushInline(loop.remoteCi, id => githubCardOf(snap)(id, repo), loop.repoUrl)
  const view = ghRuns.pushDisplay(ci, { markdown: false })
  if (!ci || !view) return []
  const of = snap.loops.length > 1 && repo ? `${repo}: ` : ''
  const room = Math.max(1, w - cols(lead) - 2)
  const wrap = (parts: string[], c?: string, d = false) => wrapParts(parts.flatMap(t => pieces(t, room)), w, lead, ' · ', { ...(c ? { c } : {}), ...(d ? { d } : {}) })
  const head = `${ci.state === 'red' ? '✗ ' : ci.state === 'green' ? '✓ ' : ''}${of}Remote checks · ${view.chipLabel}`
  const repairs = ci.repair.flatMap(r => {
    const rColor = ghToneColor(r.tone)
    return wrap([`${of}Repair · ${r.chip} · ${r.text}`], rColor, r.tone === 'quiet')
  })
  return [
    ...wrap([head, view.summary], ghToneColor(view.chipTone)),
    ...githubUrlLines(view.linkUrl, w, `${lead}  `),
    ...repairs,
  ]
}

const pushLines = (s: State, snap: Snap, w: number, lead: string): Line[] => {
  const own = snap.own ?? ''
  const recOf = (repo: string) => repo || own
  const pushByRepo = new Map((snap.pushes ?? []).map(p => [recOf(p.repo), p]))
  const repos: string[] = []
  for (const p of snap.pushes ?? []) {
    const r = recOf(p.repo)
    if (!repos.includes(r)) repos.push(r)
  }
  for (const l of snap.loops) {
    const r = recOf(l.repo)
    if (!repos.includes(r)) repos.push(r)
  }
  return repos.flatMap((repo): Line[] => {
    const p = pushByRepo.get(repo)
    const loop = snap.loops.find(l => recOf(l.repo) === repo)
    const of = snap.loops.length > 1 && repo ? `${repo}: ` : ''
    const room = w - cols(lead) - 2
    const wrap = (parts: string[], c: string) => wrapParts(parts.flatMap(t => pieces(t, room)), w, lead, ' · ', { c })
    const log = (f: string) => (f ? [`Log: ${f}`] : [])
    const lines: Line[] = []
    if (p?.unknown) {
      lines.push(...wrap([of + p.unknown], C.bad))
    } else if (p?.running) {
      const r = p.running
      const on = r.sha ? ` on ${r.sha.slice(0, 12)}` : '', pid = r.pid === null ? '' : `pid ${r.pid}`
      if (r.stale) lines.push(...wrap([`✗ ${of}push${on} is stale: its process${pid ? ` (${pid})` : ''} is gone and the push did not end`, ...log(r.log)], C.bad))
      else {
        const sec = r.since !== null ? (s.now - r.since) / 1000 : r.sec, q = r.search
        lines.push(
          ...wrap([`${of}push${on}: ${(Object.prototype.hasOwnProperty.call(PUSH_STAGE, r.stage) ? PUSH_STAGE[r.stage] : '') || PUSH_STAGE.hook}${r.since !== null ? ` since ${clockOf(r.since)}` : ''}`,
            ...(pid ? [pid] : []), ...(sec !== null ? [fmtStep(sec)] : [])], C.work),
          // The search's run, as the Board shows it (pushProgress, .claude/dashboard/parts/units-data.js): the time above is the whole search's.
          ...(q ? [
            ...wrapParts(`Looking for the landing that broke ${q.files} ${q.files === 1 ? 'file' : 'files'}: run ${q.run} of at most ${q.of}, at ${q.commit.slice(0, 9)}`.split(' '), w, `${lead}  `, ' '),
            [{ t: `${lead}  ` }, ...gauge((100 * (q.run - 1)) / q.of)],
            ...wrapParts(['Now:', ...pieces(q.file, room - 2), ...(q.at !== null ? [`· ${fmtStep((s.now - q.at) / 1000)}`] : [])], w, `${lead}  `, ' '),
          ] : []),
          ...(r.line ? [fitWidth([{ t: `${lead}  ${r.line}`, d: true }], w)] : []),
        )
      }
    } else if (p?.last && p.last.at !== null && !(s.now - p.last.at >= LAST_PUSH_MS && (p.last.ok || !p.unpushed))) {
      const l = p.last
      const who = l.by === 'now' ? 'Push now' : l.by === 'anyway' ? 'Push anyway' : l.by === 'full' ? 'Push landed' : 'Push'
      const ahead = l.ahead ? [`main is still ${l.ahead} ${l.ahead === 1 ? 'commit' : 'commits'} ahead of the remote`] : []
      if (!l.started) lines.push(...wrap([`✗ ${of}${who} started no push${l.why ? `: ${l.why}` : ''}`, ...ahead], C.bad))
      else {
        const at = l.sha ? ` ${l.sha.slice(0, 12)}` : ''
        if (l.stopped) lines.push(...wrap([`${of}${who} of${at} stopped by ${l.stopped.by}: ${l.stopped.why}`, ...log(l.log), ...ahead], C.you))
        else if (!l.ok) lines.push(...wrap([`✗ ${of}${who} of${at} failed${l.check ? `: ${l.check} failed` : ''}`, ...log(l.log), ...ahead], C.bad))
        else lines.push(...wrap([`✓ ${of}${who} of${at} passed ${since(l.at, s.now)} ago`, ...ahead], ahead.length && !p.batch ? C.you : C.ok))
      }
    }
    lines.push(...remoteCiLines(snap, loop, repo, w, lead))
    return lines
  })
}

// QUEUE: the next five, numbered, the title cut to fit and the priority right-aligned; then the
// held-back line.
const NEXT = 5
// The next five issues the engine picks, numbered, the title cut to fit and the priority right-aligned. The one the
// machine holds back says why, with the figure that held it: wrapped at its words, as the figure is last. One the
// release limit keeps off the belt says `waits for release <version>` under it.
// The follow-up and retried flags sit beside the priority when the title keeps 6 columns of room; else they go under the row.
// queue: the issues to draw, in the order drawn (QUEUE: the whole order; PICK ORDER: the ready ones first).
const prioSeg = (p: string): Seg => ({ t: p || 'P3', c: p === 'P0' || p === 'P1' ? C.you : undefined, d: !(p === 'P0' || p === 'P1') })
const readyRows = (queue: Queued[], w: number): Line[] => queue.slice(0, NEXT).flatMap((q, i): Line[] => {
  const prio = prioSeg(q.priority)
  const flags = [...(q.followup ? ['follow-up'] : []), ...(q.retried ? ['retried'] : [])].join(' · ')
  const beside = !flags || cols(` ${i + 1} `) + cols(`${q.repo}#${q.issue} `) + (q.parent ? cols(` ↳ #${q.parent}`) : 0) + 6 + 2 + cols(`${prio.t} · ${flags}`) <= w
  return [titled(q, [{ t: ` ${i + 1} `, d: true }], beside && flags ? [prio, { t: ` · ${flags}`, d: true }] : [prio], w, false),
    ...(flags && !beside ? [[{ t: `    ${flags}`, d: true }] as Line] : []),
    ...(q.room ? wrapParts(q.room.split(' '), w, '    ', ' ') : []),
    ...(q.release ? wrapParts(`waits for release ${q.release}`.split(' '), w, '    ', ' ') : [])]
})
export const queueModel = (snap: Snap, w: number): Line[] => {
  const next = (snap.queue ?? []).slice(0, NEXT)
  const all = snap.queue?.length ?? 0, more = all > NEXT || snap.queueMore
  return [
    [{ t: 'QUEUE', c: C.head, b: true }, ...(next.length ? [{ t: more ? `  next ${next.length} of ${all}${snap.queueMore ? '+' : ''}` : `  ${next.length}`, d: true }] : [])],
    // A queue whose only issues wait on others is not empty: no issue can be picked, and it names what they wait on.
    // It speaks of GitHub issues alone: the snapshot does not list every card with no GitHub issue that pick can take (a
    // card blocked for the first time, which testpick() in lib/testaction.sh retries, has a card record).
    ...(snap.queue === null ? [empty('not read: GitHub did not list the issues')] : next.length ? []
      : snap.waits.length ? wrapParts(['no issue can be picked: waiting for', ...waitedOn(snap.waits, snap.own ?? '')], w, '  ', ' ', { d: true })
      : [empty(snap.cards ? 'no issue is queued' : 'the queue is empty')]),
    ...readyRows(snap.queue ?? [], w),
    // The issues that wait on another: not in the pick order, each with what it waits for.
    // A label too long to sit beside the title (with room for 6 columns of it) goes under it, wrapped at its words:
    // beside it, spread would drop the label whole.
    ...snap.waits.slice(0, NEXT).flatMap((x): Line[] => {
      const refs = x.waitsFor.map((n, i, l) => `${waitRef(x, n)}${i < l.length - 1 ? ',' : ''}`), label = `Waits for ${refs.join(' ')}`
      return cols(` · ${x.repo}#${x.issue} `) + 6 + 2 + cols(label) <= w
        ? [titled({ ...x, parent: null }, [{ t: ' · ', d: true }], [{ t: label, d: true }], w, false)]
        : [titled({ ...x, parent: null }, [{ t: ' · ', d: true }], [], w, false), ...wrapParts(['Waits for', ...refs], w, '    ', ' ')]
    }),
    ...(snap.waits.length > NEXT ? [empty(`and ${snap.waits.length - NEXT} more waiting`)] : []),
    ...cardLines(snap, w, ' '),
    ...followRows(snap, w, ' '),
    ...heldLines(snap, w, ' '),
    ...unpushedLines(snap, w, ' '),
  ]
}
// Of the cards with no GitHub issue, the follow-up cards (followupsOf()): how many are to build next and held, then
// the next five to build, numbered in pick order, each the finding's words only (no level tag, no place), cut to fit,
// with its level right-aligned; then how many more. None without a follow-up card to build next or held. lead: as
// cardLines()'s, ' ' in /pulse and '' in the pane.
const followRows = (snap: Snap, w: number, lead: string): Line[] => {
  const f = snap.followups
  if (!f || !(f.next.length + f.held)) return []
  const more = f.next.length - NEXT
  return [
    ...wrapParts(['· follow-up cards:', `${f.next.length} to build next`, `· ${f.held} held`], w, lead, ' '),
    ...f.next.slice(0, NEXT).map((x, i) => spread([{ t: `${lead}  ${i + 1} `, d: true }, { t: findingParts(x.title).words, c: C.name }], prioSeg(x.priority), w)),
    // Wrapped at its words: in a narrow dock the line is wider than the pane (` +10 more follow-up cards` is 25 columns).
    ...(more > 0 ? wrapParts(`+${more} more follow-up ${more === 1 ? 'card' : 'cards'}`.split(' '), w, `${lead} `, ' ') : []),
  ]
}

// Shown only when an issue waits: the loop never picks these, and only your deploy (and your removing the label) clears them.
export const deployModel = (s: State, snap: Snap, w: number): Line[] => [
  head('BUILT, WAITING FOR YOUR PROD DEPLOY', snap.deploy.length),
  ...snap.deploy.map((d): Line => {
    // A deploy can wait for weeks: whole days once it has waited one.
    const days = d.since ? Math.floor((s.now - d.since) / 86_400_000) : 0
    const age = days >= 1 ? `${days}d` : since(d.since, s.now)
    return item({ t: '·', d: true }, { t: nameOf(d) }, [], age ? [{ t: `waiting ${age}`, d: true }] : [], w)
  }),
]

// LANDED TODAY: the count of every card landed today and the day's cost in the heading; per card the time it landed, a check
// mark, the issue and short title, the last verdict and its round, and the cost ("pushing" in place of it while the
// push runs, what it waits for while no step runs: "Landed, waiting for Push landed" with push off); beneath, when it was picked up and its overall time to the landing, and the follow-ups it filed.
// What a closed landed row says in place of its verdict: a split's umbrella with parts to land was split, not built
// (as the Board's `Split, not built` chip); any other closed card was already fixed.
const closedLabel = (l: Landed) => l.notBuilt ? 'split, not built' : 'already fixed'
// A landed card's verdict run, the one the /pulse text view and the pane's LANDED TODAY rows both draw: the closed
// label for a closed card; the last review's verdict (`no verdict` when it has none) in the success colour for GO and
// the warning colour otherwise, and its round (`GO r2`); none for a card with no review round.
const landedVerdict = (l: Landed): Seg[] => {
  const last = l.rounds.at(-1)
  return l.closed ? [{ t: closedLabel(l), d: true }]
    : last ? [{ t: last.verdict || 'no verdict', c: last.verdict === 'GO' ? C.ok : C.you }, { t: ` r${last.round}`, d: true }] : []
}
// The right side of a LANDED TODAY row, the one the /pulse text view (landedModel) and the pane (landedTable) both
// draw: the verdict run (run) and the cost, or what shows in its place (state), where both fit beside the row's lead
// (keep: the columns of its time, check mark and reference), so the title gives way first; else the cost alone, the
// verdict left out, where it fits beside the lead; else, with under, nothing (the pane puts it on the line under the
// row). Else the text view gives the short cost alone (spread() cuts the left part for it), and no text in place of
// the cost: the 31-column `Landed, waiting for Push landed` alone left a 40-column row 7 columns and cut its
// reference. A row with no run has only the cost. In the pane a closed card's label is never left out: with no room it
// goes under the row with the cost.
const landedRight = (l: Landed, run: Seg[], state: Seg | null, keep: number, w: number, under = false): Seg[] => {
  const label: Seg[] = [...run, { t: '  ' }]
  const both: Seg[][] = run.length ? [[...label, state ?? cost(l)], ...(state ? [] : [[...label, cost(l, true)]])] : []
  const bare: Seg[][] = l.closed && under ? [] : state ? [[state]] : [[cost(l)], [cost(l, true)]]
  const fits = fitsBeside(keep, w)
  return both.find(fits) ?? bare.find(fits) ?? (under || state ? [] : bare.at(-1) ?? [])
}
// `+<n> more` for the landings of the day's count (landedCount) that the rows shown leave out: LANDED TODAY's in /pulse
// and the pane's Landed tab; none when every landing is shown.
const moreLanded = (snap: Snap, shown: Landed[]): Line[] =>
  (snap.landedCount > landings(shown) ? [empty(`+${snap.landedCount - landings(shown)} more`)] : [])
export const landedModel = (s: State, snap: Snap, w: number, short: boolean): Line[] => {
  const shown = short ? snap.landed.slice(0, NEXT) : snap.landed
  // The day's cost is today's priced steps (the head's figure), not the lifetime cost of the cards that landed today;
  // its gap in the short form (`$4.10+`) where the whole text does not fit (the head gives it whole).
  const heading = (short: boolean): Line => [{ t: 'LANDED TODAY', c: C.head, b: true },
    ...(snap.landed.length ? [{ t: `  ${snap.landedCount} · `, d: true }, { t: dayDollars(snap, short, s.limit) ?? 'cost partial', c: C.cost }] : [])]
  const pad = '         '
  return [
    cols(plain(heading(false))) <= w ? heading(false) : heading(true),
    ...(snap.landed.length ? [] : [empty('nothing landed today')]),
    ...shown.flatMap((l): Line[] => {
      // With no review round, the count of its reviews (a snapshot that gives no rounds).
      const run = landedVerdict(l)
      const verdict: Seg[] = run.length ? run : [{ t: count(l.reviews, 'review'), d: true }]
      const state: Seg | null = l.push === 'now' ? { t: 'pushing', c: C.you } : l.issueOpen ? { t: 'issue open', c: C.you } : l.waits ? { t: l.waits, c: C.you }
        : l.push === 'failed' || l.pushed === false ? { t: 'not pushed', c: C.you } : null
      const lead: Seg[] = [{ t: ` ${l.at ? clockOf(l.at) : 'time?'} `, d: true }, { t: '✓ ', c: C.ok }]
      // Its cost where it fits in full beside the issue, else `$4.10+` with its known dollars and gap under the row;
      // when a push or wait status takes the cost's place on the row, its cost goes under the row too.
      const right = landedRight(l, verdict, state, cols(plain(lead)) + cols(refText(l)), w)
      const gap = state ? dollarsLine(l, pad.length, w) : right.at(-1)?.t === cost(l).t ? [] : gapLine(l, pad.length, w)
      const all = overallOf(l, s.now)
      // Its follow-ups: those its review filed, then those the owner's FILE answers filed; a card id has no #.
      const ups = [...l.followups, ...l.asked].map(n => typeof n === 'number' ? `#${n}` : n)
      const upHead = `↳ ${count(ups.length, 'follow-up')}:`, upText = `${upHead} ${ups.join(' ')}`
      // A list too wide for one line gets lines of its own, indented less where a card id needs it, so no id is
      // broken across lines (one wider than the whole line still is).
      const upFits = !ups.length || cols(`${pad}  ${upText}`) <= w
      const upLead = ' '.repeat(Math.max(0, Math.min(pad.length, w - 2 - Math.max(...ups.map(cols)))))
      const before = [...(l.start !== null ? [`started ${whenOf(l.start, s.now)}`] : []), ...(all !== null ? [`${fmtSec(all)} overall`] : []),
        ...(ups.length && upFits ? [upText] : [])]
      const judge = !short && judgeText(l.rounds) ? [judgeText(l.rounds)] : []
      const under = upFits ? [...before, ...judge] : before
      return [titled(l, lead, right, w, false), ...gap, ...(under.length ? wrapParts(under, w, pad) : []),
        ...(upFits ? [] : [...wrapParts([upHead, ...ups], w, upLead, ' '), ...(judge.length ? wrapParts(judge, w, pad) : [])])]
    }),
    ...moreLanded(snap, shown),
  ]
}

// A lane with no worktree on this machine is not drawn: a project that set up no lanes has nothing to say about them.
export const lanesModel = (s: State): Line[] => [
  ...(s.fast.state === 'none' ? [] : [[{ t: 'FAST LANE', c: C.head, b: true }, { t: `      ${fastText(s)}` }] as Line]),
  ...(s.research.state === 'none' ? [] : [[{ t: 'RESEARCH LANE', c: C.head, b: true }, { t: `  ${researchText(s)}` }] as Line]),
]

// The findings the judge declined today, by this machine's day.
const declinedTodayText =(s: State, snap: Snap): string => {
  const day = new Date(s.now).toDateString()
  const n = snap.judgeDeclined.filter(t => new Date(t).toDateString() === day).length
  return `judge declined ${n ? count(n, 'finding') : 'no findings'} today`
}

// A whole-suite run (a release's suite, the full test): while it runs, a line with its kind, short commit and time running, and, when there are counts to show, a second
// line with the cases done and failures so far (none while a box is before its tests, or after them until the record has the suite's result; the second line holds a rerun's progress while a release reruns failed cases); while a release's coverage map is made after its suite, its result, that step and its counts; once it ended, one line with its result (a box whose suite ran: its counts under it) for SUITE_SHOWN_MS, then nothing.
export const SUITE_SHOWN_MS = 10 * 60 * 1000
// A suite on another machine gives minutes and seconds, as the box's steps are short, and names the machine after the commit.
const BOX_STEP: Record<string, string> = { start: 'starting the box', setup: 'setting up', checkout: 'checking out', results: 'bringing back results' }
const mSec = (s: number) => { const n = Math.max(0, Math.floor(s)); return `${Math.floor(n / 60)}m ${n % 60}s` }
// The suite ended (passed or failed) and its run makes the coverage map (coverage: "running", lib/relcov.sh): its
// result, else '' (the record's suiteResult, as its state is refused once the map ends when its status could not be
// posted; a record without it, its state), as the Board's Release panel reads it (panels/release.js).
const mappingOf = (x: Suite): string => {
  const said = x.suiteResult === 'passed' || x.suiteResult === 'failed' ? x.suiteResult : x.state
  return x.coverage === 'running' && (said === 'passed' || said === 'failed') ? said : ''
}
// <first> then each part after " · ", wrapped at the width and never cut, each part in its own style: a wrapped line
// starts with two spaces, and a part wider than such a line is broken at its spaces. A <first> of two spaces alone is
// the lead of a line that has no part yet.
const flowSegs = (first: Seg[], parts: Seg[], w: number): Line[] => {
  const out: Line[] = []
  let cur = first
  const wide = (l: Seg[]) => cols(l.map(x => x.t).join(''))
  const add = (p: Seg, join: string) => {
    const bare = cur.length === 1 && cur[0]?.t === '  '
    const next = bare ? [...cur, p] : [...cur, { t: join, d: true }, p]
    if (!bare && wide(next) > w) { out.push(cur); cur = [{ t: '  ', d: true }, p] } else cur = next
  }
  for (const p of parts) {
    if (cols(`  ${p.t}`) <= w) add(p, ' · ')
    else p.t.split(' ').forEach((t, i) => add({ ...p, t }, i ? ' ' : ' · '))
  }
  out.push(cur)
  return out.map(l => fitWidth(l, w))
}
// The suite's cases done (when the record has them) and its failures, as one part each.
const countsOf = (x: Suite): Seg[] => [...(x.done === null ? [] : [{ t: `${count(x.done, 'case')} done`, d: true }]), { t: count(x.failed ?? 0, 'failure'), c: C.bad }]
export const suitesModel = (s: State, snap: Snap, w: number): Line[] => (snap.suites ?? [])
  .filter(x => x.ended === null || mappingOf(x) || s.now - x.ended < SUITE_SHOWN_MS)
  .flatMap((x): Line[] => {
    const m = x.machine
    const what = `${x.repo ? `${x.repo} ` : ''}${x.kind === 'release' ? `release ${x.version}` : x.kind}${x.sha ? ` · ${x.sha.slice(0, 7)}` : ''}${m ? ` · on ${m.name}` : ''}`
    // While the coverage map is made, the suite's result and the step under way, not "running" or an end; its counts
    // and failures under it, whatever step a box is at (map, results or done: the record keeps the suite's counts).
    // Both wrap at the pane's width: a long machine name leaves no room for them on one line.
    const mapping = mappingOf(x)
    if (mapping) {
      return [...flowSegs([{ t: what, c: C.work, b: true }], [{ t: mapping, d: true }, { t: 'making the coverage map', d: true }], w),
        ...flowSegs([{ t: '  ', d: true }], countsOf(x), w)]
    }
    // A box's steps before and after its tests have no counts to show: the record holds 0 until the tests run. Once the
    // record has the suite's result (suiteResult, set with its counts, or kept by release from the run it took over), the
    // counts are the suite's, whatever step the box is at: hostfinish() writes step done before the run's end.
    const ran = x.suiteResult === 'passed' || x.suiteResult === 'failed'
    const counting = !m || x.ended !== null || m.step === 'run' || ran
    const failed = counting && (x.failed || (m && x.ended === null && x.done !== null)) ? [{ t: ` · ${count(x.failed ?? 0, 'failure')}`, c: C.bad }] : []
    const run = x.since === null ? '' : ` ${(m ? mSec : fmtSec)((s.now - x.since) / 1000)}`
    // While a release's failed cases run again, the pass under way and its own progress, not the first pass's counts.
    // The progress goes on a second line: one line is over 80 columns and the pane would cut off its failures and time.
    const r = x.rerun
    if (x.ended === null && r) {
      const progress = [...(r.done === null ? [] : [{ t: `${count(r.done, 'file')} done`, d: true }]), ...(r.failed ? [{ t: `${r.failed} failed`, c: C.bad }] : []),
        ...(r.at === null ? [] : [{ t: `moved ${fmtSec((s.now - r.at) / 1000)} ago`, d: true }])]
      // The pass is the line's end: when the line is wider than the pane it goes on a line of its own, and on a pane too
      // narrow even for that, split before the pass, never cut. The progress wraps at the width between its parts.
      const pass = `pass ${r.pass}${r.of === null ? '' : ` of ${r.of}`}`
      const again = `failed cases again: ${pass}`
      return [...(cols(`${what} · ${again}`) <= w ? [[{ t: what, c: C.work, b: true }, { t: ` · ${again}`, d: true }] as Line]
        : [[{ t: what, c: C.work, b: true }] as Line, ...(cols(`  ${again}`) <= w ? [again] : ['failed cases again:', pass]).map((p): Line => [{ t: `  ${p}`, d: true }])]),
        ...(progress.length ? flowSegs([{ t: '  ', d: true }], progress, w) : [])]
    }
    if (x.ended === null) {
      // A box that is not yet running the tests says its step, not "running".
      const step = m && BOX_STEP[m.step] ? `${BOX_STEP[m.step]}${run}` : `running${run}`
      // The counts go on a second line, as for the rerun: with a machine's name the one line is over 80 columns and the pane would cut them off.
      // Like the rerun's progress, they wrap at the pane's width between whole counts (flowSegs), never cut.
      const counts: Seg[] = [...(x.done === null || !counting ? [] : [{ t: `${count(x.done, 'case')} done`, d: true }]), ...failed.map(f => ({ ...f, t: f.t.slice(3) }))]
      return [[{ t: what, c: C.work, b: true }, { t: ` · ${step}`, d: true }],
        ...(counts.length ? flowSegs([{ t: '  ', d: true }], counts, w) : [])]
    }
    const good = x.state === 'passed' || x.state === 'released'
    const took = m && x.since !== null ? ` ${mSec((x.ended - x.since) / 1000)}` : ''
    const ago = m ? `${Math.max(1, Math.floor((s.now - x.ended) / 60000))} min` : fmtSec((s.now - x.ended) / 1000)
    // A box whose suite ran (the record has its suiteResult and counts) keeps its cases done and failures after the
    // coverage map, at the steps that follow (results, done), on a line under the end, wrapped at the pane's width.
    const kept = !!m && ran && x.done !== null
    return [[{ t: what, c: good ? C.ok : C.bad, b: true }, { t: ` · ${x.state || 'ended'}${took}${m ? ' · ' : ' '}${ago} ago`, d: true }, ...(kept ? [] : failed),
      ...(m?.given ? [{ t: ' · box given back', d: true }] : [])], ...(kept ? flowSegs([{ t: '  ', d: true }], countsOf(x), w) : [])]
  })

// The METRICS lines: two blocks a project with the snapshot's rates, the 24 hours then the 7 days, in the host file's
// order; with more than one project, its name follows METRICS. A rate is per running hour (a clock hour in which a step
// ran or a card landed); a window with none says `no running hours`. A sparkline has one block character a bucket, a
// space for an idle one, and is never cut: where it does not fit beside its figure it goes on a line of its own. A
// dollar figure has `~` with an estimate and `+` with steps left out; as on the Board, the dollars get no change on the
// period before when either period has one of those. Under the rates, the Board's parts (boardParts). The projection
// line is in the 24-hour block only, wraps whole
// figures, and leaves out the weekly limit when the limit file gives no projection or its reset has passed. Only in
// /pulse: the pane has none.
const BLOCK_CHARS = '▁▂▃▄▅▆▇█'
const sparkOf = (v: (number | null)[]): string => {
  const have = v.filter((x): x is number => x !== null), lo = Math.min(...have), hi = Math.max(...have)
  return v.map(x => (x === null ? ' ' : BLOCK_CHARS[hi === lo ? 3 : Math.round(((x - lo) / (hi - lo)) * 7)])).join('')
}
const sharePct = (v: number | null) => (v === null ? '–' : `${Math.round(v * 1000) / 10}%`)
// The change on the period before, as a whole percent: green where it is better, the needs-you colour where it is worse,
// no colour with no better (cost/h). None when either figure is missing or the one before is 0.
const changeSegs = (now: number | null, was: number | null, better: 'up' | 'down' | null): Seg[] => {
  if (now === null || was === null || was === 0) return []
  const p = Math.round(((now - was) / was) * 100), up = p > 0
  if (p === 0) return [{ t: '  ' }, { t: '= 0%', d: true }]
  return [{ t: '  ' }, { t: `${up ? '▲' : '▼'} ${Math.abs(p)}%`, ...(better ? { c: up === (better === 'up') ? C.ok : C.you } : { d: true }) }]
}
const rateLines = (label: string, fig: string, cost: boolean, change: Seg[], spark: string, w: number): Line[] => {
  const left: Line = [{ t: `  ${padR(label, 8)}  ` }, { t: padL(fig, 6), b: true, ...(cost ? { c: C.cost } : {}) }, ...change]
  const whole: Line = [...left, { t: '   ' }, { t: spark, d: true }]
  return cols(plain(whole)) <= w ? [whole] : [fitWidth(left, w), [{ t: '    ' }, { t: spark, d: true }]]
}
// A window's dollars with its own `~` and `+` (priceText), '–' when not measured.
const winUsd = (x: { leftOut: number; estimate: number }) => (v: number | null) => (v === null ? '–' : priceText(v, x.leftOut, x.estimate > 0, true))
const rate2 = (v: number | null) => (v === null ? '–' : v.toFixed(2))
// The Board's parts under the rates, each a line led by its name (parts/metrics-rates.js): the previous period (the
// window's figures, as the lines above give them, for the period before it), cost by step (every step, `–` for a share
// in a window with no dollars), time in each step (median / 90th percentile; `none` for both in a window with no landed
// card), by model (each model's steps in brackets) and by project (every project of the host file, `–` for one with no
// rates).
const boardParts = (x: RateWin, tag: '24h' | '7d', all: { repo: string; r: Rates | null }[], w: number): Line[] => {
  const dim = (t: string): Seg => ({ t, d: true }), line = (label: string, parts: string[]) => flowSegs([dim('  ')], [{ t: label }, ...parts.map(dim)], w)
  const p = x.prev, pm =winUsd(p ?? { leftOut: 0, estimate: 0 }), cyc = (v: number | null | undefined) => (v === null || v === undefined ? '–' : fmtStep(v))
  const prev = line('previous period', [`${rate2(p?.cardsPerHour ?? null)} cards/h`, `${pm(p?.usdPerHour ?? null)} cost/h`, `${pm(p?.perLandedUsd ?? null)} per card`,
    `${p?.runningHours ?? '–'} h running`, `${p?.landed ?? '–'} landed`, pm(p?.usd ?? null), `cycle ${cyc(p?.cycleSec)}`, `first review ${sharePct(p?.firstReviewPass ?? null)}`,
    `blocked ${sharePct(p?.blockRate ?? null)}`])
  // A step's dollars as the Board's Cost by step gives them: with no `~` or `+` of the window's.
  const plainUsd = (v: number | null) => (v === null ? '–' : usd(v))
  const steps = line('cost by step', x.byStep.map(b => `${b.name} ${plainUsd(b.usd)}, ${sharePct(b.share)}, ${plainUsd(b.per)} per card`))
  const times = !(x.landed > 0) ? line('time in each step', ['median none', '90th percentile none'])
    : x.stepSec.length ? line('time in each step (median / 90th percentile)', x.stepSec.map(t => `${t.name} ${fmtStep(t.p50)} / ${cyc(t.p90)}`)) : []
  const models = x.models.length ? line('by model, per landed card', x.models.map(m =>
    `${m.name}${m.steps.length ? ` (${m.steps.join(', ')})` : ''} ${priceText(m.usd, 0, m.estimate, true)}, ${m.tokens === null ? '–' : tokens(m.tokens)} tokens, ${sharePct(m.share)}`)) : []
  const projects = line('by project', all.map(({ repo, r }) => {
    const y = r ? r[tag === '24h' ? 'h24' : 'd7'] : null, ym = winUsd(y ?? { leftOut: 0, estimate: 0 })
    return `${repo} ${rate2(y?.cardsPerHour ?? null)} cards/h, ${ym(y?.usdPerHour ?? null)} cost/h, ${ym(y?.perLandedUsd ?? null)} per card`
  }))
  return [...prev, ...steps, ...times, ...models, ...projects]
}
const rateBlock = (s: State, r: Rates, all: { repo: string; r: Rates | null }[], name: string, tag: '24h' | '7d', w: number): Line[] => {
  const x = tag === '24h' ? r.h24 : r.d7, dim = (t: string): Seg => ({ t, d: true })
  const head = flowSegs([{ t: 'METRICS', c: C.head, b: true }, dim(`${name ? ` ${name}` : ''}  ${tag}`)],
    ['per running hour', `${x.runningHours} of ${x.hours} h running`, `vs previous ${tag === '24h' ? '24 hours' : '7 days'}`].map(dim), w)
  const money = winUsd(x)
  // A cost with a step left out is only part of the cost, and an estimate no exact one: no change is drawn from either.
  const exact = x.leftOut === 0 && x.estimate === 0 && x.prev?.exact === true, was = (v: number | null | undefined) => (exact ? v ?? null : null)
  const body: Line[] = [...(x.runningHours === 0 ? [[dim('  no running hours')]] : [
    ...rateLines('cards/h', rate2(x.cardsPerHour), false, changeSegs(x.cardsPerHour, x.prev?.cardsPerHour ?? null, 'up'), sparkOf(x.buckets.map(b => b.cards)), w),
    ...rateLines('cost/h', money(x.usdPerHour), true, changeSegs(x.usdPerHour, was(x.prev?.usdPerHour), null), sparkOf(x.buckets.map(b => b.usd)), w),
    ...rateLines('per card', money(x.perLandedUsd), true, changeSegs(x.perLandedUsd, was(x.prev?.perLandedUsd), 'down'), sparkOf(x.buckets.map(b => b.per)), w),
    ...flowSegs([dim('  ')], [`${x.landed} landed`, money(x.usd), `cycle ${x.cycleSec === null ? '–' : fmtStep(x.cycleSec)}`,
      `first review ${sharePct(x.firstReviewPass)}`, `blocked ${sharePct(x.blockRate)}`].map(dim), w),
  ]), ...boardParts(x, tag, all, w)]
  if (tag !== '24h') return [...head, ...body]
  const proj = [r.queueEmptyHours === null ? '' : r.queueEmptyHours === 0 ? 'queue empty now' : `queue empty in about ${fmtSec(r.queueEmptyHours * 3600)}`,
    r.dayUsdAtMidnight === null ? '' : `day spend about ${usd(r.dayUsdAtMidnight)}`,
    // A projection for a reset that has passed (a limit file the Board wrote before it) is no forecast: left out.
    s.limit?.projectedPct === undefined || s.limit.resetsAt === null || s.limit.resetsAt <= s.now ? '' : `weekly limit about ${Math.round(s.limit.projectedPct)}% at the reset`].filter(Boolean)
  const parts = proj.length ? proj : x.runningHours === 0 ? ['no running hours'] : []
  if (!parts.length) return [...head, ...body]
  // The first figure goes beside `projection` only when it fits whole; else `projection` has a line of its own and
  // the figures wrap under it, so no figure is cut.
  const lead = `  projection  ${parts[0]}`
  return [...head, ...body, ...(cols(lead) <= w ? flowSegs([{ t: '  projection  ' }, dim(parts[0] as string)], parts.slice(1).map(dim), w)
    : [[{ t: '  projection' }] as Line, ...flowSegs([dim('  ')], parts.map(dim), w)])]
}
// The host's projects: every record of the host file (snap.projects), its snapshot read or not; else those read.
const projectsOf = (snap: Snap): string[] => snap.projects ?? snap.loops.map(l => l.repo)
// More than one project on the host, a project whose snapshot was not read too: a project's figures then name it, and
// the head never puts them beside the Day spend of all of them.
const manyProjects = (snap: Snap): boolean => projectsOf(snap).length > 1
export const metricsModel = (s: State, snap: Snap, w: number): Line[] => {
  // A project whose snapshot was not read keeps its by project row, with `–` for its figures.
  const all = projectsOf(snap).map(repo => ({ repo, r: (snap.rates ?? []).find(r => r.repo === repo) ?? null }))
  return (snap.rates ?? []).flatMap(r => (['24h', '7d'] as const).flatMap(tag => [[], ...rateBlock(s, r, all, manyProjects(snap) ? r.repo : '', tag, w)]))
}

const noteLine = (s: State): Line => [{ t: s.note, c: C.you }]
const board = (s: State, snap: Snap, w: number, short: boolean, frame: number): Line[] => {
  const gh = githubActionsModel(s, snap, w)
  return [
    ...headerModel(s, snap, w),
    ...(short ? [] : [[{ t: declinedTodayText(s, snap), d: true }] as Line]),
    ...metricsModel(s, snap, w),
    ...foremanModel(s, w),
    ...engineModel(s, w),
    ...testMapModel(s, w),
    ...suitesModel(s, snap, w).map(l => (short ? fitWidth(l, w) : l)), [],
    ...needsModel(s, snap, w, short), [],
    ...(snap.foremanHas?.length ? [...foremanHasModel(s, snap, w, short), []] : []),
    ...(gh.length ? [...gh, []] : []),
    ...beltModel(s, snap, w, short, frame), ...pushLines(s, snap, w, ' '), [],
    ...queueModel(snap, w), [],
    ...(snap.deploy.length ? [...deployModel(s, snap, w), []] : []),
    ...landedModel(s, snap, w, short),
    ...(lanesModel(s).length ? [[], ...lanesModel(s).map(l => (short ? fitWidth(l, w) : l))] : []),
    ...(notesOf(s).length ? [[], ...notesOf(s).map((n): Line => [{ t: n, c: C.you }])] : []),
  ]
}

// `/pulse`: every section in full. A snapshot that cannot be read is one plain line, and the Foreman indicator: the
// Foreman's state is read from its folder, not from the snapshot.
// A record's kept snapshot over a minute old says its age, counted at the time the view is drawn.
export const ageNotes = (s: State): string[] =>
  (s.snap?.kept ?? []).filter(k => s.now - k.at > 60_000).map(k => {
    const why = k.why || (k.every != null && s.now - k.at < k.every * 1000
      ? 'The next refresh is not due yet.' : 'The next snapshot has not arrived.')
    const stale = s.now - k.at >= 300_000 ? 'Stale: ' : ''
    return `units: ${stale}the ${k.repo} snapshot is ${since(k.at, s.now)} old (read at ${clockOf(k.at)}). ${why}`
  })
const notesOf = (s: State): string[] => [...s.notes, ...ageNotes(s)]
export const tableText = (s: State, w: number): string => (s.snap ? board(s, s.snap, w, false, 0) : [noteLine(s), ...foremanModel(s, w), ...engineModel(s, w), ...testMapModel(s, w)]).map(plain).join('\n')

// The side pane, the Build matrix layout (#497): the head, the count band and the follow-ups figures, the Foreman's state, Machine details (one
// toggle line until it is opened), then BUILD MATRIX, WORKER ACTIVITY and PICK ORDER, each a table that scans, and
// LANDED TODAY, a row a card with its title (landedTable); ON THE BELT (each card's title and step line: paneBelt) is the On the belt tab's. A line that would wrap is cut at the width, except a closed landed card's label (`split, not
// built`, `already fixed`: closedLabel), which wraps at its spaces in the Board and Landed tabs alike, as a note (a fetch
// error, a record not read) does; a word in a note wider than the pane (a host file path) breaks between whole characters (pieces).
const padR = (t: string, n: number) => `${t}${' '.repeat(Math.max(0, n - cols(t)))}`
const padL = (t: string, n: number) => `${' '.repeat(Math.max(0, n - cols(t)))}${t}`
const rule = (w: number): Line => [{ t: '─'.repeat(w), d: true }]
const section = (title: string, right: string, w: number): Line => spread([{ t: title, c: C.head, b: true }], right ? { t: right, d: true } : null, w)
// A card's ID in a table: `#<issue>`; with no issue, short so no name pushes a column: its kind and parent (kindOf), any other `card` and the number its card id ends in (a card id ending in `-0` has no number: `card`). The matrix shows the card's work in the Title column.
const idOf = (c: Card) => {
  if (c.issue) return `#${c.issue}`
  const kind = kindOf(c)
  if (kind) return kind.id
  const n = /-([1-9]\d{0,6})$/.exec(c.card)?.[1]
  return n ? `card ${n}` : 'card'
}
// A card that is a part of a parent issue names it: `#636 of #647`.
const beltId = (b: Belt) => `${idOf(b)}${b.umbrella && (b.issue || !kindOf(b)) ? ` of #${b.umbrella}` : ''}`
// The pick order's counts, the parts of one parent issue counted as one entry: ready when any part is ready, else
// waiting when any part waits. An issue the release limit keeps off the belt (its release) is not ready: pick takes none.
const pickCounts = (snap: Snap): { ready: number; waiting: number } => {
  const key = (x: { repo: string; issue: number; umbrella: number | null }) => `${x.repo}#${groupOf(x)}`
  const ready = new Set((snap.queue ?? []).filter(q => !q.release).map(key))
  // snap.queue stops at ten: a parent whose ready part is further down the order (snap.order, which holds no issue that
  // waits for a release) is not waiting either. A part that waits for a release does not take its parent out of WAITING.
  const inOrder = new Set([...ready, ...(snap.order ?? []).map(key)])
  return { ready: ready.size, waiting: new Set(snap.waits.map(key).filter(k => !inOrder.has(k))).size }
}

// The step marks of the matrix, as its legend reads: a step the card did not reach, skipped (Fix after a GO) or still
// to come, is the dim `·`. The current step of a card that waits on another card (its waitsOn) is `‖` (WAIT_MARK).
// The step that runs is the belt mark of the frame (workMark: `◐ ◓ ◑ ◒`, which turns with `motion`; markOf).
const WAIT_MARK: Seg = { t: '‖', c: C.work }
const MARK: Record<Exclude<Step['state'], 'now'>, Seg> = { done: { t: '✓', c: C.ok }, failed: { t: '✗', c: C.you, b: true }, skipped: { t: '·', d: true }, todo: { t: '·', d: true } }
// A card with no track marks Build done once past it, Review done only when reviewed, Fix to come, and later steps not reached.
const STEP_AT: Record<string, number> = { build: 0, lint: 0, review: 1, fix: 2, fit: 3, tests: 3, github: 3, landing: 4, push: 5, issue: 5 }
const markOf = (b: Belt, frame: number) => (st: Step['state']): Seg => (st !== 'now' ? MARK[st] : b.waitsOn ? WAIT_MARK : { t: `${workMark(frame)}`, c: C.work, b: true })
const reviewed = (b: Belt) => (b.review !== null && b.review >= 1) || b.reviews.length >= 1
const statesOf = (b: Belt): Step['state'][] => {
  if (b.track) return b.track.steps.map(st => st.state)
  const at = STEP_AT[b.step], hasReview = reviewed(b)
  return STEP_NAMES.map((_, i) => {
    if (at === undefined || i > at) return 'todo'
    if (i === at) return 'now'
    return i === 2 || (i === 1 && !hasReview) ? 'todo' : 'done'
  })
}
// The steps a card of a project counts: all six, or no Test when its loop's testSkip is true. BUILD MATRIX's columns and
// the step bar's max (stepBars).
const stepShown = (testSkip: boolean) => (_: unknown, i: number) => !testSkip || STEP_NAMES[i] !== 'Test'
// The count is the head of ON THE BELT's (slotCount()): while the snapshot is behind, loop.json's now; when that is
// unknown, `?` while a loop process lives (it has not counted a turn yet), else health.building, then the belt's cards
// that take a slot (not those in Push): never 0 for a count nobody
// knows. When not behind, the larger of health.building and the belt's cards that take a slot. The
// loop's count of cards that wait follows, `· 2 waiting`, when it is above 0 and `wait` is on; with no count, none is shown.
// Then, with `wait` on, the count of its cards that wait for the landing pull request (prWait), `· 2 wait for PR #1962`,
// when it is above 0: they are off the belt, so not counted as building.
const slotsOf = (l: Loop, wait = true) => {
  const n = slotCount(l) ?? '?'
  return [l.cap !== null ? `${n}/${l.cap} slots` : `${n} building`, ...(wait ? waitPartsOf(l) : [])].join(' · ')
}
// slotsOf()'s waiting parts, each whole: `2 waiting`, `2 wait for PR #1962`, or none.
const waitPartsOf = (l: Loop) => [...(l.waiting ? [`${l.waiting} waiting`] : []), ...(l.prWait && l.landingPr ? [`${l.prWait} wait for PR #${l.landingPr}`] : [])]
// A text with its waiting part (text(true)) where it fits `room` columns whole, else the text with none (text(false)):
// the waiting part goes first, so a narrow pane shows the project, its slots and the legend as before it was added.
const withWait = (room: number, text: (wait: boolean) => string) => { const t = text(true); return cols(t) <= room ? t : text(false) }

// One project's matrix: ID, a column a step (headed by its first letter), Age, Cost and last the title, which takes
// the rest of the row's width at any pane width (#603). Age goes first when the row does not fit; the title is left
// out when fewer than 6 columns are left after Cost. A card with a step not priced has `$4.10+` in Cost, and its known
// dollars and the gap in full on a line under its row: in the shared column they widened every row, and a narrow pane
// cut the costs off. Where the row with its Cost column is wider than the pane even without Age, the column is left
// out and each card's dollars go on the line under its row in full (dollarsLine), so a cost is never cut. A project
// with the rule Skip the Test step on (its loop's testSkip true) has no Test column, though a card started while the
// rule was off keeps the control record it started with and can still run its tests, which this matrix then does not
// show; with the rule off or not given (an older engine) the column shows.
const matrixTable = (s: State, cards: Belt[], w: number, testSkip: boolean, frame: number): Line[] => {
  const rows = cards.map(b => {
    const all = overallOf(b, s.now)
    // A part's ID with its parent wider than ID_MAX (`#1373 of #1372`) leaves out the parent, as it would widen the ID column.
    const id = cols(beltId(b)) <= ID_MAX ? beltId(b) : idOf(b)
    return { b, id, age: all === null ? '–' : fmtSec(all), cost: !b.reading ? '–' : cardDollars(b, true) ?? 'partial' }
  })
  const idW = Math.max(2, ...rows.map(r => cols(r.id))), ageW = Math.max(3, ...rows.map(r => cols(r.age))), costW = Math.max(4, ...rows.map(r => cols(r.cost)))
  const shown = stepShown(testSkip)
  const steps = STEP_NAMES.filter(shown)
  const stepsW = steps.length * 2 - 1
  const costCol = idW + 2 + stepsW + 2 + costW <= w
  const noAge = idW + 2 + stepsW + (costCol ? 2 + costW : 0)
  const age = noAge + 2 + ageW <= w
  const fixed = noAge + (age ? 2 + ageW : 0)
  const titleW = w - fixed - 2 >= 6 ? w - fixed - 2 : 0
  const head = `${padR('ID', idW)}  ${steps.map(n => n[0]).join(' ')}${age ? `  ${padL('Age', ageW)}` : ''}${costCol ? `  ${padL('Cost', costW)}` : ''}${titleW ? '  Title' : ''}`
  // The card's own name (no project name: the heading has it) goes before its title.
  const text = (b: Belt) => kindOf(b)?.title || [b.issue ? '' : b.name, shortTitle(b.title)].filter(Boolean).join(' ') || (b.issue ? '' : 'a branch with no issue')
  const title = (b: Belt): Line => [{ t: '  ' }, ...fitWidth([{ t: text(b), c: C.name }], titleW)]
  return [
    fitWidth([{ t: head, d: true }], w),
    ...rows.flatMap((r): Line[] => [fitWidth([
      { t: padR(r.id, idW), c: C.name, b: true }, { t: '  ' },
      ...statesOf(r.b).filter(shown).flatMap((st, i) => [...(i ? [{ t: ' ' }] : []), markOf(r.b, frame)(st)]),
      ...(age ? [{ t: `  ${padL(r.age, ageW)}`, d: true }] : []),
      ...(costCol ? [{ t: '  ' }, { t: padL(r.cost, costW), c: C.cost }] : []),
      ...(titleW ? title(r.b) : []),
    ], w), ...(!r.b.reading ? [] : costCol ? gapLine(r.b, idW + 2, w) : dollarsLine(r.b, idW + 2, w))]),
    fitWidth([{ t: withWait(w, wait => `${workMark(frame)} running ${wait ? '‖ waiting ' : ''}· pending ✓ done ✗ failed`), d: true }], w),
  ]
}
// BUILD MATRIX: a matrix for each project with cards on the belt, its name and slots on the right; every other project
// one dim line. With no card on the belt, the first project's head and one dim line. A card that waits in the
// project's landing pull request is off the belt and has no row: the head counts it (slotsOf()). frame: the belt
// mark's turn, which the cell of each card's running step shows (markOf).
export const matrixModel = (s: State, snap: Snap, w: number, frame: number): Line[] => {
  const { full, idle } = projectGroups(snap)
  // section() (spread) drops a right side wider than w - 3 whole.
  const right = (l: Loop) => withWait(w - 3, wait => `${l.repo} · ${slotsOf(l, wait)}`)
  return [
    ...(full.length ? full.flatMap((g, i) => [...(i ? [[] as Line] : []), section('BUILD MATRIX', right(g.l), w), ...matrixTable(s, g.cards, w, g.l.testSkip === true, frame)])
      : [section('BUILD MATRIX', idle[0] ? right(idle[0].l) : '', w), empty('nothing on the belt')]),
    ...(full.length ? idle : idle.slice(1)).map(g => idleLine(g.l, w)),
  ]
}
// The projects, own project first, each with its cards on the belt (a card of the open project has no repo: it goes
// under snap.own's loop): full, those with a card; idle, the rest. BUILD MATRIX's and ON THE BELT's groups.
const projectGroups = (snap: Snap) => {
  const own = snap.own ?? ''
  const groups = [...snap.loops].sort((a, b) => Number(b.repo === own) - Number(a.repo === own))
    .map(l => ({ l, cards: snap.belt.filter(b => (b.repo || own) === l.repo) }))
  return { full: groups.filter(g => g.cards.length), idle: groups.filter(g => !g.cards.length) }
}
// An idle project in BUILD MATRIX and ON THE BELT: one dim line, `  bookstore 0/7 slots`.
const idleLine = (l: Loop, w: number): Line => fitWidth([{ t: withWait(w, wait => `  ${l.repo} ${slotsOf(l, wait)}`), d: true }], w)

// The same action and clock as Pulse, with test gauges and compact landing waits.
export const activityModel = (s: State, snap: Snap, w: number, frame: number): Line[] => [
  section('WORKER ACTIVITY', '', w),
  ...(snap.belt.length ? [] : [empty('nothing on the belt')]),
  ...snap.belt.flatMap((b): Line[] => {
    const live = worker.current(b)
    if (b.step === 'github' || b.githubFix) {
      const own = beltId(b)
      const prog = ghRuns.cardProgressOf(b, live)
      const inline = ghRuns.cardInline(b, live)
      const ghStart = b.step === 'github' && typeof live?.github?.startedAt === 'string' ? Date.parse(live.github.startedAt) : NaN
      const age = worker.clock(live?.actionAt ?? null, live?.lastOutputAt ?? null, s.now)
      const right = Number.isFinite(ghStart) ? fmtStep((s.now - ghStart) / 1000) : age.text
      const rightSeg: Seg | null = right ? { t: right, c: !Number.isFinite(ghStart) && age.warn ? C.you : undefined, d: Number.isFinite(ghStart) || !age.warn } : null
      const head: Line = [{ t: `${workMark(frame)} `, c: C.work }, { t: `${own}  `, c: C.name, b: true }, { t: b.step === 'github' ? 'GitHub' : worker.step(b, STEP_NAMES[b.track?.at ?? STEP_AT[b.step] ?? 0]) }]
      const wf = b.step === 'github' && typeof live?.github?.workflow === 'string' ? live.github.workflow : ''
      const fixText = b.githubFix ? ghRuns.fixSummary(b.githubFix) : ''
      const cmd = b.githubFix ? worker.description(b, live) : ''
      const extraText = b.step === 'github'
        ? (prog ? [wf, prog.count].filter(Boolean).join(' · ') : (inline?.before || 'Waiting on GitHub'))
        : [fixText, cmd && cmd !== 'Starting' ? cmd : ''].filter(Boolean).join(' · ')
      const url = inline?.url || (live?.github as { url?: unknown } | undefined)?.url || (b.githubFix as { url?: unknown } | undefined)?.url
      const singleSegs: Line = prog
        ? [...head, ...(wf ? [{ t: ` · ${wf}`, d: true }] : []), { t: ' ' }, ...gauge((100 * prog.done) / prog.of), { t: ` ${prog.count}` }]
        : [...head, ...(extraText ? [{ t: ` · ${extraText}`, ...(b.githubFix ? { c: C.you } : { d: true }) }] : [])]
      const fitsOne = cols(plain(singleSegs)) + (right ? cols(right) + 2 : 0) <= w
      if (fitsOne) return [spread(singleSegs, rightSeg, w), ...githubUrlLines(url, w, '  ')]
      return [
        spread(head, rightSeg, w),
        ...(prog ? gaugeLines(prog.done, prog.of, [wf, prog.count].filter(Boolean).join(' · '), w, '  ')
          : extraText ? pieces(extraText, Math.max(1, w - 2)).map(p => fitWidth([{ t: `  ${p}`, ...(b.githubFix ? { c: C.you } : { d: true }) }], w)) : []),
        ...githubUrlLines(url, w, '  '),
      ]
    }
    const wait = live && turnWait(b, snap.belt)
    const at = b.track?.at ?? STEP_AT[b.step]
    const step = worker.step(b, at === undefined ? b.step : STEP_NAMES[at])
    let what = wait?.text || [step, worker.description(b, live)].filter(Boolean).join(' · ')
    const tests = b.track?.at === 3 ? b.track.tests : null
    // No case counts: the test files run of all, when the track knows how many (more ran than were selected: full).
    const files = b.track?.at === 3 && !tests && b.track.files?.of ? b.track.files : null
    const ran = files ? Math.min(files.run, files.of!) : 0
    const age = worker.clock(live?.actionAt ?? null, live?.lastOutputAt ?? null, s.now)
    let right = age.text
    // A card that waits for the landing turn drops the clock when the clock would cut the ID of the card that has the
    // turn or the first letter of the kind of wait after it (`l` of `lands`, `n` of `next`): spread() gives the text
    // w - clock - 2 columns, and the cut text ends in `…`. When the row cuts them with no clock too, a part drops its
    // parent (`#1596 of #1600` reads `#1596`). When the row still cuts them, the ID of the card that has the turn is
    // cut (`red 19e3…`), so the kind of wait shows after it.
    let own = beltId(b)
    const cuts = (room: number) => !!wait && cols(`${workMark(frame)} ${own}  ${wait.id} ${wait.kind[0]}`) + 1 > room
    if (cuts(w - cols(right) - 2)) right = ''
    if (cuts(w)) own = idOf(b)
    if (wait && cuts(w)) what = `${plain(fitWidth([{ t: wait.id }], w - cols(`${workMark(frame)} ${own}  `) - 3))}${wait.text.slice(wait.id.length)}`
    const shown: Line = tests ? [...gauge(tests.of ? (100 * tests.done) / tests.of : 0), { t: ` ${tests.done}/${tests.of}${tests.failed ? ` · ${tests.failed} failed` : ''}` }]
      : files ? [...gauge((100 * ran) / files.of!), { t: ` ${ran}/${files.of} files` }] : [{ t: what }]
    if (tests || files) shown.unshift({ t: 'Test · ' })
    const left: Line = [{ t: `${workMark(frame)} `, c: C.work }, { t: `${own}  `, c: C.name, b: true }, ...shown]
    return [spread(left, right ? { t: right, c: age.warn ? C.you : undefined, d: !age.warn } : null, w)]
  }),
]

// PICK ORDER: the next five issues the engine picks, then the issues that wait on another, in the order the engine will
// pick them, each with the issues it waits for; on the right, "next 5 of 7" or the count the engine can pick now. The issues it waits for wrap at each one, under the Requires
// column: cut at the width, a row lost the last of them. One that is wider than the column is broken at its spaces.
// The parts of one parent issue are one entry, under the Parent column: the parent's number, its parts done of all,
// the parts in flight and its title; a part that waits is not a row of its own. When the ID column leaves under
// BESIDE columns beside it (a long project name in a narrow pane), what goes beside the ID goes on lines under it,
// indented by 2: the column would give a state or a title no room, and the width would cut it.
const BESIDE = 12
export const pickModel = (snap: Snap, w: number): Line[] => {
  const all = snap.queue?.length ?? 0
  // An issue that waits for a release (its release) is in the order but not ready: pick takes none until the release ends.
  // The rows: the ready issues first, as the heading counts them, then the held ones in the room left; each in pick order.
  const rows = [...(snap.queue ?? []).filter(q => !q.release), ...(snap.queue ?? []).filter(q => q.release)]
  const now = rows.filter(q => !q.release).length
  // `+`: a project's pick order has an issue pick may take that its listed ten do not count (readyMore, by parent),
  // or a further part of a listed parent past the ten (snap.order): this count is of issues, not parents.
  const listed = new Set(rows.filter(q => !q.release).map(q => `${q.repo}#${q.issue}`))
  const more = snap.readyMore || (snap.order ?? []).some(x => !listed.has(`${x.repo}#${x.issue}`)) ? '+' : ''
  const ready = snap.queue === null ? 'queue not read' : now > NEXT ? `next ${NEXT} of ${now}${more}` : `${now}${more} ready`
  const pidOf = (u: Umbrella): string => (u.repo ? `${u.repo}#${u.issue}` : `#${u.issue}`)
  const pids = snap.umbrellas.map(pidOf)
  // A waiting part whose parent has no entry (the snapshot does not list it) keeps its own row, so it is not lost.
  // An issue skipped for a held Depends on line (BAD_DEPS_RULE) is a row too, with BAD_DEPS_ROW under Requires (requires()).
  const waits: (Waiting & { bad?: true })[] = [...snap.waits.filter(x => x.umbrella === null || !pids.includes(x.repo ? `${x.repo}#${x.umbrella}` : `#${x.umbrella}`)),
    ...(snap.badDeps ?? []).map(x => ({ ...x, waitsFor: [], states: {}, umbrella: null, bad: true as const }))]
  const ids = waits.map(x => (x.repo ? `${x.repo}#${x.issue}` : `#${x.issue}`))
  const idW = Math.max(7, ...ids.map(cols), ...pids.map(cols))
  const stack = w - idW - 2 < BESIDE
  const at = stack ? 2 : idW + 2
  const requires = (x: Waiting & { bad?: true }): string[] => {
    if (x.bad) return pieces(BAD_DEPS_ROW, w - at)
    const out: string[] = []
    // A ref wider than the column (`#967 (waiting for #3900, ... #3905)`) is broken at its spaces, not cut at the width.
    for (const r of x.waitsFor.flatMap(n => pieces(waitRef(x, n), w - at))) {
      const last = out.at(-1)
      if (last !== undefined && at + cols(`${last}  ${r}`) <= w) out[out.length - 1] = `${last}  ${r}`
      else out.push(r)
    }
    return out
  }
  return [
    section('PICK ORDER', ready, w),
    ...readyRows(rows, w),
    ...(snap.umbrellas.length ? [fitWidth([{ t: stack ? 'Parent' : `${padR('Parent', idW)}  Parts`, d: true }], w)] : []),
    // The title goes under Parts, on lines of its own, when the row's counts leave it no room on theirs.
    ...snap.umbrellas.flatMap((u): Line[] => {
      const counts = `${u.done} of ${u.all} done${u.notClosed ? `, ${u.notClosed} not closed yet` : ''}`, flight = u.inFlight.length ? ` · ${u.inFlight.map(n => `#${n}`).join(', ')} in flight` : ''
      const title = u.title ? shortTitle(u.title) : ''
      if (stack) return [fitWidth([{ t: pidOf(u), c: C.name, b: true }], w), ...pieces(`${counts}${flight}`, w - 2).map((p): Line => [{ t: `  ${p}` }]),
        ...(title ? pieces(title, w - 2) : []).map((p): Line => [{ t: `  ${p}`, c: C.name }])]
      const id: Seg = { t: `${padR(pidOf(u), idW)}  `, c: C.name, b: true }, row: Seg[] = [id, { t: counts }, ...(flight ? [{ t: flight, c: C.work }] : [])]
      const under = (t: string, c?: string) => pieces(t, w - at).map((p): Line => fitWidth([{ t: `${' '.repeat(at)}${p}`, ...(c ? { c } : {}) }], w))
      // Counts wider than the Parts column (a narrow dock) wrap under it at their spaces: the width would cut them.
      if (at + cols(`${counts}${flight}`) > w) {
        const [first = '', ...more] = pieces(`${counts}${flight}`, w - at)
        return [fitWidth([id, { t: first }], w), ...more.flatMap(p => under(p)), ...(title ? under(title, C.name) : [])]
      }
      if (!title || cols(plain(row)) + 2 + cols(title) <= w) return [fitWidth([...row, ...(title ? [{ t: `  ${title}`, c: C.name }] : [])], w)]
      return [fitWidth(row, w), ...under(title, C.name)]
    }),
    ...(waits.length ? [fitWidth([{ t: stack ? 'Waiting' : `${padR('Waiting', idW)}  Requires`, d: true }], w)]
      : snap.queue === null ? [empty('not read: GitHub did not list the issues')] : snap.umbrellas.length ? [] : all ? [empty('nothing waiting')]
      : [empty(snap.cards ? 'no issue is queued' : 'the queue is empty')]),
    ...waits.flatMap((x, i): Line[] => {
      const reqs = requires(x)
      if (stack) return [fitWidth([{ t: ids[i] ?? '', c: C.name, b: true }], w), ...reqs.map((r): Line => [{ t: `  ${r}` }])]
      return (reqs.length ? reqs : ['']).map((r, j): Line => fitWidth([{ t: `${padR(j ? '' : ids[i], idW)}  `, c: C.name, b: true }, { t: r }], w))
    }),
  ]
}

// LANDED TODAY (the live belt mockup): the five most recent, a row each: the clock time it landed, ✓, the card's ID
// and short title, and on the right its last verdict and round (`GO r2`, landedVerdict) and its cost (or `pushing`,
// `issue open`, `waiting` or `not pushed`), `already fixed` in place of the verdict for a card closed as already fixed;
// the title is what gives way, then the verdict, which the row leaves out to keep the cost (landedRight, as the /pulse
// text view). The cost is the short form (`$4.10+`) where the whole text does not fit, with the known dollars and the
// gap on the line under the row (gapLine). A pane with no room for the cost alone beside the time and the ID gives it
// on the line under the row in full (dollarsLine). What it waits for (a track label such as
// "Landed, waiting for Push landed") goes on a line of its own under its row. all: every card of the snapshot, not
// the five (the pane's Landed tab), and under them `+<n> more` for the cards of the day's count the snapshot leaves
// out (it keeps the most recent rows only), as the /pulse table's LANDED TODAY.
export const landedTable = (snap: Snap, w: number, all = false): Line[] => {
  const shown = all ? snap.landed : snap.landed.slice(0, NEXT)
  const rows = shown.flatMap((l): Line[] => {
    const waits = l.push !== 'now' && !l.issueOpen && l.waits ? l.waits : null
    const state: Seg | null = l.push === 'now' ? { t: 'pushing', c: C.you } : l.issueOpen ? { t: 'issue open', c: C.you } : waits ? { t: 'waiting', c: C.you }
      : l.push === 'failed' || l.pushed === false ? { t: 'not pushed', c: C.you } : null
    const time: Seg = { t: ` ${l.at ? clockOf(l.at) : 'time?'} `, d: true }
    const lead: Seg[] = [time, { t: '✓ ', c: C.ok }, { t: `${l.issue ? ref(l) : idOf(l)} `, c: C.name, b: true }]
    const title = kindOf(l)?.title || shortTitle(l.title)
    // Its verdict run before its cost (landedVerdict, as the /pulse text view's rows): the last verdict and its round,
    // or for a closed card, which did not land, its closed label (already fixed, or a split's umbrella). No right part
    // puts it on the line under the row.
    const end = state ?? cost(l)
    const right = landedRight(l, landedVerdict(l), state, cols(plain(lead)), w, true)
    const pad: Seg = { t: ' '.repeat(cols(time.t)) }
    // A closed card's label and its cost share the line under the row where both fit after the pad, as beside the
    // row (`already fixed  $0.40`); else the label goes on to a second line at its spaces, never cut. When a push or
    // wait status takes the cost's place, the cost still shows on a line under the row.
    const both: Line = [pad, ...landedVerdict(l), { t: '  ' }, end]
    const under: Line[] = right.length
      ? (state ? dollarsLine(l, cols(pad.t), w) : right.at(-1)?.t === end.t ? [] : gapLine(l, cols(pad.t), w))
      : l.closed && cols(plain(both)) <= w ? [both, ...(state ? dollarsLine(l, cols(pad.t), w) : [])]
      : [...(l.closed ? wrapParts(closedLabel(l).split(' '), w, pad.t, ' ') : []), ...(state ? [fitWidth([pad, state], w)] : []), ...dollarsLine(l, cols(pad.t), w)]
    return [spread([...lead, { t: title, c: C.name }], right.length ? right : null, w), ...under, ...(waits ? [fitWidth([pad, { t: waits, c: C.you }], w)] : [])]
  })
  return [
    section(`LANDED TODAY · ${snap.landedCount}`, snap.landed.length ? `${landings(shown)} most recent of ${snap.landedCount}` : '', w),
    ...(rows.length ? rows : [empty('nothing landed today')]),
    ...(all ? moreLanded(snap, shown) : []),
  ]
}

// The counts on one line, joined by ' · '; where that is wider than the pane the dots lose their spaces. When that is
// still too wide, four counts take two lines of two as before; more counts wrap between whole counts on as many lines
// as needed so none is cut off.
const countBand = (parts: Seg[], w: number): Line[] => {
  const join = (ps: Seg[], gap: string): Seg[] => ps.flatMap((p, k) => (k ? [{ t: gap, d: true }, p] : [p]))
  const fits = (l: Seg[]) => cols(plain(l)) <= w
  const wide = join(parts, ' · '), tight = join(parts, '·')
  if (fits(wide)) return [fitWidth(wide, w)]
  if (fits(tight)) return [fitWidth(tight, w)]
  if (parts.length === 4) return [fitWidth(join(parts.slice(0, 2), ' · '), w), fitWidth(join(parts.slice(2), ' · '), w)]
  const rows: Seg[][] = []
  for (const p of parts) {
    const last = rows.at(-1)
    if (last && fits(join([...last, p], ' · '))) last.push(p)
    else rows.push([p])
  }
  return rows.map(r => fitWidth(join(r, ' · '), w))
}

// The head's per-hour figures (the metrics mockup): for each project with the snapshot's metrics.rates, the 24 hours'
// cards and dollars per running hour, the figures of its METRICS lines (rate2, winUsd: `–` for an idle window), as
// `1.38 / h Cards / running h` and `$6.12 / h Cost / running h`. With more than one project, its name leads. None for a
// snapshot with no rates.
const rateParts = (snap: Snap): string[][] => (snap.rates ?? []).map(r => [
  ...(manyProjects(snap) ? [r.repo] : []),`${rate2(r.h24.cardsPerHour)} / h Cards / running h`, `${winUsd(r.h24)(r.h24.usdPerHour)} / h Cost / running h`])
const paneBoard = (s: State, snap: Snap, w: number, frame: number, open: boolean): { top: Line[]; rest: Line[]; belt: Line[] } => {
  const counts = pickCounts(snap)
  const ready = snap.queue === null ? '?' : `${counts.ready}${snap.readyMore ? '+' : ''}`
  const status: Seg[] = [...(s.foreman ? [{ t: foremanText(s.foreman), c: s.foreman.ok ? C.ok : C.you, b: !s.foreman.ok }] : []), ...loopSegs(snap)]
  if (!s.foreman && status.length) status.shift()
  const bugs: Seg | null = s.pluginBugs ? { t: `! ${count(s.pluginBugs.n, 'plugin problem')}`, c: C.you, b: true } : null
  // The day's spend, the widest form that leaves the head room and the `/pulse` label and host whole beside it
  // (spread() drops a right part too wide, and cuts the left for the rest): with its label, then the dollars and the
  // gap in full alone, then the short form (`$4.10+`) with and without the label. None where even the short form would
  // cut the host (at 24 columns, ` /pulse  buildbox` and `$4.50+` need 25): the head is the label and the host alone.
  const dc = dayCostOf(snap, s.limit)
  const spends: Line[] = [dayDollars(snap, false, s.limit) ?? 'partial', dayDollars(snap, true, s.limit) ?? 'partial'].flatMap(t => [[{ t: 'DAY SPEND ', d: true }, { t, c: C.cost, b: true }], [{ t, c: C.cost, b: true }]])
  const head: Line = [{ t: ` ${PULSE} `, c: C.head, b: true, i: true }, { t: ' ' }, { t: s.host, b: true }]
  const spend = spends.find(r => cols(plain(r)) + 3 <= w && cols(plain(head)) + cols(plain(r)) + 2 <= w) ?? null
  // Where only the short form fits, or none, the day's dollars, and the known dollars and gap, go on a line of their own
  // under the head (gapRow).
  const full = spend !== null && (plain(spend) === (dayDollars(snap, false, s.limit) ?? 'partial') || plain(spend) === `DAY SPEND ${dayDollars(snap, false, s.limit) ?? 'partial'}`)
  const dayGap = full ? [] : dc.usd !== null && dc.leftOut > 0
    ? [gapRow(dc.usd, dc.leftOut, dc.estimate, 1, w)]
    : spend === null ? [fitWidth([{ t: ' ' }, { t: dayDollars(snap, false, s.limit) ?? 'partial', c: C.cost, b: true }], w)] : []
  // One project's per-hour figures go beside Day spend, before it, where the head row has room for them with the label,
  // the host and the full spend; else each project's figures start a line of their own under the head (wrapParts: they
  // wrap between figures, and a figure wider than the pane breaks at its spaces).
  const rates = rateParts(snap)
  const withRates: Line | null = full && spend && rates.length === 1 && !manyProjects(snap) ? [{ t: (rates[0] as string[]).join(' · '), d: true }, { t: ' · ', d: true }, ...spend] : null
  const beside = withRates && cols(plain(head)) + cols(plain(withRates)) + 2 <= w ? withRates : null
  const lanes = lanesModel(s)
  const notes = notesOf(s), others = notes.filter(n => !REBUILDING.test(n))
  const toMerge = snap.loops.reduce((sum, l) => sum + (l.prWait && l.landingPr ? l.prWait : 0), 0)
  const top = [
    spread(head, beside ?? spend, w),
    ...dayGap,
    ...(beside ? [] : rates.flatMap(p => wrapParts(p, w, ' '))),
    rule(w),
    ...countBand([{ t: `${snap.belt.length} ON BELT`, b: true }, { t: `${ready} READY`, b: true }, { t: `${counts.waiting} WAITING`, b: true },
      ...(toMerge ? [{ t: `${toMerge} TO MERGE`, b: true }] : []),
      { t: `${snap.needs.length} NEEDS YOU`, b: true, ...(snap.needs.length ? { c: C.you } : {}) }], w),
    // The follow-ups figures, as /pulse gives them after its counts (followParts()), on lines of their own.
    ...wrapParts(followParts(snap), w, ''),
    rule(w),
  ]
  const gh = githubActionsModel(s, snap, w)
  return { top, belt: paneBelt(s, snap, w), rest: [
    ...(status.length || bugs ? [spread(status, bugs, w)] : []),
    // Machine details: the waiter, the watchers, the plugin problems' file, the test map and the weekly meters.
    [{ t: '[ Machine details ]', k: 'details' }],
    ...(open ? [
      ...(s.foreman ? foremanDetail(s.foreman.detail, w) : []),
      ...(s.pluginBugs ? [bugsLink(s.pluginBugs, w, true)] : []),
      ...testMapModel(s, w), ...limitMetersModel(s, w),
    ] : []),
    ...engineModel(s, w),
    ...suitesModel(s, snap, w).map(l => fitWidth(l, w)),
    ...(snap.needs.length ? [[], ...needsModel(s, snap, w, true)] : []),
    ...(snap.foremanHas?.length ? [[], ...foremanHasModel(s, snap, w, true)] : []),
    ...(gh.length ? [[], ...gh] : []), [],
    // A rebuilding note sits right above BUILD MATRIX (the live belt mockup), where its spinner is read with the
    // matrix it is about; every other note stays at the end.
    ...notes.filter(n => REBUILDING.test(n)).flatMap(n => paneNote(snap, n, w)),
    ...matrixModel(s, snap, w, frame), [],
    ...activityModel(s, snap, w, frame), [],
    ...pickModel(snap, w),
    ...cardLines(snap, w, ''),
    ...followRows(snap, w, ''),
    ...heldLines(snap, w, ''),
    ...unpushedLines(snap, w, ''),
    ...pushLines(s, snap, w, ''),
    ...(snap.deploy.length ? [[], ...deployModel(s, snap, w)] : []), [],
    ...landedTable(snap, w),
    ...(lanes.length ? [[], ...lanes.map(l => fitWidth(l, w))] : []),
    ...(others.length ? [[], ...others.flatMap(n => paneNote(snap, n, w))] : []),
  ] }
}
// open: Machine details is opened. top: the head and the count band, under which the pane draws its tabs (units.tsx);
// rest: the Board tab under them; belt: the On the belt tab (paneBelt); needs: the Needs you tab, the Board tab's NEEDS
// YOU lines (needsModel); landed: the Landed tab, LANDED TODAY with every landed card (landedTable). With no snapshot
// there is no count band and no tab of cards: top, belt, needs and landed are empty, and rest is the note.
export type PaneParts = { top: Line[]; rest: Line[]; belt: Line[]; needs: Line[]; landed: Line[] }
export const paneParts = (s: State, w: number, frame: number, open = false): PaneParts =>
  (s.snap ? { ...paneBoard(s, s.snap, w, frame, open), needs: needsModel(s, s.snap, w, true), landed: landedTable(s.snap, w, true) }
    : { top: [], belt: [], needs: [], landed: [], rest: [...noteLines(s.note, w), ...foremanModel(s, w, true), ...engineModel(s, w), ...testMapModel(s, w)] })

// What the toasts compare between two polls: the cards that need you, the blocked cards the Foreman has and the cards
// that landed, by card id.
export type Seen = { needs: Map<string, string>; foreman: Set<string>; landed: Map<string, string> }
export const seenOf = (snap: Snap): Seen => ({
  needs: new Map(snap.needs.map(n => [`${n.repo}/${n.card}`, `${ref(n)} ${n.yes ? 'needs your yes' : 'is blocked'}`])),
  foreman: new Set((snap.foremanHas ?? []).map(n => `${n.repo}/${n.card}`)),
  landed: new Map(snap.landed.map(l => [`${l.repo}/${l.card}`, `${ref(l)} ${l.notBuilt ? 'was split' : l.closed ? 'closed as already fixed' : 'landed'}`])),
})
// The first poll only sets the baseline: nothing that was already there when the session began is a toast. A card the
// Foreman had that comes back to the cards that need you (its note ended) was blocked already: no toast.
export const toasts = (prev: Seen | null, cur: Seen): string[] =>
  prev ? [...[...cur.needs].filter(([k]) => !prev.needs.has(k) && !prev.foreman.has(k)), ...[...cur.landed].filter(([k]) => !prev.landed.has(k))].map(([, text]) => text) : []
