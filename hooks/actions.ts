// SPDX-License-Identifier: Apache-2.0
// The /pulse pane's Actions tab (hooks/units.tsx draws it): CONTROLS, PUSH AND TESTS and NEEDS YOU, each line with the
// buttons the Board gives the same thing. A press runs `units-fetch.sh act [--from <ssh target> <main>] <repo> <action>
// [<arg>...]` (--from: a live feed's card, held pipeline change or push block of another project, Act from), which sends the
// command the Board's server sends for that action (.claude/scripts/control_cli.py). Which actions take a second press,
// what an action's Undo sends and its key are .claude/dashboard/actions.json's, read by parseActions; the labels are
// the pane's own, as the Board keeps its own.
import { fmtSec } from './elements'
import { stoppedOf } from './sources'
import type { Loop, Need, Pipeline, Snap, Suite } from './sources'
// The Board's one source of when Release without tests is offered and for which version (skipOf()), and of a version
// not above a release tag (notAbove()): it sets DASH_RELEASE_SKIP.
import '../.claude/dashboard/parts/release-skip.js'
// The shared first-sentence rule used by the Board's parts/app-track.js (firstSentence()): it sets DASH_SENTENCE.
import '../.claude/dashboard/parts/app-sentence.js'
// The shared remote check warning and link rules (ciWarning(), ciWarningText()): it sets DASH_REMOTE_CI.
import '../.claude/dashboard/parts/remote-ci.js'
// The shared GitHub Actions view model (pushInline(), collect(), bandItems(), expiresAtMs()): it sets DASH_GITHUB_RUNS.
import '../.claude/dashboard/parts/github-runs.js'
const { skipOf, notAbove, VERSION } = (globalThis as unknown as { DASH_RELEASE_SKIP: {
  skipOf: (run: Suite | null, typed: string, tag: string) => { version: string; why: string } | null
  notAbove: (version: string, tag: string) => boolean; VERSION: RegExp } }).DASH_RELEASE_SKIP
const { firstSentence } = (globalThis as unknown as { DASH_SENTENCE: { firstSentence: (s: string) => string } }).DASH_SENTENCE
type GithubRunItem = { kind: string; repo: string; runId: string; state: string; workflow?: string | null; label?: string; sha?: string; url?: string; inline?: { warningText?: string } }
const { pushInline, collect: collectGithubRuns, bandItems: githubBandItems, expiresAtMs: githubExpiresAtMs } = (globalThis as unknown as { DASH_GITHUB_RUNS: {
  pushInline: (ci: Loop['remoteCi'], cardOf?: unknown, repoUrl?: string) => { state: string; inBand: boolean; warningText: string } | null
  collect: (input: unknown, nowMs?: number) => GithubRunItem[]
  bandItems: (items: GithubRunItem[], nowMs?: number) => GithubRunItem[]
  expiresAtMs: (item: GithubRunItem) => number | null } }).DASH_GITHUB_RUNS

// Normalized GitHub Actions items currently visible in Terminal Pulse for snap at now.
export const githubRunsOf = (snap: Snap, now: number): GithubRunItem[] => {
  const own = snap.own ?? ''
  const recOf = (repo: string) => repo || own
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
  return githubBandItems(collectGithubRuns({ projects: ghProjects }, now), now)
}

// Whether any GitHub Actions item shown at shownAt crosses its expiry window by nowMs.
export const hasExpiredGithubRun = (snap: Snap, shownAt: number, nowMs: number): boolean =>
  nowMs > shownAt && githubRunsOf(snap, shownAt).some(item => {
    const exp = githubExpiresAtMs(item)
    return typeof exp === 'number' && Number.isFinite(exp) && exp > shownAt && nowMs >= exp
  })

export type Def = { id: string; presses: 1 | 2; undo: string | null; key: string | null }
// One button: its address (addr, unique in the tab), the action id and the arguments sent with it, the project it
// acts on, what it reads before a press and after a first one (again), and the line a done press shows. from: on a
// live feed's card or another project's push block, where its snapshot was read (Need from): the press is sent only there.
export type Act = { addr: string; id: string; args: string[]; repo: string; label: string; again: string; done: string; from?: Need['from'] }
// One line: its address, what it says, its buttons and a dim note after them. alone: the lead is a line of its own,
// cut to the width, and the buttons go on the next (a blocked card).
export type Row = { addr: string; lead: string; acts: Act[]; tail: string; alone?: boolean }
// The letter of each action of a card that needs you, as the Needs you tab's mockup gives them: on that tab the key
// presses the action on the card in focus. actions.json gives these actions no key: the Actions tab draws the buttons
// of many cards at once, where one letter could not tell them apart. Retry fresh takes a click.
export const CARD_KEYS: Readonly<Record<string, string>> = { approve: 'a', decline: 'd', retry: 'r', fix: 'f', unblock: 'h', close: 'c' }

// A block reason's first sentence, with no markdown marks (bold, code, links, heading, quote and star-list marks): the
// Board draws them; the pane would show them raw.
export const sentenceOf = (text: string): string => {
  const t = text.replace(/\[([^\]]*)\]\([^)]*\)/g, '$1').replace(/\*\*|__|`/g, '')
    .replace(/(^|\s)(?:#{1,6}|[*>])(?=\s)/g, '$1').replace(/\s+/g, ' ').trim()
  return firstSentence(t)
}
export type Section = { title: string; rows: Row[] }
// The title of a project's push block, before its name.
export const PUSH_TITLE = 'PUSH AND TESTS · '
const NO_COUNT = 'landed, not pushed: not read'
// The push block of the session's project when its snapshot did not read: no value, so no button.
const unreadPush = (session: string): Section => ({ title: PUSH_TITLE + session, rows: [
  { addr: 'push', lead: NO_COUNT, tail: '', acts: [] },
  { addr: 'full-test', lead: 'full test suite', tail: 'not read', acts: [] }] })
// The tab's sections when no project's snapshot read (State snap null): each says so, and none has a button.
export const unreadSections = (session: string): Section[] => {
  const unread = (title: string): Section => ({ title, rows: [{ addr: `unread:${title}`, lead: 'not read', tail: '', acts: [] }] })
  return [unread('CONTROLS'), unreadPush(session), unread('NEEDS YOU')]
}

const FILE = '.claude/dashboard/actions.json'
const NAME = /^[a-z]+(-[a-z]+)*$/
const KEYS = 'id,key,presses,undo'
// actions.json in the one form the pane reads: `[`, then one entry a line, {id, presses, undo, key}, each but the last
// ending in a comma, then `]` (control_cli.py reads it as any JSON list). Any other line, or an entry of any other shape (presses not 1 or 2,
// an undo or key that is not null or a name, a key that is not one lowercase letter, an id given twice), refuses the
// whole file with the line that is wrong: no button is then offered.
export const parseActions = (text: string): { defs: Map<string, Def> } | { error: string } => {
  const lines = text.replace(/\n$/, '').split('\n')
  const bad = (i: number, why: string) => ({ error: `units: ${FILE} line ${i + 1} ${why}; the Actions tab offers no action` })
  if (lines[0] !== '[') return bad(0, 'is not "["')
  const end = lines.length - 1
  if (end < 2 || lines[end] !== ']') return bad(end, end < 2 ? 'ends the file with no entry' : 'is not "]"')
  const defs = new Map<string, Def>()
  for (let i = 1; i < end; i++) {
    const l = (lines[i] ?? '').trim()
    let a: any = null
    if (/^\{.*\}$/.test(l.replace(/,$/, '')) && l.endsWith(',') === (i < end - 1)) try { a = JSON.parse(l.replace(/,$/, '')) } catch { a = null }
    const ok = a && typeof a === 'object' && !Array.isArray(a) && Object.keys(a).sort().join() === KEYS
      && typeof a.id === 'string' && NAME.test(a.id) && !defs.has(a.id) && (a.presses === 1 || a.presses === 2)
      && (a.undo === null || (typeof a.undo === 'string' && NAME.test(a.undo))) && (a.key === null || (typeof a.key === 'string' && /^[a-z]$/.test(a.key)))
    if (!ok) return bad(i, 'is not one entry {id, presses, undo, key} of the file\'s form')
    defs.set(a.id, { id: a.id, presses: a.presses, undo: a.undo, key: a.key })
  }
  return { defs }
}

// A card as the Board's Needs you names it and sends it: its issue, or for a card with no issue (a main-red fix card, a
// split part) its card id.
const target = (n: { issue: number; card: string }) => (n.issue > 0 ? String(n.issue) : n.card)
const named = (n: { issue: number; card: string; name?: string }) => (n.issue > 0 ? `#${n.issue}` : n.name || n.card)
// The block reasons with a fix Conveyor runs itself, and the arguments Fix adds after the issue.
export type Fix = [RegExp, string[]]
const NEEDS = '.claude/dashboard/parts/needs-actions.js'
// FIXES of the Board's parts/needs-actions.js, read from that file: `const FIXES = [`, then each fix on two lines, `  [/<the
// reason's pattern>/,` and `    [<its arguments, each in single quotes>], (n) => <what it does>`, then `];`. Any other
// line in the block, a pattern that does not compile, or a file with no block refuses the whole of it with the line
// that is wrong: no Fix is then offered.
export const parseFixes = (text: string): { fixes: Fix[] } | { error: string } => {
  const lines = text.split('\n')
  const bad = (i: number, why: string) => ({ error: `units: ${NEEDS} line ${i + 1} ${why}; the Actions tab offers no Fix` })
  const at = lines.indexOf('const FIXES = [')
  if (at < 0) return { error: `units: ${NEEDS} has no line "const FIXES = ["; the Actions tab offers no Fix` }
  const fixes: Fix[] = []
  for (let i = at + 1; ; i += 2) {
    if (i >= lines.length) return bad(i - 1, 'ends the file inside FIXES')
    if (lines[i] === '];') return { fixes }
    const re = /^ {2}\[\/(.+)\/,$/.exec(lines[i] ?? '')
    if (!re) return bad(i, 'is not "  [/<pattern>/," of FIXES')
    const args = /^ {4}\[((?:'[^'\\]*'(?:, '[^'\\]*')*)?)\], \(n\) => /.exec(lines[i + 1] ?? '')
    if (!args) return bad(i + 1, 'is not "    [<arguments>], (n) => ..." of FIXES')
    let pattern: RegExp
    try { pattern = new RegExp(re[1] ?? '') } catch { return bad(i, 'has a pattern that does not compile') }
    fixes.push([pattern, [...(args[1] ?? '').matchAll(/'([^'\\]*)'/g)].map(m => m[1] ?? '')])
  }
}
// A split part blocked on no sibling (its waitsOn null) also has Retry fresh, as on the Board (parts/needs-actions.js isPart).
const isPart = (n: Need) => n.issue === 0 && /^Split part of #[1-9][0-9]*$/.test(n.name ?? '') && n.waitsOn === null
const cards = (n: number) => `${n} ${n === 1 ? 'card' : 'cards'}`

// fixes: FIXES of parts/needs-actions.js (parseFixes), none when it did not read. board: the Board's address (State boardUrl),
// '' when not known.
export const actionsOf = (snap: Snap, now: number, fixes: Fix[] = [], board = ''): Section[] => {
  const own = snap.own ?? ''
  // The session's own project's cards, pushes and suites carry no project name (''); its loop carries it.
  const recOf = (repo: string) => repo || own
  const act = (addr: string, id: string, repo: string, label: string, again: string, done: string, args: string[] = []): Act => ({ addr, id, args, repo, label, again, done })
  const controls: Row[] = snap.loops.map(l => {
    // The control record's mode, as the Board's bar reads it: run takes Pause, pause and stop take Resume; stop has no
    // Stop now. A record that does not read (null) offers neither. The state (a guard's or low disk's pause too) is only shown.
    const mode = l.mode ?? null
    // Stop now's cost: the cards in progress it sends back to the queue, not those it leaves running (Loop stays).
    const n = Math.max(0, l.onBelt - (l.stays ?? 0))
    const acts = [
      ...(mode === 'run' ? [act(`pause:${l.repo}`, 'pause', l.repo, 'Pause after current', '', `Paused ${l.repo} after current: the cards in progress finish.`)] : []),
      ...(mode === 'pause' || mode === 'stop' ? [act(`resume:${l.repo}`, 'resume', l.repo, 'Resume', '', `Resumed ${l.repo}: Conveyor picks again.`)] : []),
      ...(mode === 'run' || mode === 'pause' ? [act(`stop:${l.repo}`, 'stop', l.repo, `Stop now: requeue ${n}`, `stop now and requeue ${cards(n)}`, `Stopped ${l.repo}: ${cards(n)} went back to the queue.`)] : []),
    ]
    return { addr: `loop:${l.repo}`, lead: `${l.repo}  ${l.state || 'not read'}`, acts, tail: '' }
  })
  // Pause all projects acts on the machine, so it names no project; the host file's record it is sent through is the
  // session's own, else the first. Its state is the same in every record (health.machine).
  const via = snap.loops.find(l => l.repo === own) ?? snap.loops[0]
  if (via) {
    const paused = via.machinePaused
    const acts = paused === true ? [act('machine', 'machine-resume', via.repo, 'Resume all projects', '', 'Resumed every project.')]
      : paused === false ? [act('machine', 'machine-pause', via.repo, 'Pause all projects', '', 'Paused every project: no project starts a new card.')] : []
    controls.push({ addr: 'machine', lead: 'every project', acts, tail: paused == null ? 'its state is not read' : '' })
  }
  const sections: Section[] = [{ title: 'CONTROLS', rows: controls }]
  // The session's project, whose block always shows. Only own says that a loop is this checkout's: own is '' when its
  // snapshot did not read, or when the loop of its name is another checkout's, and the block then says not read.
  const session = snap.session || own
  // A project's PUSH AND TESTS. Another project than the session's has one only while it has something to act on (null:
  // nothing); its rows' addresses and the words of its second press then name it, as every button's address does, so
  // that an answer or a first press of one project never shows on another one's. Each of its
  // buttons has its loop's from, so a press goes only to the checkout its snapshot was read at.
  const pushBlock = (loop: Loop): Section | null => {
    const repo = loop.repo, mine = repo === own
    const rowAt = (row: string) => (mine ? row : `${row}:${repo}`)
    const of = mine ? '' : ` of ${repo}`
    const push = snap.pushes?.find(p => recOf(p.repo) === repo)
    const unpushed = push?.unpushed ?? 0
    // Why the count is not known, '' when it is.
    const unknown = push?.unknown || (!mine && loop.noPushCount ? NO_COUNT : '')
    // The newest whole-suite run of the project, a full test run or a release's suite; a release's names its version.
    // Every record ranks by its start (since), the newest wins: a release that publishes a kept pass keeps that pass's
    // since (relstart(), commands/release-prep.sh). A full test with no recorded start ranks by its end.
    // A release record counts only for a suite it ran, as the record itself says: a suiteResult of its own (not a pass
    // reused whole, where no test ran), or a suiteStarted (its tests started: a stop by the owner drops the
    // suiteResult). Release without tests has neither. An older engine writes no suiteStarted (full.suiteStarts not
    // true): there a release with no suiteResult counts while under way or stopped (relsuite() drops a kept suiteResult
    // as its suite starts, and a stop writes none). A stop while drafting notes has no suite commit yet.
    // A kept pass ages from its start. The record ends when the release publishes it.
    const ago = (t: number) => `${fmtSec(Math.max(0, Math.round((now - t) / 1000)))} ago`
    const old = loop.full?.suiteStarts !== true
    const runs = (snap.suites ?? []).filter(x => recOf(x.repo) === repo).flatMap(x => {
      const at = x.since ?? x.ended ?? 0
      if (x.kind !== 'release') return [{ at, text: x.ended === null ? 'running' : `${x.suiteResult || x.state} ${ago(x.ended)}` }]
      const ran = x.suiteResult !== '' ? !x.reusedWhole
        : x.suiteStarted !== null || (old && !x.waited && (x.ended === null || (x.state === 'stopped' && x.sha !== '')))
      const kept = x.step === 'release' && x.suiteResult !== '' && x.state !== 'failed' && !x.ownPass
      const text = x.ended === null ? x.suiteResult || 'running' : `${x.suiteResult || x.state || 'state not read'} ${ago(kept ? x.since ?? x.ended : x.ended)}`
      return ran ? [{ at, text: `${text} · release ${x.version}` }] : []
    })
    const result = runs.sort((a, b) => b.at - a.at)[0]?.text ?? (!mine && loop.noSuites ? 'not read' : 'no run yet')
    // Push landed and Run full test suite start a full suite run: as on the Board (board-push.js fullOff), only when the
    // project has one (fullTest.command) and no run holds its lock, and never from an engine that does not say.
    const full = loop.full?.command === true && !loop.full.running
    // Release without tests for the project's release record (the snapshot keeps its newest release run), as the Board
    // offers it: skipOf(), with no typed version, as the pane has no version box. Offered only while a press can send it.
    const rec = (snap.suites ?? []).find(x => recOf(x.repo) === repo && x.kind === 'release')
    const sk = rec ? skipOf(rec, '', rec.tag) : null
    const rel = sk && !sk.why ? { version: sk.version, state: rec?.state ?? '' } : null
    // The release notes not released yet: the newest draft in the state folder above the newest release tag on main (a
    // draft stays there after its release, and the tag then holds it back). Its line links to them on the Board's
    // Release panel (#release-notes, panels/release.js), where they are read, edited and saved.
    const dr = (snap.drafts ?? []).find(x => recOf(x.repo) === repo)
    const notes = (dr?.versions ?? []).filter(v => VERSION.test(v) && !notAbove(v, dr?.tag ?? ''))
      .reduce((a, v) => (a && notAbove(v, `v${a}`) ? a : v), '')
    const ci = pushInline(loop.remoteCi, undefined, loop.repoUrl)
    const directWarn = !loop.landingPr && ci?.inBand === true ? ci.warningText : ''
    if (!mine && !(unpushed > 0 || unknown || loop.landingPr || directWarn || rel || notes)) return null
    // A row of another project whose value did not read has no button.
    const offer = (unread: boolean, acts: Act[]): Act[] => (!mine && unread ? [] : acts)
    const rows: Row[] = [
      { addr: rowAt('push'), lead: unknown || `${unpushed} landed, not pushed`, tail: '', acts: offer(unknown !== '', unpushed > 0 ? [
        ...(full ? [act(`push-landed:${repo}`, 'full-test-push', repo, 'Push landed', `run the full suite${of}, then push`, 'Push landed started: the full suite runs, then the push.')] : []),
        act(`push-now:${repo}`, 'push-now', repo, 'Push now', `push now${mine ? '' : ` ${repo}`}, with no full suite run`, 'Push now started.'),
        ...(push?.anyway ? [act(`push-anyway:${repo}:${push.anyway.at}`, 'push-anyway', repo, 'Push anyway', `${mine ? '' : `${repo}: `}${push.anyway.ask}`, 'Push anyway started.', [push.anyway.at])] : [])] : []) },
      { addr: rowAt('full-test'), lead: 'full test suite', tail: result, acts: offer(result.includes('not read'), full ? [act(`full-test:${repo}`, 'full-test', repo, 'Run full test suite', `run the full suite${of}`, 'The full test suite started.')] : []) },
      ...(loop.landingPr ? [{ addr: rowAt('merge'), lead: `pull request #${loop.landingPr} · ${loop.prWait ?? 0}`,
        tail: ci?.warningText ?? '',
        // The button's address names the pull request, so a first press for one never arms Merge for the next.
        acts: [act(`merge-pr:${repo}:${loop.landingPr}`, 'merge-pr', repo, 'Merge the pull request', `merge pull request #${loop.landingPr}${of}`, `Merge sent for pull request #${loop.landingPr}.`, [String(loop.landingPr)])] }] : []),
      ...(directWarn ? [{ addr: rowAt('remote-ci'), lead: 'remote checks', tail: directWarn, acts: [] }] : []),
      // Release without tests (rel, above). The version is checked again where the act runs (control_cli.py, the
      // server's control_ok), which refuses one it does not take.
      ...(rel ? [{ addr: rowAt('release'), lead: `release ${rel.version} · ${rel.state || 'state not read'}`, tail: '',
        // The button's address names the version, so a first press for one never arms the release of the next.
        acts: offer(!rel.state, [act(`release-skip:${repo}:${rel.version}`, 'release-skip', repo, 'Release without tests', `release ${rel.version}${of} without tests`, `Release ${rel.version} started without the test suite.`, [rel.version])]) }] : []),
      // The link, uncut (a cut URL opens nothing), is the line's tail: the terminal opens it. It names the project and
      // the version (the Board's next release can be another version), and #release-notes, the notes on the Board's
      // Release panel.
      ...(notes ? [{ addr: rowAt(`notes:${notes}`), lead: `Release notes ${notes}`, acts: [],
        tail: board ? `${board}?${new URLSearchParams(repo ? { notesOf: repo, notes } : { notes })}#release-notes` : 'on the Board' }] : []),
    ]
    return { title: PUSH_TITLE + repo, rows: loop.from ? rows.map(r => ({ ...r, acts: r.acts.map(a => ({ ...a, from: loop.from })) })) : rows }
  }
  // The session's own project first, then the others in the order of CONTROLS. Another checkout of the session's project
  // has no block: the host file reads that project at this checkout, so a press there would be refused (units-fetch.sh recat).
  const ownLoop = snap.loops.find(l => l.repo === own)
  const blocks = [ownLoop ? pushBlock(ownLoop) : session ? unreadPush(session) : null, ...snap.loops.filter(l => l.repo !== session).map(pushBlock)]
  sections.push(...blocks.filter((b): b is Section => !!b))
  const ghActive = githubRunsOf(snap, now)
  if (ghActive.length) {
    sections.push({
      title: 'GITHUB ACTIONS',
      rows: ghActive.map(x => ({
        addr: `gh:${x.repo}:${x.runId}`,
        lead: x.label || x.inline?.warningText || [x.workflow || x.kind, x.state, x.sha].filter(Boolean).join(' · '),
        tail: x.url || '',
        acts: [],
      })),
    })
  }
  // A card's buttons; the Needs you tab draws them under its card (hooks/units-actions.tsx needsEl). A live feed's card
  // gives each its from.
  const card = (x: Need): Row => {
    const r = cardRow(x)
    return x.from ? { ...r, acts: r.acts.map(a => ({ ...a, from: x.from })) } : r
  }
  const cardRow = (x: Need): Row => {
    const n = { ...x, repo: recOf(x.repo) }
    const t = named(n), k = `${n.repo}/${n.card}`, args = [target(n)]
    const left = (word: string) => `${word}: ${t} leaves Needs you in about a minute.`
    if (n.yes) {
      return { addr: `need:${k}`, lead: `${t} waits for your yes: ${n.text || 'a visible change'}`, tail: 'a condition or a reason: on the Board', acts: [
        act(`approve:${k}`, 'approve', n.repo, 'Approve', `approve ${t}`, left('Approved'), args),
        act(`decline:${k}`, 'decline', n.repo, 'Decline', `decline ${t}`, left('Declined'), args)] }
    }
    // Only the blocked fix can be retried or closed. A push that failed its check (n.check) waits until
    // a fix lands on main, and by the loop only while Push on landing is on: the tail says so, as the Board's hint does.
    // Once its fix card has landed (n.fixLanded), the fix is on main: the tail sends the owner to Push now.
    if (n.push && !n.pushFix) return { addr: `need:${k}`, lead: `${t} push failed: ${n.text || 'no reason recorded'}`, acts: [],
      tail: n.check && n.fixLanded !== undefined ? `The fix for ${n.check} is on main${n.fixLanded ? `: fix card ${n.fixLanded} landed` : ''}. Conveyor does not push it by itself while Push on landing is off or Conveyor is stopped. Use Push now.`
        : n.check ? `Land a fix for ${n.check} on main. Then Conveyor pushes again by itself if Push on landing is on. If it is off, use Push now.` : 'Conveyor pushes again by itself' }
    const fix = n.issue > 0 ? fixes.find(([re]) => re.test(n.text)) : undefined
    // One short line, as the mockup's `#2006 blocked failed at Test (step 4 of 6) after 12m`: the step it failed at
    // when its track gives it, else the first sentence of its reason; the whole reason is the Board's.
    const stopped = stoppedOf(n.track)
    return { addr: `need:${k}`, lead: stopped ? `${t} blocked ${stopped}` : `${t} blocked: ${sentenceOf(n.text) || 'no reason recorded'}`, alone: true, tail: '', acts: [
      act(`retry:${k}`, 'retry', n.repo, 'Retry', `retry ${t}`, left('Retried'), args),
      ...(isPart(n) ? [act(`fresh:${k}`, 'retry-fresh', n.repo, 'Retry fresh', `retry ${t} without its kept work`, left('Retried'), [n.card])] : []),
      ...(fix ? [act(`fix:${k}`, 'fix', n.repo, 'Fix', `fix ${t}`, left('Fixed'), [...args, ...fix[1]])] : []),
      ...(n.issue > 0 ? [act(`hold:${k}`, 'unblock', n.repo, 'Hold', '', left('Held'), args)] : []),
      act(`close:${k}`, 'close', n.repo, 'Close', `close ${t} for good`, left('Closed'), args)] }
  }
  // A follow-up held for a finding on a pipeline file: Queue (release) or Close, as on the Board. A live feed's gives
  // each its from, as a card's.
  const held = (x: Pipeline): Row => {
    const p = { ...x, repo: recOf(x.repo) }
    const k = `${p.repo}/#${p.issue}`, t = `#${p.issue}`
    const acts = [
      act(`release:${k}`, 'release', p.repo, 'Queue', '', `Queued: ${t} leaves Needs you in about a minute.`, [String(p.issue)]),
      act(`close:${k}`, 'close', p.repo, 'Close', `close ${t} for good`, `Closed: ${t} leaves Needs you in about a minute.`, [String(p.issue)])]
    return { addr: `pipeline:${k}`, lead: `${t} held pipeline change: ${p.title}`, tail: '', acts: x.from ? acts.map(a => ({ ...a, from: x.from })) : acts }
  }
  sections.push({ title: 'NEEDS YOU', rows: [...snap.needs.map(card), ...(snap.pipeline ?? []).map(held)] })
  return sections
}
