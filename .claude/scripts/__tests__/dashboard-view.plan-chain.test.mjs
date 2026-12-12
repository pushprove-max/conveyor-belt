// SPDX-License-Identifier: Apache-2.0
// Plan's stage 2, Decisions (parts/plan-decisions.js, parts/plan-page.js), fed by the real engine: each GET api/plans
// is answered with what `conveyor.sh plan list` prints. Picks and draft reads go through the Board handler.
// Only the model is a stand-in: the CLI stand-in of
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
// `plan start` and a step, rename or draft), route (the request from the page),
// or list (`plan list`). The waits are pl_wait's, a poll of the plan's record: a plan's run is a process of its own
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
case $act in
  setup|rename|draft) mkdir -p "$T/$CASE"
    pl_setup; ST=$(loop state-dir) || fail "no state folder"
    id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
    pl_wait "$id" done
    if [ "$act" = rename ]; then
      printf '%s' "$1" | loop plan rename "$id" --rev 2 -
      exit $?
    fi
    printf '%s' "$1" > "$STUB/pl-answer" && echo 'Give me the choices.' > "$STUB/pl-choices" || fail "the answer could not be written"
    loop plan step "$id" "$STUB/pl-choices" || fail "plan step failed"
    pl_wait "$id" done
    if [ "$act" = draft ]; then
      loop plan pick "$id" D-01 B || fail "pick"
      . "$SRC/tests/helpers/planfile.sh"
      pf_bodies
      loop plan artifact "$id" mockup v1 "$T/$CASE/ui.html" || fail "mockup"
      pl_draft "$(jq -cn --arg a "$PFB1" --arg b "$PFB2" --arg c "$PFB3" '[{title:"Plan stepper",body:$a},{title:"Plan batch store",body:$b},{title:"Start button",body:($c+"\\nDepends on: @2\\n")}]')"
      loop plan draft "$id" || fail "draft"
      pl_wait "$id" done
    fi ;;
  route) python3 "$ROOT/.claude/scripts/__tests__/plan_route.py" "$@" ;;
  list) loop plan list ;;
  *) fail "no act $act" ;;
esac`;
// The engine's env: this process's, with no CONVEYOR_ setting of a run that may be around this test, but the read
// tracer's (lib/fileeach.sh): with it the engine's reads, as of conveyor/jq/plandecision.jq, stay in this file's kept pass.
const KEEP = new Set(['CONVEYOR_DEPS_OUT', 'CONVEYOR_DEPS_ROOT']);
const ENV = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('CONVEYOR_') || KEEP.has(k)));
const engine = (dir, ...args) => spawnSync('bash', ['-c', ENGINE, 'bash', dir, ...args], { env: { ...ENV, ROOT }, encoding: 'utf8', timeout: 120000 });
// The stand-in planner's answer to the step: one decision block, D-01 of 3 options, with no choice.
const OPTIONS = [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }, { id: 'C', name: 'Postgres' }];
const DECISION = `\`\`\`decision\n${JSON.stringify({ id: 'D-01', title: 'Store', summary: 'Where the plan keeps it.', category: 'data', options: OPTIONS,
  comparison: [['Setup', 'none', 'one file', 'a server']], recommended: 'A' })}\n\`\`\`\n`;
const chip = (w, o) => /Saved/.test($(w, `#plan-opt-${o}`).textContent);

for (const [act, name] of [['rename', 'Duplicate suggests the renamed plan instead of its old title'], ['draft', 'Edit draft keeps dependency positions instead of preview text']]) {
  test(name, async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'plan-chain-'));
    try {
      const title = 'Keep the filters', made = engine(dir, act, act === 'rename' ? title : DECISION);
      assert.equal(made.status, 0, made.stderr);
      const list = engine(dir, 'list');
      assert.equal(list.status, 0, list.stderr);
      const [p] = JSON.parse(list.stdout), w = v2({ query: '?tab=plan' });
      w.plansReply = () => ({ ok: true, status: 200, json: async () => [p] });
      deliver(w, full());
      await settle(); await settle();
      if (act === 'rename') {
        $(w, `#plan-copy-${p.id}`).click();
        assert.equal($(w, 'dialog[open] input').value, title + ' (copy)');
        return;
      }
      const fetch = w.fetch;
      w.fetch = (url, opt) => {
        if (!url.startsWith('plan/mockup?') && !url.includes('/draft?')) return fetch(url, opt);
        const r = engine(dir, 'route', url);
        assert.equal(r.status, 0, r.stderr);
        return Promise.resolve({ ok: true, text: async () => r.stdout, json: async () => JSON.parse(r.stdout) });
      };
      $(w, `#plan-resume-${p.id}`).click();
      $(w, '#plan-stage-5').click();
      await settle();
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
// sends the pick to the engine, and Saved and the done stage come from the engine's next list alone.
test('stage 2 draws the engine\'s decision from `plan list`, and a click on B is stored by `plan pick` and shown as Saved', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'plan-chain-'));
  try {
    const made = engine(dir, 'setup', DECISION);
    assert.equal(made.status, 0, `the engine's plan start and plan step failed: ${made.stderr}`);
    const d = full();
    d.panels.rules.data.planModels = { claude: ['claude-sonnet-5-5'] };
    const w = v2({ query: '?tab=plan' }), fetch = w.fetch, picks = [];
    let lists = 0;
    w.plansReply = () => {
      const r = engine(dir, 'list');
      assert.equal(r.status, 0, `plan list failed: ${r.stderr}`);
      lists += 1;
      return { ok: true, status: 200, json: () => Promise.resolve(JSON.parse(r.stdout)) };
    };
    w.fetch = (url, opt) => {
      const m = /^api\/plans\/([0-9a-f]{12})\/pick$/.exec(url);
      if (!opt || !m) return fetch(url, opt);
      const b = JSON.parse(opt.body), r = engine(dir, 'route', url, opt.body);
      assert.equal(r.status, 0, r.stderr);
      picks.push([b.decision, b.option, r.status]);
      return Promise.resolve({ ok: r.status === 0, status: r.status === 0 ? 200 : 409, text: () => Promise.resolve(r.status === 0 ? r.stdout : r.stderr) });
    };
    deliver(w, d);
    await settle(); await settle();
    $(w, '.plan-resume-row .btn').click();
    await settle();
    assert.deepEqual(Array.from(w.document.querySelectorAll('.opt-card'), (c) => c.dataset.opt), ['A', 'B', 'C'], 'one card for each option of the decision');
    assert.deepEqual([chip(w, 'A'), chip(w, 'B'), chip(w, 'C')], [false, false, false], 'no option is chosen before a pick');
    assert.ok($(w, '#plan-next').disabled, 'Next stays shut while the decision has no choice');
    const before = lists;
    $(w, '#plan-opt-B').click();
    await settle(); await settle();
    assert.deepEqual(picks, [['D-01', 'B', 0]], 'the click is stored by plan pick under the decision\'s saved name');
    assert.ok(lists > before, 'the plan list is read again after the pick');
    assert.deepEqual([chip(w, 'A'), chip(w, 'B'), chip(w, 'C')], [false, true, false], 'the list read after the pick shows B as Saved');
    $(w, '#plan-stage-3').click();
    await settle();
    const two = $(w, '#plan-stage-2');
    assert.ok(two.classList.contains('plan-step-done'), 'the rail marks stage 2 done');
    assert.deepEqual([two.querySelector('.plan-step-num').textContent, two.querySelector('.plan-step-count').textContent], ['✓', '1/1']);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5 });
  }
});
