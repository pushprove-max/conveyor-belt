#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#3079): a generated plan mockup is untrusted HTML, and the tools that read it run none of its code.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: mockup-diff.mjs --inert ran a mockup's code (an inline <script>, an on* attribute or a local
# <script src>, each adding a button when it runs), or read no controls and no differences of the two pages. With no
# --inert (the Foreman's command for a Board issue's stored mockup, conveyor/foreman/procedures.md, A mockup issue),
# the mockup's inline and attribute code runs, as the page's does, so their buttons are in both lists; its local
# <script src> is not loaded (only in page, and the note says so). A mockup's code that reaches the child's node
# process (window.constructor.constructor) could read or write a host file, start a process or read the environment:
# its button shows each one refused. Three CLI runs: main() reads the flags, starts the child, and gives the exit code.
# A last run calls ran() with a 1 s wait, as the CLI's wait is 30 s.
t_mockupdiffinert() {
  command -v node >/dev/null || fail "node is needed to run mockup-diff.mjs"
  local d=$T/$CASE md=$SRC/../.claude/scripts/mockup-diff.mjs out rc f mods
  # Bug it catches (#3148): in a copy with no node_modules (the nightly whole test) jsdom cannot load, so the case
  # failed on `Cannot find module 'jsdom'`, not on its own claim. With no jsdom the comparison cannot run: say so, pass.
  node -e 'require.resolve("jsdom", { paths: [process.argv[1]] })' "${md%/*}" 2>/dev/null \
    || { echo "note [$CASE]: jsdom does not resolve from ${md%/*}, so the comparison is not run" >&2; return 0; }
  # The node_modules folder that holds jsdom: the child may read jsdom's packages in it, not list it (review E1).
  mods=$(node -e 'const p = require("path"); console.log(p.resolve(require.resolve("jsdom", { paths: [process.argv[1]] }), "../../.."))' "${md%/*}")
  local add="document.body.insertAdjacentHTML('beforeend', '<button>%s ran</button>');"
  # shellcheck disable=SC2059 # $add is the format: it holds no text from outside the case.
  printf "$add" local > "$d/payload.js"
  for f in mock:Cancel page:Delete; do
    # shellcheck disable=SC2059
    printf "<html><body onload=\"$add\"><h1>Plan</h1><button>Save</button><button>${f#*:}</button><script>$add</script>" attribute inline \
      > "$d/${f%%:*}.html"
    printf '%s\n' '<script src="payload.js"></script></body></html>' >> "$d/${f%%:*}.html"
  done
  rc=0; out=$(node "$md" --inert "$d/mock.html" "$d/page.html" 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "mockup-diff.mjs --inert of two pages that differ did not exit 1 (rc $rc): $out"
  ! grep -q 'ran' <<<"$out" || fail "mockup-diff.mjs --inert ran the mockup's script payload: $out"
  grep -qx '  button Save' <<<"$out" && grep -qx 'only in mockup: button Cancel' <<<"$out" \
    && grep -qx 'only in page: button Delete' <<<"$out" \
    || fail "mockup-diff.mjs --inert did not list the controls and the differences of the two pages: $out"
  rc=0; out=$(node "$md" "$d/mock.html" "$d/page.html" 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "mockup-diff.mjs with no --inert of two pages that differ did not exit 1 (rc $rc): $out"
  # Each list has the inline and attribute buttons, so the mockup's code ran as the page's did (review E3).
  [ "$(grep -cxE '  button (inline|attribute) ran' <<<"$out")" = 4 ] \
    && grep -qx "only in page: button local ran" <<<"$out" && ! grep -qE '^only in .*(inline|attribute) ran' <<<"$out" \
    && grep -qxF "note: the mockup's <script src> files did not load; a control they draw is not in the mockup's list: compare it with the mockup's source" <<<"$out" \
    || fail "mockup-diff.mjs with no --inert did not run the mockup's inline and attribute code, or loaded its <script src>: $out"
  printf '%s\n' '<body><script>const P = window.constructor.constructor("return process")(), r = [];' \
    'const t = (n, f) => { try { f(); r.push(`${n} done`); } catch (e) { r.push(`${n} ${e.code}`); } };' \
    "r.push(\`env \${Object.keys(P.env).length}\`); t('read', () => P.getBuiltinModule('fs').readFileSync('$d/page.html'));" \
    "t('write', () => P.getBuiltinModule('fs').writeFileSync('$d/written', 'x'));" \
    "t('exec', () => P.getBuiltinModule('child_process').execFileSync('true'));" \
    "t('list', () => P.getBuiltinModule('fs').readdirSync('$mods'));" \
    "document.body.insertAdjacentHTML('beforeend', \`<button>\${r.join(', ')}</button>\`);</script>" > "$d/escape.html"
  rc=0; out=$(node "$md" "$d/escape.html" "$d/page.html" 2>&1) || rc=$?
  [ "$rc" = 1 ] && grep -qx '  button env 0, read ERR_ACCESS_DENIED, write ERR_ACCESS_DENIED, exec ERR_ACCESS_DENIED, list ERR_ACCESS_DENIED' <<<"$out" \
    && [ ! -e "$d/written" ] || fail "mockup-diff.mjs ran a mockup's code with the environment, or let it read, write, run or list node_modules (rc $rc): $out"
  # Bug it catches (review E2): at the timeout the child got SIGTERM, which a mockup's code can catch, so the
  # comparison waited for it with no end. ran() is called with a 1 s wait; the outer timeout ends a run that hangs.
  # Review E4: on that bug the mockup child outlived the case, as it ignored the outer timeout's TERM. The outer
  # timeout now sends KILL to its whole process group (the child is in it), and the loop ends itself after 60 s where
  # a timeout does not signal the group.
  printf '%s\n' '<script>const P = window.constructor.constructor("return process")(); P.on("SIGTERM", () => {});' \
    'const t = Date.now(); while (Date.now() - t < 60000) {}</script>' > "$d/hang.html"
  # The paths go in the env: the module runs main() when argv[1] is its own path.
  rc=0; out=$(MD=$md HANG=$d/hang.html timeout -s KILL "$(loadlimit 30)" node --input-type=module -e 'const { ran } = await import(process.env.MD);
    try { ran(process.env.HANG, 1000); } catch (e) { console.log(e.message); }' 2>&1) || rc=$?
  [ "$rc" = 0 ] && [ "$out" = 'its scripts did not finish in 1000 ms' ] \
    || fail "ran() did not end a mockup that catches SIGTERM at its timeout (rc $rc): $out"
}

# Bug it catches (review F2 and F3 of issue 3222): mockup-diff.mjs --data answered every fetch of the page with a 404,
# so the Board's Plan page never read its plan list (GET api/plans) and drew no plan: the plan's chip and its stage
# 2 count showed `only in mockup`, and no snapshot could show the Plan page with one plan. --inert with --data gave
# only the usage line, with no command that works. The real Board page is read: the plan list is read by its scripts.
# The mockup draws its controls in a script, as an approved mockup does.
# Two CLI runs: main() reads the flags, and its exit code and output are the behaviour.
t_mockupdiffplanlist() {
  command -v node >/dev/null || fail "node is needed to run mockup-diff.mjs"
  local d=$T/$CASE md=$SRC/../.claude/scripts/mockup-diff.mjs b=$SRC/../.claude/dashboard/index.html out rc mine
  node -e 'require.resolve("jsdom", { paths: [process.argv[1]] })' "${md%/*}" 2>/dev/null \
    || { echo "note [$CASE]: jsdom does not resolve from ${md%/*}, so the comparison is not run" >&2; return 0; }
  printf '%s\n' '{"panels": {"rules": {"error": null, "data": {"repo": "sample", "repos": ["sample"]}}},' \
    '"api": {"api/plans": [{"id": "0123456789ab", "planRev": 1, "cli": "claude", "model": "claude-opus-5-5", "effort": "high",' \
    '"state": "done", "run": 1, "created": "2026-12-08T05:00:00Z", "saved": {}}]}}' > "$d/snap.json" \
    && printf '%s' '<body><script>document.body.innerHTML = `<h2>Plan</h2><span class="chip">0123456789ab</span>' \
      '<button>2 Decisions 0/0 decided</button><button>GitHub issue not read</button>' \
      '<button>${1 ? "Minimize" : "Expand chat"}</button><button>Send</button>`;</script>' > "$d/mock.html" || fail "the case's files"
  rc=0; out=$(node "$md" "$d/mock.html" "$b?tab=plan" --data "$d/snap.json" 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "mockup-diff.mjs --data of the Board's Plan page did not exit 1 for its extra controls (rc $rc): $out"
  ! grep -E '^(only in mockup|order):' <<<"$out" \
    || fail "mockup-diff.mjs --data with one plan in the snapshot's api/plans did not draw that plan's chip, stage, source and chat controls: $out"
  # Bug it catches (F1 of #3222's follow-up): the mockup was read inert, so the controls its script draws were in no
  # list and a page with none of them showed no difference.
  mine=$(sed -n '1,/^page /p' <<<"$out")
  grep -qx '  button Minimize' <<<"$mine" && ! grep -qx 'only in page: button Minimize' <<<"$out" \
    || fail "mockup-diff.mjs did not list the Minimize button the mockup's script draws: $out"
  rc=0; out=$(node "$md" --inert "$d/mock.html" "$b" --data "$d/snap.json" 2>&1) || rc=$?
  [ "$rc" = 2 ] && grep -qF "run mockup-diff.mjs $d/mock.html $b --data $d/snap.json (with no --inert)" <<<"$out" \
    || fail "mockup-diff.mjs --inert with --data did not name the command with no --inert (rc $rc): $out"
}

# Bug it catches (F1 of #3268's follow-up): a snapshot's api object took only api/ paths, so it could not hold the
# plan's mockup source (GET plan/mockup?…&source=1, parts/plan-mockup.js fetchDoc), and stage 5's Mockup control map
# never drew its rows: each `@k` chip of the map showed `only in mockup`. The snapshot's plan/mockup text is served as
# text/plain, as the host serves it. One CLI run: main() reads the snapshot and the real Board page reads the source.
t_mockupdiffplanmockup() {
  command -v node >/dev/null || fail "node is needed to run mockup-diff.mjs"
  local d=$T/$CASE md=$SRC/../.claude/scripts/mockup-diff.mjs b=$SRC/../.claude/dashboard/index.html out rc page
  node -e 'require.resolve("jsdom", { paths: [process.argv[1]] })' "${md%/*}" 2>/dev/null \
    || { echo "note [$CASE]: jsdom does not resolve from ${md%/*}, so the comparison is not run" >&2; return 0; }
  printf '%s\n' '{"panels": {"rules": {"error": null, "data": {"repo": "sample", "repos": ["sample"]}}},' \
    '"api": {"plan/mockup": "<button>Go</button>\n", "api/plans": [{"id": "0123456789ab", "planRev": 3, "cli": "claude",' \
    '"model": "claude-opus-5-5", "effort": "high", "state": "done", "run": 1, "created": "2026-12-08T05:00:00Z", "decisions": [],' \
    '"saved": {"decision": true, "mockup": true, "review": true, "filed": false},' \
    '"mockups": [{"name": "v1", "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],' \
    '"batch": [{"at": 1, "title": "Storage", "body": "## Done when\n- It is kept.", "ui": false, "mockupLines": null,' \
    '"seen": "none", "section": null, "approved": false, "benefit": "ok"},' \
    '{"at": 2, "title": "Plan view", "body": "## What customers or staff will see\nA view.\n\nMockup lines: M1-1\n\n## Done when\n- It shows.",' \
    '"ui": true, "mockupLines": "Mockup lines: M1-1", "seen": "change", "section": "A view.", "approved": false, "benefit": "ok"}]}]}}' \
    > "$d/snap.json" \
    && printf '%s' '<body><button>Go</button><span class="chip">@2</span></body>' > "$d/mock.html" || fail "the case's files"
  rc=0; out=$(node "$md" "$d/mock.html" "$b?tab=plan" --data "$d/snap.json" --page-click '5 File held issues' 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "mockup-diff.mjs --data of the Board's Plan stage 5 did not exit 1 for its extra controls (rc $rc): $out"
  page=$(sed -n '/^page /,$p' <<<"$out")
  grep -qx '  chip @2' <<<"$page" && ! grep -qx 'only in mockup: chip @2' <<<"$out" \
    || fail "mockup-diff.mjs --data with the snapshot's plan/mockup source did not draw the control map's @2 chip: $out"
}

# Bug it catches (F1 of #3223's follow-up): the approved mockup and the Board's Plan page both open on stage 1 and draw
# the Review controls (stage 4) only on a click, and mockup-diff.mjs could not click, so no run compared them: the
# evidence showed the Start plan stage. --mockup-click and --page-click open stage 4 in each, so its Accept, Decline
# and Defer buttons are in both lists. The real Board page is read: its stage buttons and their clicks are the page's.
# Two CLI runs: main() reads the flags and the mockup's clicks run in ran()'s child; the second clicks a disabled control.
t_mockupdiffclick() {
  command -v node >/dev/null || fail "node is needed to run mockup-diff.mjs"
  local d=$T/$CASE md=$SRC/../.claude/scripts/mockup-diff.mjs b=$SRC/../.claude/dashboard/index.html out rc mine page
  node -e 'require.resolve("jsdom", { paths: [process.argv[1]] })' "${md%/*}" 2>/dev/null \
    || { echo "note [$CASE]: jsdom does not resolve from ${md%/*}, so the comparison is not run" >&2; return 0; }
  printf '%s\n' '{"panels": {"rules": {"error": null, "data": {"repo": "sample", "repos": ["sample"]}}},' \
    '"api": {"api/plans": [{"id": "0123456789ab", "planRev": 3, "cli": "claude", "model": "claude-opus-5-5", "effort": "high",' \
    '"state": "done", "run": 2, "created": "2026-12-08T05:00:00Z", "decisions": [],' \
    '"saved": {"decision": true, "mockup": true, "review": true, "filed": false},' \
    '"mockups": [{"name": "v1", "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],' \
    '"round": {"round": 1, "state": "done", "stale": false, "key": {"commitSha": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",' \
    '"planRev": 3, "artifactManifestSha": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},' \
    '"seats": [{"seat": 1, "role": "reviewer", "cli": "codex", "model": "gpt-6.1-sol", "effort": "low", "lens": "architecture", "status": "ok", "reason": null}],' \
    '"findings": [{"id": "F1", "seat": 1, "severity": "P0", "title": "Decline keeps no reason", "quotes": [], "quoteMatch": "none",' \
    '"verdict": "valid", "consensus": {"raised": 1, "of": 1}, "disposition": null}]}}]}}' > "$d/snap.json" \
    && printf '%s' '<body><script>let open = false, stage = 1; const draw = () => { document.body.innerHTML = stage === 4' \
      ' ? `<h2>4. Review plan</h2><button>Accept into plan</button><button>Decline with reason</button><button>Defer</button>`' \
      ' : `<h2>1. Start plan</h2><button>Open example</button><button ${open ? "" : "disabled"}>4 Review plan</button>`; };' \
      ' document.addEventListener("click", (e) => { const t = e.target.textContent;' \
      ' if (t === "Open example") open = true; if (t === "4 Review plan") stage = 4; draw(); }); draw();</script>' > "$d/mock.html" \
    || fail "the case's files"
  rc=0; out=$(node "$md" "$d/mock.html" "$b?tab=plan" --data "$d/snap.json" --mockup-click 'Open example' \
    --mockup-click '4 Review plan' --page-click '✓ Review plan' 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "mockup-diff.mjs with clicks of the Board's Plan page did not exit 1 for its extra controls (rc $rc): $out"
  mine=$(sed -n '1,/^page /p' <<<"$out") page=$(sed -n '/^page /,$p' <<<"$out")
  for f in 'heading 4. Review plan' 'button Accept into plan' 'button Decline with reason' 'button Defer'; do
    grep -qx "  $f" <<<"$mine" && grep -qx "  $f" <<<"$page" || fail "the clicks did not open stage 4's $f in both lists: $out"
  done
  ! grep -E '^(only in mockup|order):' <<<"$out" || fail "the clicked mockup's Review controls were not matched in the page: $out"
  # A label that names no control it can click (here one still disabled with no Open example click) is refused, never skipped.
  rc=0; out=$(node "$md" "$d/mock.html" "$b?tab=plan" --data "$d/snap.json" --mockup-click '4 Review plan' 2>&1) || rc=$?
  [ "$rc" = 2 ] && grep -qF -- '--mockup-click "4 Review plan": only a disabled control of the mockup' <<<"$out" \
    || fail "mockup-diff.mjs did not refuse a click on a disabled control (rc $rc): $out"
}

# Bug it catches (F2 of #3266's follow-up): D7's comparison of the approved mockup with the Board's Plan page with a
# live plan listed the Decisions stage button in one list only: the mockup's button reads "2 Decisions Choose options"
# (its caption before a plan opens) and the Board's "2 Decisions 1/2 decided" (its live count). By the owner's ruling
# a stage button is compared by its number and name only, on both pages. The mockup here is the approved mockup's
# stage button (its M2342-2346: number, name and caption, each in an element of its own), read with no click, as the
# reported command did. One CLI run: the real Board page is read with the snapshot, and its stage bar is drawn by the
# page's own scripts, which a direct call of found() cannot show.
t_mockupdiffstepline() {
  command -v node >/dev/null || fail "node is needed to run mockup-diff.mjs"
  local d=$T/$CASE md=$SRC/../.claude/scripts/mockup-diff.mjs b=$SRC/../.claude/dashboard/index.html out rc mine page
  node -e 'require.resolve("jsdom", { paths: [process.argv[1]] })' "${md%/*}" 2>/dev/null \
    || { echo "note [$CASE]: jsdom does not resolve from ${md%/*}, so the comparison is not run" >&2; return 0; }
  printf '%s\n' '{"panels": {"rules": {"error": null, "data": {"repo": "sample", "repos": ["sample"]}}},' \
    '"api": {"api/plans": [{"id": "0123456789ab", "planRev": 1, "cli": "claude", "model": "claude-opus-5-5", "effort": "high",' \
    '"state": "done", "run": 1, "created": "2026-12-08T05:00:00Z",' \
    '"saved": {"decision": false, "mockup": false, "review": false, "filed": false}, "decisions": [' \
    '{"id": "D-01", "title": "Store", "options": [{"id": "A", "name": "File"}, {"id": "B", "name": "Table"}], "chosen": "A"},' \
    '{"id": "D-02", "title": "Layout", "options": [{"id": "A", "name": "Rows"}, {"id": "B", "name": "Grid"}]}]}]}}' > "$d/snap.json" \
    && printf '%s' '<body><button type="button" class="step-btn" data-stage="2"><span class="step-num">2</span>' \
      '<div><div>Decisions</div><div class="muted">Choose options</div></div></button></body>' > "$d/mock.html" \
    || fail "the case's files"
  rc=0; out=$(node "$md" "$d/mock.html" "$b?tab=plan&dock=closed" --data "$d/snap.json" 2>&1) || rc=$?
  [ "$rc" = 1 ] || fail "mockup-diff.mjs of the Board's Plan page with a live plan did not exit 1 for its extra controls (rc $rc): $out"
  mine=$(sed -n '1,/^page /p' <<<"$out") page=$(sed -n '/^page /,$p' <<<"$out")
  grep -qx '  button 2 Decisions' <<<"$mine" && grep -qx '  button 2 Decisions' <<<"$page" \
    && ! grep -E '^only in (mockup|page): button 2 Decisions' <<<"$out" \
    || fail "the Decisions stage button was not compared by its number and name alone: $out"
}
