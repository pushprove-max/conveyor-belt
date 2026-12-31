// SPDX-License-Identifier: Apache-2.0
// End-to-end targeted test: POST /api/cards/<card>/feedback -> real conveyor.sh retry -> pylib.retrynotes
// -> keepshots() -> resumeplan() + cardbuild() private screenshot feedback delivery.
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { after, before, test } from 'node:test';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(HERE, '../../..');
const SCRIPTS_DIR = path.join(REPO_ROOT, '.claude/scripts');
const CONVEYOR_SH = path.join(REPO_ROOT, 'conveyor/conveyor.sh');
const AFTER_BYTES = Buffer.from('\x89PNG\r\n\x1a\nafter-shot-bytes\n', 'binary');
const BEFORE_BYTES = Buffer.from('\x89PNG\r\n\x1a\nbefore-shot-bytes\n', 'binary');
const EXTRA_BYTES = Buffer.from('\x89PNG\r\n\x1a\nextra-shot-bytes\n', 'binary');
const CARD = 'c20261201T000000-demo-42';
const ISSUE = 42;

let tmp = '';
let repo = '';
let st = '';
let binDir = '';
let ghLog = '';
let homeDir = '';
let patchSha = '';
let afterFile = '';
let beforeFile = '';
let envBase = {};
const BOARD_PY = (() => {
  const dataHome = process.env.XDG_DATA_HOME || path.join(os.homedir(), '.local/share');
  const venvPy = path.join(dataHome, 'conveyor/board-venv/bin/python3');
  return fs.existsSync(venvPy) ? venvPy : 'python3';
})();

function git(args, cwd = repo) {
  return execFileSync('git', args, { cwd, env: envBase, encoding: 'utf8' }).trim();
}

function hashBytes(buf) {
  return execFileSync('git', ['hash-object', '--stdin'], { cwd: repo, input: buf, encoding: 'utf8' }).trim();
}

function writeKeptCard(cardId, issueNum, { withShots = true, afterBuf = AFTER_BYTES, beforeBuf = BEFORE_BYTES } = {}) {
  const kept = path.join(st, 'kept', cardId);
  fs.mkdirSync(kept, { recursive: true });
  const baseSha = git(['rev-parse', 'HEAD']);
  const patch = [
    'diff --git a/view.js b/view.js',
    'new file mode 100644',
    'index 0000000..e69de29',
    '--- /dev/null',
    '+++ b/view.js',
    '@@ -0,0 +1 @@',
    '+export const view = "ok";',
    '',
  ].join('\n');
  fs.writeFileSync(path.join(kept, `${cardId}.patch`), patch);
  fs.writeFileSync(path.join(kept, `${cardId}.base`), `${baseSha}\n`);
  const issueJson = {
    number: issueNum,
    title: 'Sample visual card',
    body: '## What to build\nAdjust button.\n\n## Done when\n- Button aligns.\n',
    labels: [{ name: 'area:board' }],
    milestone: null,
  };
  fs.writeFileSync(path.join(kept, `${cardId}.body`), JSON.stringify({ body: issueJson.body }));
  fs.writeFileSync(path.join(kept, `${cardId}.review`), 'USER-VISIBLE: no\nVERDICT: GO\n');
  const sha = git(['hash-object', '--', path.join(kept, `${cardId}.patch`)]);
  if (withShots) {
    const shotsDir = path.join(kept, 'shots');
    fs.mkdirSync(shotsDir, { recursive: true });
    const aName = `${hashBytes(afterBuf)}.png`;
    const bName = `${hashBytes(beforeBuf)}.png`;
    fs.writeFileSync(path.join(shotsDir, aName), afterBuf);
    fs.writeFileSync(path.join(shotsDir, bName), beforeBuf);
    fs.writeFileSync(
      path.join(shotsDir, 'shots.json'),
      JSON.stringify({
        patch: sha,
        baseCommit: baseSha,
        shots: [{ file: aName, beforeFile: bName, caption: 'home.png' }],
      }),
    );
  }
  const now = '2026-12-01T00:00:00Z';
  const lines = [
    { card: cardId, issue: issueNum, step: 'picked', result: 'ok', sha: '', reason: '', tokens: { claude: 0, codex: 0 }, repo: 'demo', time: now },
    { card: cardId, issue: issueNum, step: 'worktree', result: 'ok', sha: '', reason: '', tokens: { claude: 0, codex: 0 }, repo: 'demo', time: now },
    { card: cardId, issue: issueNum, step: 'review', result: 'GO', sha: '', reason: '', tokens: { claude: 0, codex: 0 }, repo: 'demo', time: now },
    { card: cardId, issue: issueNum, step: 'test', result: 'fail', sha: '', reason: '', tokens: { claude: 0, codex: 0 }, repo: 'demo', before: 'land', time: now },
    {
      card: cardId,
      issue: issueNum,
      step: 'blocked',
      result: 'blocked',
      sha: '',
      tokens: { claude: 0, codex: 0 },
      repo: 'demo',
      reason: 'the changed tests failed again after their 1 fix round (exit 1)',
      kept: `kept/${cardId}`,
      time: now,
    },
  ];
  fs.rmSync(path.join(st, 'state.sqlite'), { force: true });
  fs.writeFileSync(path.join(st, 'cards.jsonl'), `${lines.map((l) => JSON.stringify(l)).join('\n')}\n`);
  fs.writeFileSync(path.join(st, 'retried.jsonl'), '');
  fs.writeFileSync(path.join(st, 'issues.json'), JSON.stringify([issueJson]));
  const syncRes = runShell(`
    set -uo pipefail
    HERE="${REPO_ROOT}/conveyor"
    . "$HERE/lib/portable.sh" || exit 1
    . "$HERE/lib/paths.sh" serve || exit 1
    . "$HERE/lib/records.sh" serve || exit 1
    rm -f "$ST/state.db" "$ST/state.db-wal" "$ST/state.db-shm" || exit 1
    stdb ask issue cards ${issueNum} || exit 1
  `);
  assert.equal(syncRes.status, 0, syncRes.stderr);
  assert.equal(syncRes.stdout.includes(cardId), true, `stdb did not load ${cardId}: ${syncRes.stdout}\n${syncRes.stderr}`);
  return { kept, sha };
}

// Drive the real dashboard_server_feedback.handle_post() against the real conveyor.sh retry command.
function postFeedback(cardId, bodyObj) {
  const py = [
    'import io, json, os, sys',
    'sys.path.insert(0, sys.argv[1])',
    'import dashboard_server as ds',
    'import dashboard_server_feedback as fb',
    'import dashboard_server_control as ctl',
    'import dashboard_server_base as base',
    'card_id, raw_json, repo_dir, main_root, dir_path = sys.argv[2:7]',
    'raw = raw_json.encode("utf-8")',
    'class FakeHandler:',
    '    directory = dir_path',
    '    client_address = ("127.0.0.1", 12345)',
    '    headers = {"Content-Length": str(len(raw))}',
    '    rfile = io.BytesIO(raw)',
    '    def __init__(self): self.status = None; self.body = None; self.extra = None',
    '    def own_page(self): return True',
    '    def authed(self): return "owner"',
    '    def _admin_required(self, action, args, user): return None',
    '    def send_error(self, code): self.status = code; self.body = b""',
    '    def reply(self, code, msg): self.status = code; self.body = msg.encode("utf-8")',
    '    def json_reply(self, code, obj, extra=None): self.status = code; self.body = json.dumps(obj).encode("utf-8"); self.extra = extra',
    'ctl.conveyor_host = lambda: ("local", None, main_root, {"demo": repo_dir})',
    'ctl.log_ruling = lambda *a, **k: None',
    'base.drop_history_key = lambda *a, **k: None',
    'h = FakeHandler()',
    'fb.handle_post(h, f"/api/cards/{card_id}/feedback")',
    'sys.stdout.write(json.dumps({"status": h.status, "body": h.body.decode("utf-8", "replace")}))',
  ].join('\n');
  const res = spawnSync(
    BOARD_PY,
    ['-c', py, SCRIPTS_DIR, cardId, JSON.stringify(bodyObj), repo, REPO_ROOT, path.join(tmp, 'dash')],
    { env: envBase, encoding: 'utf8' },
  );
  assert.equal(res.status, 0, `feedback driver failed: ${res.stderr}`);
  const parsed = JSON.parse(res.stdout);
  let json = null;
  try { json = JSON.parse(parsed.body); } catch { /* plain text reply */ }
  return { status: parsed.status, body: parsed.body, json };
}

function runShell(script, extraEnv = {}) {
  const res = spawnSync('bash', ['-c', script], {
    cwd: repo,
    env: { ...envBase, ...extraEnv },
    encoding: 'utf8',
  });
  return res;
}

before(() => {
  tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'cb-fb-shots-'));
  repo = path.join(tmp, 'repo');
  st = path.join(tmp, 'state');
  binDir = path.join(tmp, 'bin');
  homeDir = path.join(tmp, 'home');
  ghLog = path.join(tmp, 'gh.log');
  fs.mkdirSync(path.join(repo, '.conveyor'), { recursive: true });
  fs.mkdirSync(path.join(tmp, 'dash'), { recursive: true });
  fs.mkdirSync(binDir, { recursive: true });
  fs.mkdirSync(path.join(homeDir, '.config/conveyor'), { recursive: true });
  // Store state outside the repo via host.json records or CONVEYOR_STATE env.
  fs.writeFileSync(
    path.join(homeDir, '.config/conveyor/host.json'),
    JSON.stringify({ stateDir: st, cardsDir: path.join(tmp, 'cards') }),
  );
  fs.mkdirSync(path.join(tmp, 'cards'), { recursive: true });
  fs.mkdirSync(st, { recursive: true });
  fs.writeFileSync(
    path.join(repo, '.conveyor/project.json'),
    JSON.stringify({
      owner: { name: 'owner' },
      labels: {
        built: 'built',
        followup: 'followup',
        type: 'bug',
        priorities: ['P1'],
        areaPrefix: 'area:',
        nonProductAreas: [],
      },
      productPaths: ['src/', 'view.js'],
      test: { command: 'true', full: 'true' },
      linkFromMain: [],
      push: { env: {} },
      remote: 'origin',
      defaultBranch: 'main',
      models: {},
      review: { screenshots: 'shots' },
    }),
  );
  fs.writeFileSync(path.join(repo, 'README.md'), 'demo\n');
  // stub: logs gh issue view/comment invocations so the test asserts tracker comments and verifies no images are sent.
  const ghStub = path.join(binDir, 'gh');
  fs.writeFileSync(
    ghStub,
    `#!/usr/bin/env bash
printf '%s\\n' "$*" >> "${ghLog}"
if [ "\${1:-}" = issue ] && [ "\${2:-}" = view ]; then
  printf '{"number":${ISSUE},"title":"Sample visual card","body":"## What to build\\nAdjust button.\\n\\n## Done when\\n- Button aligns.\\n","labels":[{"name":"area:board"}],"milestone":null}\\n'
  exit 0
fi
if [ "\${1:-}" = issue ] && [ "\${2:-}" = comment ]; then
  exit 0
fi
echo "unexpected gh stub call: $*" >&2
exit 2
`,
    { mode: 0o755 },
  );
  envBase = {
    ...process.env,
    HOME: homeDir,
    XDG_CONFIG_HOME: path.join(homeDir, '.config'),
    PATH: `${binDir}:${process.env.PATH}`,
    CONVEYOR_MAIN: repo,
    CONVEYOR_OWNER: 'owner',
    GIT_AUTHOR_NAME: 'Test User',
    GIT_AUTHOR_EMAIL: 'test@example.com',
    GIT_COMMITTER_NAME: 'Test User',
    GIT_COMMITTER_EMAIL: 'test@example.com',
  };
  git(['init', '-b', 'main']);
  git(['add', '.']);
  git(['commit', '-q', '-m', 'init']);
  const kept = writeKeptCard(CARD, ISSUE);
  patchSha = kept.sha;
  afterFile = `${hashBytes(AFTER_BYTES)}.png`;
  beforeFile = `${hashBytes(BEFORE_BYTES)}.png`;
  fs.writeFileSync(
    path.join(st, 'control.json'),
    JSON.stringify({ held: [], rules: { visibleApproval: 'on' } }),
  );
});

after(() => {
  if (tmp) fs.rmSync(tmp, { recursive: true, force: true });
});

// Bug it catches: missing manifest entries, raw/traversal client paths, deleted files, or hash-mismatched
// screenshots were accepted instead of returning HTTP 400 with zero state mutation.
test('feedback API rejects missing, traversal, and hash-mismatched screenshots with HTTP 400', () => {
  const unknownFile = `${hashBytes(EXTRA_BYTES)}.png`;
  const missingRes = postFeedback(CARD, {
    repo: 'demo',
    card: CARD,
    issue: ISSUE,
    patch: patchSha,
    notes: [{ kind: 'pin', file: unknownFile, side: 'after', x: 2500, y: 5000, text: 'Missing shot' }],
  });
  assert.equal(missingRes.status, 400, missingRes.body);
  assert.match(missingRes.body, /missing screenshot/i);

  const traversalRes = postFeedback(CARD, {
    repo: 'demo',
    card: CARD,
    issue: ISSUE,
    patch: patchSha,
    notes: [{ kind: 'pin', file: '../secret.png', side: 'after', x: 100, y: 100, text: 'Bad path' }],
  });
  assert.equal(traversalRes.status, 400, traversalRes.body);
  assert.match(traversalRes.body, /invalid screenshot/i);

  // Tamper the on-disk kept screenshot so git hash-object disagrees with its filename hash.
  const shotPath = path.join(st, 'kept', CARD, 'shots', afterFile);
  fs.writeFileSync(shotPath, EXTRA_BYTES);
  const mismatchRes = postFeedback(CARD, {
    repo: 'demo',
    card: CARD,
    issue: ISSUE,
    patch: patchSha,
    notes: [{ kind: 'pin', file: afterFile, side: 'after', x: 2500, y: 5000, text: 'Tampered' }],
  });
  assert.equal(mismatchRes.status, 400, mismatchRes.body);
  assert.match(mismatchRes.body, /mismatched screenshot/i);
  // Restore clean bytes for subsequent checks.
  fs.writeFileSync(shotPath, AFTER_BYTES);

  // Request wrong side for an existing image hash.
  const wrongSideRes = postFeedback(CARD, {
    repo: 'demo',
    card: CARD,
    issue: ISSUE,
    patch: patchSha,
    notes: [{ kind: 'pin', file: afterFile, side: 'before', x: 2500, y: 5000, text: 'Wrong side' }],
  });
  assert.equal(wrongSideRes.status, 400, wrongSideRes.body);
  assert.match(wrongSideRes.body, /missing screenshot/i);

  // None of the rejected calls wrote feedback or called gh issue comment.
  assert.equal(fs.existsSync(path.join(st, 'kept', CARD, 'feedback')), false);
  const ghText = fs.existsSync(ghLog) ? fs.readFileSync(ghLog, 'utf8') : '';
  assert.equal(ghText.includes('issue comment'), false, `unexpected comment: ${ghText}`);
});

// Bug it catches: verified screenshot feedback did not survive keepshots(), failed to stage read-only PNGs
// under <worktree>.shots.d/feedback/<hash>.png, omitted metadata from the builder brief, or leaked images to gh.
test('valid pin/box feedback survives keepshots(), stages read-only PNGs, and posts text-only opt-in comments', () => {
  const res = postFeedback(CARD, {
    repo: 'demo',
    card: CARD,
    issue: ISSUE,
    patch: patchSha,
    publicComment: false,
    notes: [
      { kind: 'pin', file: afterFile, side: 'after', x: 2500, y: 5000, text: 'Align label' },
      { kind: 'box', file: beforeFile, side: 'before', x: 1000, y: 2000, w: 3000, h: 4000, text: 'Fix crop' },
    ],
  });
  assert.equal(res.status, 200, res.body);
  assert.equal(res.json.commentPosted, false);

  const fbDir = path.join(st, 'kept', CARD, 'feedback');
  assert.equal(fs.existsSync(path.join(fbDir, `${CARD}.notes.json`)), true);
  assert.deepEqual(fs.readFileSync(path.join(fbDir, afterFile)), AFTER_BYTES);
  assert.deepEqual(fs.readFileSync(path.join(fbDir, beforeFile)), BEFORE_BYTES);
  const ghAfterPrivate = fs.existsSync(ghLog) ? fs.readFileSync(ghLog, 'utf8') : '';
  assert.equal(ghAfterPrivate.includes('issue comment'), false, `private feedback posted comment: ${ghAfterPrivate}`);

  // Run real keepshots() with a newer capture in SHOTDIR so shots/shots.json is rewritten for the same patch
  // without beforeFile or the previous afterFile. Verified PNGs in feedback/ must survive and still stage.
  const shotSrcDir = path.join(repo, 'shots');
  const newShotPath = path.join(shotSrcDir, 'after-new.png');
  const newShotFile = `${hashBytes(EXTRA_BYTES)}.png`;
  let keepRes;
  try {
    fs.mkdirSync(shotSrcDir, { recursive: true });
    fs.writeFileSync(newShotPath, EXTRA_BYTES);
    const future = new Date(Date.now() + 10000);
    fs.utimesSync(newShotPath, future, future);
    keepRes = runShell(`
      set -uo pipefail
      HERE="${REPO_ROOT}/conveyor"
      . "$HERE/lib/portable.sh" || exit 1
      . "$HERE/lib/paths.sh" serve || exit 1
      . "$HERE/lib/records.sh" serve || exit 1
      . "$HERE/lib/push.sh" || exit 1
      SHOTDIR=shots SHOTCMD=""
      keepshots "${repo}" "${path.join(st, 'kept', CARD)}" "${CARD}" || exit 1
    `);
  } finally {
    fs.rmSync(shotSrcDir, { recursive: true, force: true });
  }
  assert.equal(keepRes.status, 0, `keepshots failed: ${keepRes.stderr}`);
  const rewrittenManifest = JSON.parse(fs.readFileSync(path.join(st, 'kept', CARD, 'shots', 'shots.json'), 'utf8'));
  assert.equal(rewrittenManifest.patch, patchSha);
  assert.deepEqual(rewrittenManifest.shots, [{ file: newShotFile, caption: 'after-new.png' }]);
  assert.equal(fs.existsSync(path.join(fbDir, `${CARD}.notes.json`)), true);
  assert.deepEqual(fs.readFileSync(path.join(fbDir, afterFile)), AFTER_BYTES);
  assert.deepEqual(fs.readFileSync(path.join(fbDir, beforeFile)), BEFORE_BYTES);

  // Run real resumeplan() + cardbuild() to verify staging and builder brief contents.
  const wt = path.join(tmp, 'cards', 'c-retry-1');
  const promptOut = path.join(tmp, 'builder.prompt');
  const reviewOut = path.join(tmp, 'reviewer.prompt');
  const stageRes = runShell(`
    set -o pipefail
    HERE="${REPO_ROOT}/conveyor"
    . "$HERE/lib/portable.sh" || exit 1
    . "$HERE/lib/paths.sh" serve || exit 1
    . "$HERE/lib/records.sh" serve || exit 1
    for f in $(sed -n 's/^\\. "\\$HERE\\/\\(lib\\/[a-z]*\\.sh\\)" || exit 1$/\\1/p' "$HERE/commands/serve.sh"); do
      . "$HERE/$f" serve || exit 1
    done
    names || exit 1
    set +u
    n=${ISSUE} br="" wt="${wt}" c=c-retry-1
    git -C "$MAIN" worktree add -q --detach "$wt" HEAD || exit 1
    issue=$(gh issue view ${ISSUE} --json number,title,body,labels,milestone) || exit 1
    vrule=on heldto="" inh=""
    from="" fromk="" was="" mode="" note="" fin="" finend="{}" pro="[]" rounds=0 err="" m3="" mg="" tland="" dwtest="" rland=""
    resumeplan || { echo "resumeplan err=$err" >&2; exit 1; }
    [ "$mode" = session ] || { echo "expected mode=session got mode=$mode from=$from note=$note was=$was" >&2; exit 1; }
    sprompt="BASE" rprompt="REVIEW" sf=""
    buildsession() { printf "%s" "$4" > "${promptOut}"; printf '{"step":"build","sec":1,"tokens":{"claude":1,"codex":0}}'; }
    checked() { return 0; }
    cardproof() { return 0; }
    mockupshots() { :; }
    willcheck() { :; }
    willsplit() { :; }
    willtimed() { printf "%s" "$1"; }
    startbrief() { :; }
    depsback() { return 0; }
    began() { :; }
    planneed() { echo 0; }
    planbrief() { :; }
    causekept() { :; }
    bugfirst() { return 1; }
    surveytimes() { :; }
    cardbuild || exit 1
    printf "%s" "$rprompt" > "${reviewOut}" || exit 1
  `);
  assert.equal(stageRes.status, 0, `resumeplan+cardbuild failed: ${stageRes.stdout}\n${stageRes.stderr}`);

  const stagedAfter = path.join(`${wt}.shots.d`, 'feedback', afterFile);
  const stagedBefore = path.join(`${wt}.shots.d`, 'feedback', beforeFile);
  assert.deepEqual(fs.readFileSync(stagedAfter), AFTER_BYTES);
  assert.deepEqual(fs.readFileSync(stagedBefore), BEFORE_BYTES);
  // Staged PNGs must be read-only (no write bits set).
  assert.equal(fs.statSync(stagedAfter).mode & 0o222, 0);
  assert.equal(fs.statSync(stagedBefore).mode & 0o222, 0);

  const brief = fs.readFileSync(promptOut, 'utf8');
  assert.match(brief, new RegExp(`^> \\[pin home\\.png \\(after, 25%, 50%\\) ${stagedAfter.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\] Align label$`, 'm'));
  assert.match(brief, new RegExp(`^> \\[box home\\.png \\(before, 10%, 20%, 30%x40%\\) ${stagedBefore.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\] Fix crop$`, 'm'));
  assert.equal(fs.readFileSync(reviewOut, 'utf8').includes('Owner retry feedback'), false);

  // Explicit opt-in publicComment posts text-only summary without images or local paths.
  const card2 = 'c20261202T000000-demo-43';
  const kept2 = writeKeptCard(card2, 43);
  const optInRes = postFeedback(card2, {
    repo: 'demo',
    card: card2,
    issue: 43,
    patch: kept2.sha,
    publicComment: true,
    notes: [
      { kind: 'pin', file: afterFile, side: 'after', x: 2500, y: 5000, text: 'Public summary note' },
    ],
  });
  assert.equal(optInRes.status, 200, optInRes.body);
  assert.equal(optInRes.json.commentPosted, true);
  const ghText = fs.readFileSync(ghLog, 'utf8');
  assert.equal(ghText.includes('issue comment 43 --body'), true, ghText);
  assert.equal(ghText.includes('25%, 50%'), true, ghText);
  assert.equal(ghText.includes('after'), true, ghText);
  assert.equal(ghText.includes('Public summary note'), true, ghText);
  assert.equal(ghText.includes('.shots.d/feedback'), false, ghText);
  assert.equal(ghText.includes(st), false, ghText);
  assert.equal(ghText.includes('after-shot-bytes'), false, ghText);
});

// Bug it catches: a tampered feedback image fell back to shots/ or stayed staged with a local path in the brief.
test('staging skips tampered and missing feedback images without fallback', () => {
  const card3 = 'c20261203T000000-demo-44';
  const kept3 = writeKeptCard(card3, 44);
  const res = postFeedback(card3, {
    repo: 'demo',
    card: card3,
    issue: 44,
    patch: kept3.sha,
    notes: [
      { kind: 'pin', file: afterFile, side: 'after', x: 5000, y: 5000, text: 'Tampered after' },
      { kind: 'box', file: beforeFile, side: 'before', x: 0, y: 0, w: 10000, h: 10000, text: 'Missing before' },
    ],
  });
  assert.equal(res.status, 200, res.body);

  // Tamper feedback/afterFile (leaving shots/afterFile clean) and delete both copies of beforeFile.
  fs.writeFileSync(path.join(kept3.kept, 'feedback', afterFile), EXTRA_BYTES);
  fs.rmSync(path.join(kept3.kept, 'feedback', beforeFile));
  fs.rmSync(path.join(kept3.kept, 'shots', beforeFile));

  const wt = path.join(tmp, 'cards', 'c-retry-tamper');
  fs.mkdirSync(wt, { recursive: true });
  fs.copyFileSync(path.join(kept3.kept, 'feedback', `${card3}.notes.json`), `${wt}.notes.json`);
  const stageRes = spawnSync(
    'python3',
    ['-S', '-c', 'import sys; from pylib import retrynotes; sys.exit(retrynotes.main(sys.argv[1:]))',
      'stage', st, repo, wt, `${wt}.notes.json`, card3, kept3.kept],
    { env: { ...envBase, PYTHONPATH: path.join(REPO_ROOT, 'conveyor') }, encoding: 'utf8' },
  );
  assert.equal(stageRes.status, 0, stageRes.stderr);
  assert.match(stageRes.stderr, /skipping feedback image .* hash mismatch/i);
  assert.match(stageRes.stderr, /skipping feedback image .* missing/i);
  assert.equal(fs.existsSync(path.join(`${wt}.shots.d`, 'feedback', afterFile)), false);
  assert.equal(fs.existsSync(path.join(`${wt}.shots.d`, 'feedback', beforeFile)), false);

  const briefRes = spawnSync(
    'python3',
    ['-S', '-c', 'import sys; from pylib import retrynotes; sys.exit(retrynotes.main(sys.argv[1:]))',
      'render', `${wt}.notes.json`, path.join(`${wt}.shots.d`, 'feedback')],
    { env: { ...envBase, PYTHONPATH: path.join(REPO_ROOT, 'conveyor') }, encoding: 'utf8' },
  );
  assert.equal(briefRes.status, 0, briefRes.stderr);
  assert.match(briefRes.stdout, /^> \[pin home\.png \(after, 50%, 50%\)\] Tampered after$/m);
  assert.match(briefRes.stdout, /^> \[box home\.png \(before, 0%, 0%, 100%x100%\)\] Missing before$/m);
  assert.equal(briefRes.stdout.includes('.shots.d/feedback'), false);
});
