#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Real producer-to-consumer contract tests (engine side):
# 1. watch_jq.py PROBLEMS (+ watch_record.py Record.stillblocked() + watch_conveyor.py wake()) -> foreman/lib.sh pending_fresh().
# 2. tools/ssotaudit.py + tools/ssotaudit_gate.py check_judge_output() -> lib/codeaudit-batch.sh ca_batchplan().
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ssot.sh"

# An unknown audit could be stopped, filed without a hold check or left unmarked.
t_auditunknown() {
  setup '[]'
  local id=abcdef012345 ta=$ST/testactions out rc=0
  mkdir -p "$ta" && jq -n --arg id "$id" '{id:$id,action:"unknown-audit",state:"queued"}' > "$ta/$id.json" || fail "seed unknown audit"
  out=$(loop testaction stop "$id" 2>&1) || rc=$?
  [ "$rc" = 2 ] && [[ $out == *unknown-audit* ]] && jq -e '.state == "queued"' "$ta/$id.json" >/dev/null \
    || fail "testaction stop did not refuse unknown-audit ($rc): $out"
  fx_in '. "'"$SRC"'/lib/suiteplan.sh" && . "'"$SRC"'/lib/codeaudit.sh" || exit 1
    ca_spec ssot-audit || exit 1
    spfileheld unknown-audit "[]"; [ "$?" = 2 ] || exit 3
    spfilemark unknown-audit abcdef012345 1 audit "#1" "{}"; [ "$?" = 2 ] || exit 4
    taqueue'
  [ "$RC" = 0 ] || fail "unknown audit hold (3), mark (4) or queue failed ($RC): $(cat "$T/$CASE/run.out")"
  jq -e '.state == "failed" and (.reason | contains("unknown-audit"))' "$ta/$id.json" >/dev/null \
    || fail "queue treated an unknown audit as an ordinary test: $(cat "$ta/$id.json")"
}

# A suffix match must not let an unregistered audit use the SSOT store.
t_auditregistry() {
  (
    . "$SRC/lib/codeaudit.sh" || exit 1
    ca_is_audit ssot-audit && ca_spec ssot-audit || exit 1
    ! ca_is_audit unknown-audit && ! ca_spec unknown-audit
  ) || fail "audit registry rejected SSOT or accepted unknown-audit"
}

# Bug it catches: wake lines produced by watch_jq.py PROBLEMS (noloop, blocked, waiting) and watch_record.py
# stillblocked() drifted from foreman/lib.sh pending_fresh()'s regexes, so cleared wakes were relayed stale or active
# wakes were silently dropped against live health JSON.
t_watchpendingroundtrip() {
  local fd=$T/$CASE/fd cfg=$T/$CASE/cfg main=$T/$CASE/alpha wake_file=$T/$CASE/fd/pending/20261219T100000Z-1-a.wake
  local wake_out health_file=$T/$CASE/health kept
  mkdir -p "$fd/pending" "$cfg/conveyor" "$main/.conveyor" || fail "contract fixture dirs"
  echo '{}' > "$main/.conveyor/project.json" || fail "contract project.json"
  jq -n --arg m "$main" '{records: [{repo: "alpha", main: $m}]}' > "$cfg/conveyor/host.json" || fail "contract host.json"

  # Produce the real wake text using watch_jq.py, watch_record.py, and watch_conveyor.py.
  wake_out=$(PYTHONPATH="$SRC${PYTHONPATH:+:$PYTHONPATH}" python3 - "$SRC" "$fd" "$main" <<'PY'
import calendar, json, os, sys
src, fd, main = sys.argv[1:]
sys.path.insert(0, src)
from pylib.foreman import common, watch_conveyor, watch_jq, watch_record as R
T = "2026-12-19T08:00:00Z"
NOW = calendar.timegm((2026, 12, 19, 9, 30, 0))
common.FD = fd
R.SEEN = os.path.join(fd, "conveyor-reported.txt")
R.HELDF = os.path.join(fd, "conveyor-held.txt")
R.KINDS = os.path.join(os.path.dirname(src), ".claude", "scripts", "dashboard_needs.json")
R.PROBLEMS = watch_jq.problems()
with open(R.SEEN, "w", encoding="utf-8") as fh:
    fh.write("alpha/blocked:c1\n")
snap = json.dumps({
    "belt": [{"card": "c-active", "issue": 9, "step": "build", "landed": False}],
    "queue": {"next": []},
    "recordsNewer": False,
    "controlNewer": False,
    "health": {
        "loop": False,
        "gh": True,
        "state": "paused by daily limit ($50/$50)",
        "dayEnds": "2026-12-20T05:00:00Z",
        "blocked": [{"card": "c1", "issue": 7, "since": T, "reason": "the changed tests failed"}],
        "waiting": [{"card": "c2", "issue": 8, "since": T, "reason": "yes: schema change"}],
        "stuck": [],
        "unpushed": [],
        "time": "2026-12-19T09:30:00Z",
        "pushFailingSince": None,
    },
})
rc, lines = R.problems(snap, "--argjson", "push", "600", "--argjson", "now", str(NOW), "--argjson", "poll", "60",
                       "--argjson", "await", "[]", "--argjson", "kept", "[]", "--argjson", "owed", "[]",
                       "--argjson", "hist", "[null]", "--slurpfile", "kinds", R.KINDS)
assert rc == 0, lines
rec = R.Record("alpha", main, NOW, "[]")
rec.cur = [ln for ln in lines if ln]
with open(rec.blockf, "w", encoding="utf-8") as fh:
    fh.write(f"c1\t{T}\t{NOW - 3600}\n")
rec.stillblocked()
rows = [f"alpha\t{ln}" for ln in rec.cur]
sys.stdout.write(watch_conveyor.wake(rows))
PY
  ) || fail "real watch_jq producer failed: $wake_out"

  for needle in "alpha: no loop is running, and the daily limit pauses picks" \
                "alpha: #7 is blocked since 2026-12-19T08:00:00Z: the changed tests failed" \
                "alpha: #7 has been blocked for 1h30m (since 2026-12-19T08:00:00Z): the changed tests failed" \
                "alpha: #8 needs the owner's yes since 2026-12-19T08:00:00Z: yes: schema change"; do
    grep -Fq -- "$needle" <<<"$wake_out" || fail "producer output missing '$needle': $wake_out"
  done

  # Active health: all 4 wake lines stay intact.
  cat > "$health_file" <<'EOF'
{"loop":false,"blocked":[{"card":"c1","issue":7,"since":"2026-12-19T08:00:00Z","reason":"the changed tests failed"}],"waiting":[{"card":"c2","issue":8,"since":"2026-12-19T08:00:00Z","reason":"yes: schema change"}]}
EOF
  printf '%s\n' "$wake_out" > "$wake_file" || fail "write active wake"
  (export XDG_CONFIG_HOME=$cfg CONVEYOR_FOREMAN_DIR=$fd CONVEYOR_MAIN=$main
   export CONVEYOR_FOREMAN_ASK="[ \"\$CONVEYOR_CMD\" = health ] || exit 3; cat $health_file"
   . "$SRC/foreman/lib.sh" && pending_fresh) || fail "pending_fresh active failed"
  kept=$(cat "$wake_file" 2>/dev/null) || fail "active wake unexpectedly removed"
  [ "$kept" = "$wake_out" ] || fail "active wake altered by pending_fresh: got '$kept', want '$wake_out'"

  # Partial clear: loop=true and c1 unblocked, c2 still waiting -> only waiting stays in header and body.
  cat > "$health_file" <<'EOF'
{"loop":true,"blocked":[],"waiting":[{"card":"c2","issue":8,"since":"2026-12-19T08:00:00Z","reason":"yes: schema change"}]}
EOF
  printf '%s\n' "$wake_out" > "$wake_file" || fail "write partial wake"
  (export XDG_CONFIG_HOME=$cfg CONVEYOR_FOREMAN_DIR=$fd CONVEYOR_MAIN=$main
   export CONVEYOR_FOREMAN_ASK="[ \"\$CONVEYOR_CMD\" = health ] || exit 3; cat $health_file"
   . "$SRC/foreman/lib.sh" && pending_fresh) || fail "pending_fresh partial failed"
  kept=$(cat "$wake_file" 2>/dev/null) || fail "partial wake unexpectedly removed"
  [ "$kept" = "$(printf '%s\n%s' "Conveyor: alpha: needs the owner's yes: #8" "alpha: #8 needs the owner's yes since 2026-12-19T08:00:00Z: yes: schema change")" ] \
    || fail "partial clear kept cleared lines or broke header: $kept"

  # Full clear: loop=true, blocked=[], waiting=[] -> entire wake file removed.
  echo '{"loop":true,"blocked":[],"waiting":[]}' > "$health_file" || fail "write clear health"
  printf '%s\n' "$wake_out" > "$wake_file" || fail "write full-clear wake"
  (export XDG_CONFIG_HOME=$cfg CONVEYOR_FOREMAN_DIR=$fd CONVEYOR_MAIN=$main
   export CONVEYOR_FOREMAN_ASK="[ \"\$CONVEYOR_CMD\" = health ] || exit 3; cat $health_file"
   . "$SRC/foreman/lib.sh" && pending_fresh) || fail "pending_fresh clear failed"
  [ ! -e "$wake_file" ] || fail "fully cleared wake was not removed: $(cat "$wake_file")"
}

# Bug it catches (#3789): ca_batchplan() dropped `:startLine-endLine` or drifted from the JSON shape emitted by
# tools/ssotaudit_gate.py check_judge_output() (canonical/copy locations and card bodies).
t_ssotgatebatchplan() {
  setup '[]'
  local pid_dup pid_const sha dossier=$T/$CASE/dossier.json judge_txt=$T/$CASE/judge.txt gate_json=$T/$CASE/gate.json
  pid_dup=$(ssot_seed_dup) && [ -n "$pid_dup" ] || fail "missing helper pairId"
  printf 'RETRY_WINDOW = 30\n' >> "$R/src/a.py" || fail "append a.py constant"
  printf 'RETRY_WINDOW = 60\n' >> "$R/src/b.py" || fail "append b.py constant"
  git -C "$R" add src && git -C "$R" commit -qm 'add diverged contract line' || fail "commit contract"
  sha=$(git -C "$R" rev-parse HEAD)
  python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha "$sha" --project "$(basename "$R")" > "$dossier" || fail "ssotaudit.py dossier"
  pid_const=$(jq -r 'first(.candidates[] | select(.kind == "diverged-contract") | .pairIds[0])' "$dossier")
  [ -n "$pid_const" ] && [ "$pid_const" != null ] || fail "missing contract pairId"

  printf '%s\n\n%s\n' "$(ssot_valid_block "$pid_dup")" "$(ssot_contract_block "$pid_const" 8 RETRY_WINDOW)" > "$judge_txt" || fail "write judge text"
  python3 - "$SRC/tools" "$R" "$sha" "$dossier" "$judge_txt" > "$gate_json" <<'PY' || fail "ssotaudit_gate.py failed"
import sys
sys.path.insert(0, sys.argv[1])
import ssotaudit_gate
sys.stdout.write(ssotaudit_gate.check_judge_output(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]))
PY

  jq -e '(.findings | length) == 2 and (.cards | length) == 2 and (.skipped | length) == 0' "$gate_json" >/dev/null \
    || fail "unexpected gate output: $(cat "$gate_json")"

  tune '.labels.areaPaths = {paths: {"src/": "area:src"}, other: "area:other"}' || fail "set areaPaths"
  jq -c --arg sha "$sha" '{id: "abcdef012345", action: "ssot-audit", state: "done", commit: $sha, findings: .findings, cards: .cards}' "$gate_json" > "$T/$CASE/rec.json" || fail "write rec.json"
  jq -c '{todo: [.cards[] | {n, wave: 1, pairId, title, body, kind, condition, fix, lintGuard}]}' "$gate_json" > "$T/$CASE/plan.json" || fail "write plan.json"
  fx_in '
    . "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    ca_batchplan "abcdef012345" "$(cat "'"$T/$CASE/rec.json"'")" "$(cat "'"$T/$CASE/plan.json"'")" "{\"rules\":{\"batchsize\":10}}"
  '
  [ "$RC" = 0 ] || fail "ca_batchplan failed ($RC): $(cat "$T/$CASE/run.out")"
  jq -e 'length == 1 and .[0].area == "area:src" and (.[0].cardNums == [1, 2])
    and (.[0].body | contains("- Canonical: `src/a.py:1-7` (`normalize_slug`)"))
    and (.[0].body | contains("- Copy: `src/b.py:1-7` (`make_slug`)"))
    and (.[0].body | contains("- Canonical: `src/a.py:8` (`RETRY_WINDOW`)"))
    and (.[0].body | contains("- Copy: `src/b.py:8` (`RETRY_WINDOW`)"))
    and (.[0].body | contains("- F1: src/b.py imports and calls normalize_slug from src/a.py."))
    and (.[0].body | contains("- F2: src/b.py imports RETRY_WINDOW from src/a.py."))' "$T/$CASE/run.out" >/dev/null \
    || fail "ca_batchplan output missing verified line ranges or Done-when items: $(cat "$T/$CASE/run.out")"
}
