// SPDX-License-Identifier: Apache-2.0
// Plan fed by the real engine through the Board handler. GitHub and the model are stand-ins.
// The model uses the CLI stand-in of
// conveyor/tests/helpers/plan.sh (pl_setup), as the engine's chain case, planchain.test.sh, uses it. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { deliver, settle, full, cases, $ } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
// The engine in folder $1, by act $2: setup (a main with the engine's test pack, the stand-in CLIs of pl_setup, then
// `plan start` and optionally a step, rename or draft), or route (the request from the page).
// The waits are pl_wait's, a poll of the plan's record: a plan's run is a process of its own
// that outlives the command that started it, and its end is seen only in that record; no event of it can be read.
const ENGINE = `set -u
T=$1 act=$2; shift 2
SRC=$ROOT/conveyor CASE=case
export XDG_DATA_HOME=\${XDG_DATA_HOME:-$HOME/.local/share}
export XDG_CONFIG_HOME=$T/cfg XDG_STATE_HOME=$T/state HOME=$T R=$T/main STUB=$T/stub GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com PATH=$STUB:$PATH
fail() { printf 'plan chain: %s\\n' "$*" >&2; exit 1; }
loop() { CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/cards bash "$SRC/conveyor.sh" "$@"; }
setup() {
  mkdir -p "$STUB" "$R/.conveyor" && git init -q -b main "$R" && git -C "$R" commit -q --allow-empty -m init \\
    && cp "$SRC/lib/test-pack.json" "$R/.conveyor/project.json" || fail "main could not be made"
}
. "$SRC/lib/gitfence.sh" && gitfence "$T" || exit 1
. "$SRC/tests/wait.sh" && . "$SRC/tests/helpers/plan.sh" || exit 1
route() { python3 "$ROOT/.claude/scripts/__tests__/plan_route.py" "$@"; }
case $act in
  start|setup|rename|draft) mkdir -p "$T/$CASE"
    pl_setup; ST=$(loop state-dir) || fail "no state folder"
    id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
    pl_wait "$id" done
    if [ "$act" = start ]; then exit 0; fi
    if [ "$act" = rename ]; then
      printf '%s' "$1" | loop plan rename "$id" --rev 2 -
      exit $?
    fi
    printf '%s' "$1" > "$STUB/pl-answer" && echo 'Give me the choices.' > "$STUB/pl-choices" || fail "the answer could not be written"
    loop plan step "$id" "$STUB/pl-choices" || fail "plan step failed"
    pl_wait "$id" done
    if [ "$act" = draft ]; then
      shot=$(route "api/plans/$id/shots" "$2") || fail "attach screenshot"
      loop plan pick "$id" D-01 B || fail "pick"
      . "$SRC/tests/helpers/planfile.sh"
      pf_bodies
      loop plan artifact "$id" mockup v1 "$T/$CASE/ui.html" || fail "mockup"
      pl_draft "$(jq -cn --arg a "$PFB1" --arg b "$PFB2" --arg c "$PFB3" '[{title:"Plan stepper",body:$a},{title:"Plan batch store",body:$b},{title:"Start button",body:($c+"\\nDepends on: @2\\n")}]')"
      loop plan draft "$id" || fail "draft"
      pl_wait "$id" done
      # stub: the reviewer and Judge require separate answers from the same CLI.
      cat > "$STUB/pl-answerer" <<'EOF'
#!/usr/bin/env bash
case $(cat) in
  'You are reviewer'*) echo '{"findings":[{"severity":"P1","title":"Missing rollback"}]}' ;;
  'You are the Judge'*) echo '{"verdicts":[{"finding":"F1","verdict":"valid"}]}' ;;
esac
EOF
      chmod +x "$STUB/pl-answerer" || fail "review answers"
      # Review freezes its packet directories read-only. Let the fixture remove them.
      trap 'chmod -R u+w "$ST/plans/$id/reviews"' EXIT
      loop plan review "$id" --seat claude,claude-sonnet-5-5,high,arch --judge claude,claude-sonnet-5-5,high || fail "review"
      echo "$shot"
    fi ;;
  route) route "$@" ;;
  *) fail "no act $act" ;;
esac`;
// The engine's env: this process's, with no CONVEYOR_ setting of a run that may be around this test, but the read
// tracer's (lib/fileeach.sh): with it the engine's reads, as of conveyor/jq/plandecision.jq, stay in this file's kept pass.
const KEEP = new Set(['CONVEYOR_DEPS_OUT', 'CONVEYOR_DEPS_ROOT']);
const ENV = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('CONVEYOR_') || KEEP.has(k)));
const engine = (dir, ...args) => spawnSync('bash', ['-c', ENGINE, 'bash', dir, ...args], { env: { ...ENV, ROOT }, encoding: 'utf8', timeout: 120000 });
function route(dir, url, body) {
  const r = engine(dir, 'route', url, ...(body ? [body] : []));
  assert.equal(r.status, 0, url + ': ' + r.stderr);
  return r.stdout.trim();
}
const SHOT = { repo: 'sample', name: 'filters.png', data: 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=' };
const OPTIONS = ['Files', 'SQLite', 'Postgres', 'Cache', 'Memory', 'Queue', 'Log', 'Cloud'].map((name, i) =>
  ({ id: 'ABCDEFGH'[i], name, visualHtml: `<strong>${name} diagram</strong>` }));
const comparison = [['Setup', 'none', 'one file', 'a server', 'local', 'RAM', 'worker', 'disk', 'remote'],
  ['Rank', '1', '2', '3', '4', '5', '6', '7', '8']];
const DECISION = `\`\`\`decision\n${JSON.stringify({ id: 'D-01', title: 'Store', summary: 'Where the plan keeps it.', category: 'data', options: OPTIONS,
  comparison, recommended: 'A' })}\n\`\`\`\n`;
const chip = (w, o) => /Chosen/.test($(w, `#plan-opt-${o}`).closest('.opt-card').textContent);

async function board(dir) {
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  const lists = [];
  w.plansReply = url => {
    const list = JSON.parse(route(dir, url));
    lists.push(list);
    return { ok: true, status: 200, json: async () => list };
  };
  w.fetch = (url, opt) => {
    if (!url.startsWith('plan/mockup?') && !url.includes('/draft?') && !url.startsWith('api/plans/issues?')
        && !(opt?.body && url.startsWith('api/plans/'))) return fetch(url, opt);
    const text = route(dir, url, opt?.body);
    return Promise.resolve({ ok: true, status: 200, text: async () => text, json: async () => JSON.parse(text) });
  };
  deliver(w, full());
  await settle(); await settle();
  return { w, lists };
}

test('Load GitHub Issue loses open issue fields or All Plans keeps stale rows after a write', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'plan-chain-'));
  try {
    const made = engine(dir, 'start');
    assert.equal(made.status, 0, made.stderr);
    const { w, lists } = await board(dir);
    const { id } = lists.at(-1)[0];
    $(w, '#plan-src-issue').click();
    await settle();
    assert.equal($(w, '#gh-47 .issue-pill').textContent, '#47');
    assert.deepEqual(Array.from(w.document.querySelectorAll('#gh-47 .gh-label'), el => el.textContent), ['bug', 'board']);
    assert.equal($(w, '#gh-47 strong').textContent, 'Keep filters');
    const write = async act => {
      const before = lists.length;
      $(w, `#plan-${act}-${id}`).click();
      await settle(); await settle();
      assert.equal(lists.length, before + 1, act);
      return lists.at(-1)[0];
    };
    $(w, `#plan-edit-${id}`).click();
    const field = $(w, `#plan-name-${id}`);
    field.value = 'Remember search';
    field.dispatchEvent(new w.Event('input'));
    assert.equal((await write('save')).name, field.value);
    const title = `#plan-title-${id}`;
    assert.equal($(w, title).textContent, field.value);
    assert.ok((await write('archive')).archivedAt);
    assert.equal($(w, title), null);
    $(w, '#plan-filter-Archived').click();
    assert.equal($(w, title).textContent, field.value);
    assert.equal((await write('unarchive')).archivedAt, null);
    assert.equal($(w, title), null);
    $(w, '#plan-filter-Active').click();
    assert.equal($(w, title).textContent, field.value);
    await write('delete');
    $(w, '#plan-filter-Trash').click();
    await write('purge');
    assert.deepEqual(lists.at(-1), []);
    assert.equal($(w, `#plan-restore-${id}`), null);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5 });
  }
});

for (const [act, name] of [['rename', 'Duplicate suggests the renamed plan instead of its old title'], ['draft', 'Edit draft keeps dependency positions instead of preview text']]) {
  test(name, async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'plan-chain-'));
    try {
      const title = 'Keep the filters', made = engine(dir, act, act === 'rename' ? title : DECISION, JSON.stringify(SHOT));
      assert.equal(made.status, 0, made.stderr);
      const { w, lists } = await board(dir);
      const [p] = lists.at(-1);
      if (act === 'rename') {
        $(w, `#plan-resume-${p.id}`).click();
        $(w, `#plan-copy-${p.id}`).click();
        assert.equal($(w, 'dialog[open] input').value, title + ' (Copy)');
        return;
      }
      $(w, `#plan-resume-${p.id}`).click();
      $(w, '#plan-document').click();
      await settle();
      // A draft can lose the pick, tasks or uploaded bytes on the way to the document.
      assert.equal($(w, '.plan-doc .plan-file-dec .chosen').textContent, 'Option B: SQLite');
      assert.deepEqual(Array.from(w.document.querySelectorAll('.plan-doc .task-row strong'), el => el.textContent),
        ['1. Plan stepper', '2. Plan batch store', '3. Start button']);
      const image = $(w, '.plan-doc .shot-thumb img');
      assert.equal(image.alt, SHOT.name);
      assert.equal(image.getAttribute('src'), `api/plans/${p.id}/shots/${made.stdout.trim().split('\n').at(-1)}?repo=sample`);
      assert.equal(route(dir, image.getAttribute('src')), SHOT.data);
      // A completed review can disappear or leave the owner with no actions.
      $(w, '#btn-open-drawer').click();
      const finding = $(w, '.plan-review-drawer[open] .finding');
      assert.ok(finding, JSON.stringify(p.round));
      assert.equal(finding.querySelector('strong').textContent, 'Missing rollback');
      assert.deepEqual(Array.from(finding.querySelectorAll('button:enabled'), el => el.textContent), ['Accept finding', 'Dismiss']);
      $(w, '#plan-review-close').click();
      $(w, '#plan-edit').click();
      await settle();
      assert.match($(w, '#plan-edit-body-2').value, /Depends on: @2\s*$/);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5 });
    }
  });
}

// Issue 3224. Bug it catches: a Plan section whose parts each pass on plan lists typed by hand and whose whole stops at
// stage 2, as the owner found at first use: here stage 2 draws the decision the engine saved from a step, a click
// sends the pick to the engine, and Chosen and the done stage come from the engine's next list alone.
test('stage 2 draws the engine\'s decision from `plan list`, and a click on B is stored by `plan pick` and shown as Chosen', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'plan-chain-'));
  try {
    const made = engine(dir, 'setup', DECISION);
    assert.equal(made.status, 0, `the engine's plan start and plan step failed: ${made.stderr}`);
    const { w, lists } = await board(dir);
    const fetch = w.fetch, picks = [];
    w.fetch = (url, opt) => {
      const m = /^api\/plans\/([0-9a-f]{12})\/pick$/.exec(url);
      if (!opt || !m) return fetch(url, opt);
      const b = JSON.parse(opt.body);
      picks.push([b.decision, b.option]);
      return fetch(url, opt);
    };
    $(w, '.saved-card .btn-primary').click();
    await settle();
    // Truncation after the first cards or a shifted comparison column hides alternatives.
    assert.deepEqual(Array.from(w.document.querySelectorAll('.opt-card button.opt-pick'), (c) => c.dataset.opt), OPTIONS.map(o => o.id));
    for (const o of OPTIONS) assert.ok($(w, `#plan-opt-${o.id}`).closest('.opt-card').querySelector('iframe').srcdoc.includes(o.visualHtml), o.id);
    assert.deepEqual(Array.from(w.document.querySelectorAll('.cmp-table tbody tr'), row => Array.from(row.cells, cell => cell.textContent)), comparison);
    assert.deepEqual([chip(w, 'A'), chip(w, 'B'), chip(w, 'C')], [false, false, false], 'no option is chosen before a pick');
    assert.equal($(w, '#plan-stage-2').textContent, '2. Decisions (0/1)');
    const before = lists.length;
    $(w, '#plan-opt-B').click();
    await settle(); await settle();
    assert.deepEqual(picks, [['D-01', 'B']], 'the click is stored by plan pick under the decision\'s saved name');
    assert.ok(lists.length > before, 'the plan list is read again after the pick');
    assert.deepEqual([chip(w, 'A'), chip(w, 'B'), chip(w, 'C')], [false, true, false], 'the list read after the pick shows B as Chosen');
    $(w, '#plan-document').click();
    await settle();
    const two = $(w, '#plan-stage-2');
    assert.equal(two.textContent, '2. Decisions (1/1)');
  } finally {
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5 });
  }
});
