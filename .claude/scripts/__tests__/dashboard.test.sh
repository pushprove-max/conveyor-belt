#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# The collector of the Conveyor dashboard (dashboard.sh). The page is what the owner reads instead of asking, so the
# data must never lie: every panel's part is cut from the same answers, a source that was not read is null with its
# reason (never a 0 or an empty list that reads as measured), a host that did not answer is said to be unreachable,
# and a sum with an unpriced step in it is unknown, never the sum of the priced part.
# This file has the data contract and the host's one-off reads (contract, history, historyserver, work, older,
# donewhen, shot, excerpts, bench, digest), and the host's price notes in a Foreman's folder (pricenotes); dashboard-cards.test.sh, dashboard-local.test.sh and dashboard-service.test.sh have the others.
set -euo pipefail
# CONVEYOR_SHELL_TEST_CASE=<part>[,<part>] runs only those parts (each part's `) & started <part>` line below), as the
# coverage map selects them (.conveyor/test-changed.sh, issue 527); an unknown name exits 2. Unset, every part runs.
PARTSEL=${CONVEYOR_SHELL_TEST_CASE:-}; PARTSEL=${PARTSEL//,/ }; unset CONVEYOR_SHELL_TEST_CASE
for p in $PARTSEL; do grep -qxF ") & started $p" "$0" || { echo "unknown part $p" >&2; exit 2; }; done
# This file's own touch -d and stat -c are GNU calls: on macOS they run Homebrew's, as Conveyor's do (portable.sh).
. "$(dirname "$0")/../../../conveyor/lib/portable.sh"; p_tools
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$(dirname "$0")/../../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
. "$(dirname "$0")/../../../conveyor/tests/wait.sh"

SOURCE=$(git rev-parse --show-toplevel)
DASH=$SOURCE/.claude/scripts/dashboard.sh
DECIDE=$SOURCE/.claude/scripts/decision.sh
VIEW=$SOURCE/.claude/dashboard
TOP=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/dashboard-test.XXXXXX)" && pwd -P) # physical spelling: on the Mac the temp folder is a link (/tmp to /private/tmp)
trap 'chmod -R u+w "$TOP" 2>/dev/null; rm -rf "$TOP"' EXIT
# The host file is XDG_CONFIG_HOME's when it is set, ahead of the test's HOME: an inherited one is the owner's real host.
unset XDG_CONFIG_HOME
fail() { echo "FAIL: $*" >&2; exit 1; }
# The page server runs on the Board's own virtualenv (conveyor.sh setup fills it). Every run below has the test's
# HOME, so XDG_DATA_HOME names where the real one is, for dashboard.sh and for this file's own calls.
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || fail "the Board's virtualenv $PY lacks its packages: run conveyor.sh setup"
REALPY=$(command -v python3) # the python3 a collect runs, for the stub setup writes

# The parts below run side by side ( fresh <part>; ... ) &, so the file takes its slowest part's time, not their sum.
# fresh <part> -- the part's own folder ($T, under $TOP), checkout, host file, stubs and dashboard folder, set up as
# every part begins. A part PARTSEL leaves out ends here, passed.
fresh() {
[ -z "$PARTSEL" ] || [[ " $PARTSEL " == *" $1 "* ]] || exit 0
setup "$1"
}
# A long part runs its stretches that need no state of one another side by side too: each `( setup <part>-<n>; ... ) &
# PIECES+=($!)` has a folder of its own, set up as fresh's, and the part ends with `pieces`, failed when one failed.
PIECES=()
pieces() {
  local p bad=0
  for p in "${PIECES[@]}"; do wait "$p" || bad=1; done
  [ "$bad" -eq 0 ] || fail "a piece of this part failed (its FAIL line is above)"
}
# setup <folder> -- the folder $TOP/<folder> and all in it, as above.
setup() {
T=$TOP/$1; mkdir -p "$T"
# The limit read also walks the review sessions' Codex folder; without this a collect reads the owner's real spend.
export CONVEYOR_CODEX_REVIEW_HOME=$T/codex-review
MAIN=$T/main WS=$T/ws SCR=$T/scratch OUT=$T/out BIN=$T/bin
# Share only the Board's virtualenv. Each part needs its own Foreman registry.
XDG_DATA_HOME=$T/data
mkdir -p "$XDG_DATA_HOME/conveyor"
ln -s "${PY%/bin/python3}" "$XDG_DATA_HOME/conveyor/board-venv"
mkdir -p "$MAIN/.claude/metrics" "$MAIN/conveyor" "$WS" "$SCR" "$BIN" "$T/userhome"
git -C "$MAIN" init -q -b main
g() { git -C "$MAIN" -c user.email=t@t -c user.name=t "$@"; }
g commit -q --allow-empty -m "feat: base commit"
# Each project's decision ledger is where the host file's record names it on this machine; sample's has no decision
# yet. The Board's own checkout holds a ledger too, whose decision must never reach the page. widgetshop's path holds a
# backslash: the Board opens the path the host file names, character for character (it once doubled it).
PPL=$T/ledgers/sample/decisions.jsonl WSL=$T/ledgers/widget\\shop/decisions.jsonl
mkdir -p "${PPL%/*}" "${WSL%/*}"; : > "$PPL"
stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$BIN/$1"; chmod +x "$BIN/$1"; }
# The usage limit and accounts read (dashboard_limit.py, three Python starts a collect, some 40% of its CPU) fails
# at once here, so the limit part is "could not be built" and every other python3 call runs the real one. A part that
# checks the limit, the accounts or the session cost calls limit_read first, and its collects read them for real.
stub python3 'case "${1-}" in */dashboard_limit.py) exit 1 ;; esac; exec '"$(printf %q "$REALPY")"' "$@"'
limit_read() { rm -f "$BIN/python3"; }

# Conveyor's host: two records on one machine, reached over ssh. The ssh stub records its arguments and answers
# with $T/ssh-out, $T/ssh-err and the exit code in $T/ssh-rc, so no test opens a connection. The host's accounts
# read is answered with $T/ssh-accounts (nothing when there is none). The snapshot read starts with the host's clock.
# The first record names its two lanes' folders on this machine, neither in the worktrees folder ($WS) nor named as
# that folder's lanes were (the research lane's under the home folder, written ~/); the second names no lane.
FL=$T/lanes/main-fast-lane RSL=$T/userhome/lanes/main-research
jq -cn --arg l "$PPL" --arg f "$FL" '{host: "devbox", ssh: "user@devbox", main: "/srv/main",
  records: [{repo: "sample", main: "/srv/main", ledger: $l, lanes: {fast: {worktree: $f}, research: {worktree: "~/lanes/main-research"}}},
    {repo: "widgetshop", main: "/srv/cd"}]}' > "$MAIN/conveyor/host.json"
stub ssh 'case "$*" in *"dashboard_limit.py accounts"*) printf "%s\n" "$*" >> "'"$T"'/ssh-accounts-calls"; cat "'"$T"'/ssh-accounts" 2>/dev/null; exit 0 ;; *"outside-cost.json"*) exit 0 ;; esac
printf "%s\n" "$*" >> "'"$T"'/ssh-calls"
case "$*" in *" date +%s && "*) date +%s ;; esac
cat "'"$T"'/ssh-out" 2>/dev/null
[ ! -s "'"$T"'/ssh-err" ] || cat "'"$T"'/ssh-err" >&2
exit "$(cat "'"$T"'/ssh-rc" 2>/dev/null || echo 0)"'

ago() { date -u -d "-$1 seconds" +%Y-%m-%dT%H:%M:%SZ; }
NOWISO=$(ago 0)
# The snapshots' day, taken once like NOWISO. Bug caught (issue 363): each snapshot and the check of the day it gave
# read the clock on their own, so a run that went past midnight failed "nothing landed is an empty list for today".
DAY=$(date +%F)
# snap [<overrides>] -- one record's snapshot as conveyor.sh prints it: empty and healthy unless overridden.
snap() {
  local o=${1:-}; [ -n "$o" ] || o='{}'
  jq -cn --arg day "$DAY" --arg now "$NOWISO" --argjson o "$o" '
    {time: $now, day: $day, needsYou: {waiting: [], blocked: [], before: []}, belt: [], queue: {next: []}, landed: [], landedCount: 0,
     health: {time: $now, loop: true, newest: $now, blocked: [], waiting: [], stuck: [], unpushed: [], pushError: null, pushFailingSince: null,
              gh: true, ghReached: false, diskFreeKb: 500000000, builderCap: 3, models: {claude: "claude-x", codex: "gpt-x"}},
     cost: {today: 0, week: 0, perLanded: null, landedAfter: {"1": 0, "2": 0, "3": 0, more: 0}, unpricedSteps: 0, cards: []}} * $o'
}
# answer <snapshot 1> <origin 1> <pushed epoch 1> <snapshot 2> <origin 2> <pushed epoch 2> -- what the
# host prints for the collector's one command: three lines a record, then the end marker.
answer() {
  printf '%s\n%s\n%s\n%s\n%s\n%s\n@@end\n' "$1" "$2" "$3" "$4" "$5" "$6" > "$T/ssh-out"
  echo 0 > "$T/ssh-rc"; : > "$T/ssh-err"
}
# An ssh remote, its host apart: written out, git@<host> is an email hit of conveyor/privacy/check.sh.
GH=github.com
# C_URL ends in /, an origin ghslug() (conveyor/lib/ghremote.sh) reads: the collector must read it too.
P_URL=git@$GH:example/sample-project.git C_URL=https://github.com/example/WidgetShop/
quiet() { answer "$(snap)" "$P_URL" 1794000000 "$(snap)" "$C_URL" 0; }

# A collect in the same second as the last one would be answered from that cycle's own request cache: a cache is
# reused only by a collect stamped with its `cycle`. So wait out that second, and only when a cache has one: waiting out
# every collect's end second cost some 25 s a run, most of it before the test has written any transcript.
new_cycle() {
  local c; c=$({ cat "$OUT"/cache/*-requests.json 2>/dev/null || :; } | jq -s 'map(.cycle? | numbers) | max // empty | floor')
  while [ -n "$c" ] && [ "$(date +%s)" = "$c" ]; do sleep 0.1; done
}
# One collect, bounded: a hang fails here, naming the line, instead of running into the file's budget.
run() {
  local rc=0
  new_cycle
  env -u CONVEYOR_HOOK_FIRE_LOG -u CODEX_HOME HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" \
    CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" CONVEYOR_DASHBOARD_DIR="$OUT" \
    "$@" timeout "$(loadlimit 120)" bash "$DASH" || rc=$?
  [ "$rc" -ne 124 ] || fail "HUNG: a collect ran past $(loadlimit 120) s (120 s times the load factor $CASE_LOAD) (line ${BASH_LINENO[0]})"
  [ "$rc" -eq 0 ] || fail "dashboard.sh exited $rc (line ${BASH_LINENO[0]})"
}
D=$OUT/data.js
}
json() { sed -e '1s/^window\.DASH = //' -e '$s/;$//' "$D"; }
q() { json | jq -e "$1" >/dev/null || fail "$2 (jq: $1; data: $(json | jq -c '.panels' | cut -c1-1500))"; }
PARTS=()
started() { PARTS+=("$1:$!"); } # <part>, after its ( ... ) &

# Its four pieces (the panels, the accounts, the limit panel's reading, the live feed) side by side: one after another,
# their 11 collects and 2 publishes took some 8 s, the most of any part. The panels and the live feed check no usage
# reading (the live feed writes the one it checks), so they keep the stub and their collects skip the slow read.
( fresh contract
(
# --- the data contract: one part per panel of the page, under the panel's id ---
quiet
# A Claude-only scan hid newer Codex work. Taking Codex unconditionally hides newer Claude work.
rollouts=$T/userhome/.codex/sessions/2026/01/01
mkdir -p "$rollouts"
for worktree in "$FL" "$RSL"; do
  g worktree add -q --detach "$worktree"
  project=$T/userhome/.claude/projects/${worktree//[^a-zA-Z0-9]/-}
  mkdir -p "$project"
  echo '{"type":"user","message":{"content":"Claude work"}}' > "$project/run.jsonl"
  rollout=$rollouts/rollout-${worktree##*/}.jsonl
  jq -cn --arg cwd "$worktree" --arg at "$NOWISO" '
    {type:"session_meta", timestamp:$at, payload:{cwd:$cwd}},
    {type:"event_msg", payload:{type:"user_message", message:"Codex work"}}' > "$rollout"
  if [ "$worktree" = "$FL" ]; then touch -t 202601010000 "$rollout"
  else touch -t 202601010000 "$project/run.jsonl"; fi
done
run
q '.panels.lanes.data.records[0] | .fast.run.topic == "Claude work" and .fast.run.cli == "claude"
  and .research.run.topic == "Codex work" and .research.run.cli == "codex"' "each lane must show the CLI and topic of its newest session"
grep -qF 'window.DASH = ' <<<"$(head -c 14 "$D")" || fail "data.js must assign window.DASH"
q '(.updatedAt | fromdateiso8601) > 0' "the snapshot carries when it was collected"
PAGE_PANELS=$(node -e 'const window = {}; eval(require("fs").readFileSync(process.argv[1], "utf8")); console.log(JSON.stringify(window.DASH_PANELS.slice().sort()))' "$VIEW/panels/index.js")
[ "$(json | jq -c '.panels | keys')" = "$PAGE_PANELS" ] || fail "the collector writes one part for each panel on the page's list and no other: $(json | jq -c '.panels | keys') against $PAGE_PANELS"
q '.panels | all(.[]; has("error") and has("data"))' "every part is {error, data}"
[ -z "$(find "$OUT" -maxdepth 1 \( -name '.run.*' -o -name '.data.js.*' \) | sed -n 1p)" ] || fail "a collect leaves no temporary file beside data.js: $(ls -A "$OUT")"

# --- a host with nothing on it: every list is a measured empty list, never null ---
q '.panels.belt == {error: null, data: {cards: [], cap: 6, building: null, behind: [], snapshots: [],
  pushes: ([{repo: "sample", lastPushAt: (1794000000 | todate)}, {repo: "widgetshop", lastPushAt: null}]
    | map(. + {unreachable: false, unpushed: [], landed: [], pushing: null, pushError: null,
               control: {rules: null, landAs: null, prMerge: null, pushCi: null},
               packLandAs: null, packPrMerge: null,
               remoteCi: {mode: "unknown", state: "unknown", reason: "remote CI status is unavailable"},
               landingMerged: null,
               fullTest: null, suite: null, landingPr: null, checkRun: null})),
  followups: [{repo: "sample", cards: [], queue: []}, {repo: "widgetshop", cards: [], queue: []}],
  byRepo: {sample: {cap: 3, building: null}, widgetshop: {cap: 3, building: null}}}}' "an empty belt is an empty list, with the builder slots of both records and each record's own"
# Its deck's cap is `slots` in dashboard_panels.sh, as the machine bar's is; the head's "On the belt" reads the Belt
# part's cap, `cardcap`. With no machine cap set, as here, both are the records' builder caps together: 6.
# Issue 413: the deck read the host's test-slot pool, "2/16 FREE" with 5 cards running, beside the tile's "5 of 13".
# Its deck's slots are the machine bar's figure, the cards holding a machine slot of the slots in force (issue 413: the
# deck read the host's test-slot pool, "2/16 FREE" with 5 cards running, beside the tile's "5 of 13").
q '.panels.belt3d == {error: null, data: {repos: ["sample", "widgetshop"], byRepo: {}, belt: [], queue: {next: [], held: [], waiting: []}, needs: [], landed: [],
  deck: {host: "devbox", state: "running", used: 0, cap: 6}}}' \
  "Belt 3D on an empty host: measured empty lists (a snapshot with no held or waiting issues has none of them), and no slot in use of both records' 6"
q '.panels.needs.data.cards == {waiting: [], blocked: [], before: [], pipeline: [], farDeps: [], asks: [], opened: []} and .panels.needs.data.cardsError == null' "no blocked card is a measured empty list"
# The Board part's queue on these snapshots, which list no open issues (no queue.order), is null with the reason
# (below, "a snapshot from before the control record"); an empty queue.order is an empty list (dashboard-local.test.sh).
q '.panels.machine.data | .host == "devbox" and .state == "running" and .cap == 6 and .used == 0 and .todayUsd == 0 and .repos == ["sample", "widgetshop"]
  and (.projects | map([.repo, .cap, .used, .needs, .belt, .landedToday])) == [["sample", 3, 0, [], [], 0], ["widgetshop", 3, 0, [], [], 0]]' \
  "a machine with nothing on it: no card holds a slot (a measured 0), with no machine cap the slots in force are both projects' 6, and each project is there on its own"
q '.panels.landed.data.cards == [] and .panels.landed.data.day == "'"$DAY"'"' "nothing landed is an empty list for today"
q '.panels.cost.data.cards | .todayUsd == 0 and .weekUsd == 0 and .perLandedUsd == null and .perCard == [] and .unpricedSteps == 0' "no spend is a measured 0, and no landed card has no average"
q '.panels.declined == {error: null, data: {lines: [], rest: [], heals: []}}' "no declined finding and no self-heals list (a snapshot from before it carried them, too) is an empty list, not a failed part"
q '.panels.health.data | .host == {name: "devbox", local: false, reachable: true, error: null} and (.records | length) == 2 and (has("cpuCap") | not)' "the host answered: reachable, both records, and no CPU cap (dropped)"
q '.panels.health.data.records | .[0].lastPushAt == (1794000000 | todate) and .[1].lastPushAt == null and all(.[]; .loop == true and .gh == true)' "each record carries its last push; none recorded is null"
# Bug it catches: v2's Push column had no last push time, so an all-pushed box could not say when it last pushed.
q '(.panels.belt.data.pushes | map([.repo, .lastPushAt])) == [["sample", (1794000000 | todate)], ["widgetshop", null]]' "the Belt part's push facts carry each record's last push"
# Issue 410. Bug it catches: the collector dropped ghReached, so the Board showed no warning when gh was signed in and
# GitHub was not reached.
q '.panels.health.data.records | all(.[]; .ghReached == false)' "a record's GitHub not reached (ghReached false) reaches the Board"
# Issue 151: Health gives today's cost (the Board's own project's sessions alone) on the row of the record on the
# host's main only; without steered on each record it could not tell that record from the others.
q '[.panels.health.data.records[] | .steered] == [true, false]' "each record says whether it is the one on the host's main"
# Review E6 of self-heals entry hcd1c947548f9. Bug caught: the collector's own copy of the URL parser gave no repoUrl
# for a GitHub origin that ends in / (C_URL), which the engine's one parser reads.
q '[.panels.health.data.records[] | .repoUrl] == ["https://github.com/example/sample-project", "https://github.com/example/WidgetShop"]' "each record's origin, one ending in /, gives its repository's address"
q '.panels.board.data | .repo == "sample" and .control == null and .modelSettings == null and .held == null and .queue == null and (.issuesError | test("did not list"))
  and ([.building, .review, .waiting, .blocked, .landed] | all(. == []))' "a snapshot from before the control record: the Board says the queue was not listed, and its cards are measured empty lists"
q '.panels.rules.data | .repo == "sample" and .control == null and .queue == null and (.issuesError | test("did not list")) and .building == 0 and .forecast == null' "a snapshot from before the control record: the Rules part has no record, no queue and no forecast"

# --- the one ssh command: every record's snapshot, origin and last push, then the end marker ---
[ "$(wc -l < "$T/ssh-calls")" -eq 1 ] || fail "a collect asks the host once: $(cat "$T/ssh-calls")"
# Each path is quoted, as a checkout's path may hold a space.
for want in 'user@devbox' 'BatchMode=yes' "CONVEYOR_MAIN='/srv/main' bash '/srv/main/conveyor/conveyor.sh' snapshot" "CONVEYOR_MAIN='/srv/cd' bash '/srv/main/conveyor/conveyor.sh' snapshot" \
    "git -C '/srv/cd' remote get-url origin" "stat -c %Y \"\$(CONVEYOR_MAIN='/srv/cd' bash '/srv/main/conveyor/conveyor.sh' state-dir)\"/pushed" 'echo @@end'; do
  grep -qF -- "$want" "$T/ssh-calls" || fail "the host command lacks '$want': $(cat "$T/ssh-calls")"
done
! grep -qE 'cpu-cap|scaling_max_freq' "$T/ssh-calls" || fail "the host command still asks for the CPU cap: $(cat "$T/ssh-calls")"
q '.panels.health.data.stream | .live == false and (.heardAt | fromdateiso8601) > 0 and (.error | test("live feed is not running"))' \
  "with no live feed, the cycle's own read is marked as no live one, with when it was read"
) & PIECES+=($!)
( setup contract-2; limit_read

# --- every Claude account: the host's two, each with its own figures and what it is used for (widgetshop's control
# record names the second; sample names none, so it runs on the default login), beside this machine's. Reviews
# are an account's only with a Claude reviewer: sample names the second for reviews but reviews with Codex, and
# widgetshop's Claude reviewer, naming no review account, reviews on its builder's ---
jq -cn '[{name: "default", listedAs: [], folder: "/srv/acct1", email: "noreply-a@example.com", inUse: true, default: true, usedPct: 12, fiveHourPct: 3, resetsAt: null, readAt: null, error: null},
  {name: "second", listedAs: ["second"], folder: "/srv/acct2", email: "noreply-b@example.com", inUse: false, default: false, usedPct: 95, fiveHourPct: 40, resetsAt: null, readAt: null, error: null}]' > "$T/ssh-accounts"
answer "$(snap '{"control":{"account":null,"reviewAccount":"second"},"modelSettings":{"builder":{"agent":"claude"},"reviewer":{"agent":"codex"}}}')" "$P_URL" 0 \
  "$(snap '{"control":{"account":"second","reviewAccount":null},"modelSettings":{"builder":{"agent":"claude"},"reviewer":{"agent":"claude"}}}')" "$C_URL" 0
rm -f "$OUT/cache/host-accounts" "$OUT/cache/host-accounts.retry"; : > "$T/ssh-accounts-calls"
run
q '.panels.health.data.accounts | .error == null and ([.list[] | select(.machine == "devbox") | [.name, .usedPct, .fiveHourPct, .email, .usedFor]]
    == [["default", 12, 3, "noreply-a@example.com", ["cards of sample: build and fix"]], ["second", 95, 40, "noreply-b@example.com", ["cards of widgetshop: build and fix", "cards of widgetshop: reviews"]]])' \
  "the panel lists each of the host's accounts with its own figures and the project whose cards use it, reviews only where a Claude reviewer runs on it"
q '.panels.health.data.accounts.list | map(select(.machine == null)) | length > 0 and all(.[]; .usedFor | type == "array")' "this machine's accounts are listed beside the host's"
# Issue 629: Health told to move a 92% account's work on the Rules tab when the host file listed no other account.
# The default login, with no host file name beside its own, has no other account to move to; the second has the default.
q '[.panels.health.data.accounts.list[] | select(.machine == "devbox") | [.cards, .others]] == [[true, false], [true, true]]' \
  "the default login with no other account listed has none to move its work to; a listed account has the default"
# Issue 151. Bug: a role on an API route (no subscription, billed per token) still marked the account its record names
# as used, so Health warned for ever that the account was not read. A record's routes name the roles on the
# subscription now: sample's on none (both on the API), widgetshop's on its reviewer alone (mixed). Only that
# reviewer's account is used; the default login is used by no card, so Health gives it no warning.
answer "$(snap '{"control":{"account":null,"reviewAccount":"second"},"modelSettings":{"builder":{"agent":"claude"},"reviewer":{"agent":"claude"}},"health":{"routes":{"subscription":{"roles":[]}}}}')" "$P_URL" 0 \
  "$(snap '{"control":{"account":null,"reviewAccount":"second"},"modelSettings":{"builder":{"agent":"claude"},"reviewer":{"agent":"claude"}},"health":{"routes":{"subscription":{"roles":["reviewer"]}}}}')" "$C_URL" 0
run
q '[.panels.health.data.accounts.list[] | select(.machine == "devbox") | [.usedFor, .cards]]
    == [[["not used by the Conveyor"], false], [["cards of widgetshop: reviews"], true]]' \
  "a role on an API route uses no account: only a subscription role's account is used"
# A card in flight keeps the account it started on: widgetshop's record now names none, but a card of it still
# runs on the second (the snapshot's inFlight), so the second is not shown as unused.
answer "$(snap '{"control":{"account":null,"reviewAccount":null},"modelSettings":{"builder":{"agent":"claude"},"reviewer":{"agent":"codex"}}}')" "$P_URL" 0 \
  "$(snap '{"control":{"account":null,"reviewAccount":null},"modelSettings":{"builder":{"agent":"claude"},"reviewer":{"agent":"claude"}},"inFlight":[{"account":"second","reviewAccount":null}],"accounts":["second"]}')" "$C_URL" 0
run
q '[.panels.health.data.accounts.list[] | select(.machine == "devbox") | .usedFor]
    == [["cards of sample: build and fix", "cards of widgetshop: build and fix", "cards of widgetshop: reviews"], ["cards in flight of widgetshop: build and fix", "cards in flight of widgetshop: reviews"]]' \
  "an account a card in flight still uses, after its project's record named another, is listed as used by that card"
q '[.panels.health.data.accounts.list[] | select(.machine == "devbox") | [.cards, .others]] == [[true, true], [true, true]]' \
  "with the second listed in the host file (the snapshot's accounts), the default login has it to move its work to"
# A card that started with a Claude reviewer on the second keeps reviewing on it after the reviewer is changed to
# Codex: its worktree line names a review account only for a Claude reviewer, so the second is not shown as unused.
answer "$(snap '{"control":{"account":null,"reviewAccount":null},"modelSettings":{"builder":{"agent":"claude"},"reviewer":{"agent":"codex"}}}')" "$P_URL" 0 \
  "$(snap '{"control":{"account":null,"reviewAccount":"second"},"modelSettings":{"builder":{"agent":"claude"},"reviewer":{"agent":"codex"}},"inFlight":[{"account":null,"reviewAccount":"second"}]}')" "$C_URL" 0
run
q '[.panels.health.data.accounts.list[] | select(.machine == "devbox") | .usedFor]
    == [["cards of sample: build and fix", "cards of widgetshop: build and fix"], ["cards in flight of widgetshop: reviews"]]' \
  "an account a Claude review in flight runs on, after its project's reviewer was changed to Codex, is listed as used by that card"
# A listed account may be named default: the host's own default login, not listed, is shown under that name too, and
# a record naming the listed one does not run on it, so only the listed one is labelled as used by that record.
cp "$T/ssh-accounts" "$T/ssh-accounts.kept"
jq -cn '[{name: "default", listedAs: [], folder: "/srv/acct1", email: "noreply-a@example.com", inUse: true, default: true, usedPct: 12, fiveHourPct: 3, resetsAt: null, readAt: null, error: null},
  {name: "default", listedAs: ["default"], folder: "/srv/second", email: "noreply-b@example.com", inUse: false, default: false, usedPct: 95, fiveHourPct: 40, resetsAt: null, readAt: null, error: null}]' > "$T/ssh-accounts"
answer "$(snap '{"control":{"account":null,"reviewAccount":null},"modelSettings":{"builder":{"agent":"claude"},"reviewer":{"agent":"codex"}}}')" "$P_URL" 0 \
  "$(snap '{"control":{"account":"default","reviewAccount":null},"modelSettings":{"builder":{"agent":"claude"},"reviewer":{"agent":"claude"}}}')" "$C_URL" 0
rm -f "$OUT/cache/host-accounts" "$OUT/cache/host-accounts.retry"
run
q '[.panels.health.data.accounts.list[] | select(.machine == "devbox") | [.email, .usedFor]]
    == [["noreply-a@example.com", ["cards of sample: build and fix"]], ["noreply-b@example.com", ["cards of widgetshop: build and fix", "cards of widgetshop: reviews"]]]' \
  "a record naming a listed account called default uses that account, not the host's separate default login"
# The other way round: the listed account called default is the default login itself, and an unlisted folder (the
# one CLAUDE_CONFIG_DIR names) is shown under the same name. The record runs on the listed one, never the unlisted.
jq -cn '[{name: "default", listedAs: [], folder: "/srv/default", email: "noreply-a@example.com", inUse: true, default: false, usedPct: 12, fiveHourPct: 3, resetsAt: null, readAt: null, error: null},
  {name: "default", listedAs: ["default"], folder: "/srv/acct1", email: "noreply-b@example.com", inUse: false, default: true, usedPct: 95, fiveHourPct: 40, resetsAt: null, readAt: null, error: null}]' > "$T/ssh-accounts"
rm -f "$OUT/cache/host-accounts" "$OUT/cache/host-accounts.retry"
run
q '[.panels.health.data.accounts.list[] | select(.machine == "devbox") | [.email, .usedFor]]
    == [["noreply-a@example.com", ["not used by the Conveyor"]], ["noreply-b@example.com", ["cards of sample: build and fix", "cards of widgetshop: build and fix", "cards of widgetshop: reviews"]]]' \
  "a record naming the listed default login uses it, not an unlisted folder shown under the same name"
q '.panels.health.data.accounts.list | ([.[] | select(.machine == "devbox") | .cards] == [false, true]) and all(.[] | select(.machine == null); .cards == false)' \
  "an account no card runs on, here or on the host, is marked so: Health gives it no next step about its work"
mv "$T/ssh-accounts.kept" "$T/ssh-accounts"
grep -qF "user@devbox python3 '/srv/main'/.claude/scripts/dashboard_limit.py accounts" "$T/ssh-accounts-calls" || fail "the host's accounts are not read over ssh to its target: $(cat "$T/ssh-accounts-calls")"
: > "$T/ssh-accounts-calls"; quiet; run
[ ! -s "$T/ssh-accounts-calls" ] || fail "the host's accounts were read again inside the TTL: $(cat "$T/ssh-accounts-calls")"
) & PIECES+=($!)
( setup contract-3; limit_read; mkdir -p "$OUT/cache"
# #623: the limit panel shows the account the cards run on, as the build machine's guard read it, never this machine's
# own login. Bug it catches: this machine's ~/.claude.json still named the old account B (92%) after the build machine
# moved to account A (3%), and the panel showed B. Here this machine's login is B; sample's cards run on the build
# machine's default login, A, its builder and its reviewer; widgetshop's builder runs on the second account and its
# Claude reviewer on the third, not read yet. (dashboard-view.ct2-health.test.mjs draws the rows.)
printf '{"oauthAccount":{"emailAddress":"noreply-b@example.com"}}' > "$T/userhome/.claude.json"
# This machine's own reading of B, 92%, fresh: the usage file limit() reads for the login in use.
jq -cn --arg d "$T/userhome/.claude" '{seven_day: {utilization: 92, resets_at: null}, five_hour: {utilization: 10, resets_at: null},
  account: {folder: $d, email: "noreply-b@example.com"}}' > "$OUT/cache/claude-usage"
rm -f "$OUT/cache/claude-usage.retry"
answer "$(snap '{"health":{"runState":"paused by guard","nowMax":3},"limits":[{"account":null,"uses":["build","review"],"pct":3,"readAt":"'"$NOWISO"'","email":"noreply-a@example.com"}]}')" "$P_URL" 0 \
  "$(snap '{"limits":[{"account":"second","uses":["build"],"pct":40,"readAt":"'"$NOWISO"'","email":"noreply-c@example.com"},{"account":"third","uses":["review"],"pct":null,"readAt":null,"email":null}]}')" "$C_URL" 0
run CLAUDE_CONFIG_DIR="$T/userhome/.claude"
q '.panels.health.data.accounts.list | any(.machine == null and .email == "noreply-b@example.com" and .usedPct == 92)' "this machine's own login names account B, read at 92%"
q '.panels.health.data | .limits == [{repo: "sample", account: null, uses: ["build", "review"], pct: 3, readAt: "'"$NOWISO"'", email: "noreply-a@example.com"},
    {repo: "widgetshop", account: "second", uses: ["build"], pct: 40, readAt: "'"$NOWISO"'", email: "noreply-c@example.com"}, {repo: "widgetshop", account: "third", uses: ["review"], pct: null, readAt: null, email: null}]' \
  "the limit panel has each account the cards run on, with the build machine's reading and login, not this machine's 92% of account B"
q '.panels.board.data.limit == {pct: 3, from: "loop", readAt: "'"$NOWISO"'", state: null}
    and .panels.board.data.others.widgetshop.limit == {pct: 40, from: "loop", readAt: "'"$NOWISO"'", state: null}' \
  "a record with no guard reading shows its accounts' highest reading, never this machine's own login's"
# Bug it catches: the Board part left out health's runState and nowMax, so the Board judged a Run the host took with
# its own copy of the picker's checks and promised Start now a slot beyond the cap that the engine had no room for.
q '[.panels.board.data.runState, .panels.board.data.nowMax, .panels.board.data.others.widgetshop.runState] == ["paused by guard", 3, null]' \
  "the Board part has the engine's runState and nowMax, null where health gives none"
) & PIECES+=($!)
( setup contract-4; mkdir -p "$OUT"; quiet
# --- the live feed: a fresh stream.json is Conveyor's part, and no host is asked; --publish builds data.js
# again from it and the parts the last cycle kept, with no slow read at all ---
feed() { # <live true|false> <belt card> -- stream.json as dashboard_stream.py writes it
  jq -cn --argjson s "$(snap "{\"selfheals\":{\"entries\":[],\"batched\":{\"h0123456789cd\":7},\"fixable\":{\"ids\":[\"h0123456789ab\"],\"estimate\":0.25},\"stepModels\":{\"fix.fixer\":\"m1\"}},\"modelSettings\":{\"builder\":{\"choices\":[\"m1\"]},\"judge\":{}},\"planModels\":{\"claude\":[\"c1\"],\"codex\":[\"g1\"]},\"researchReports\":[{\"path\":\"reports/a.md\",\"title\":\"A\"}],\"belt\":[{\"card\":\"$2\",\"issue\":5,\"title\":\"T5\",\"step\":\"build\",\"stepAt\":\"$NOWISO\",\"landed\":false,\"tokens\":{\"claude\":0,\"codex\":0},\"usd\":null,\"reading\":false,\"atEnd\":true,\"reviews\":[],\"track\":null,\"lane\":2,\"offCap\":true}]}")" \
    --argjson live "$1" --arg at "$NOWISO" '{host: "devbox", reachable: true, error: null,
      records: [{repo: "sample", snap: $s, steered: true, repoUrl: "https://github.com/o/r", lastPushAt: null, readAt: "2026-01-02T03:04:05Z"}],
      stream: {live: $live, heardAt: $at, since: (if $live then null else $at end), error: (if $live then null else "devbox: no line in 30 s" end)}}' > "$OUT/stream.json"
}
feed true c-fed; : > "$T/ssh-calls"
run
[ ! -s "$T/ssh-calls" ] || fail "a cycle with the live feed fresh asked the host: $(cat "$T/ssh-calls")"
q '(.panels.belt.data.cards | map(.card)) == ["c-fed"] and .panels.health.data.stream.live == true' "a cycle takes Conveyor's part from a fresh live feed"
# The Board's building column keeps a card's atEnd (its cost shown when the step ends, #391): a bug dropped it there.
q '.panels.board.data.building | map([.card, .atEnd]) == [["c-fed", true]]' "the Board's building column dropped atEnd"
# Bug caught: Rules counted a card that lands (offCap) against Cards at once, so the lane forecast showed a full belt.
q '.panels.rules.data | .building == 0 and .lanesHeld == [2]' "Rules counted a landing card against the cap, or lost its lane"
for k in limit decisions lanes; do [ -s "$OUT/cache/part-$k.json" ] || fail "the cycle did not keep its $k part for --publish"; done
feed false c-later; stub sleep 'exit 0'  # a slow read would show here: --publish runs none
# A kept limit part with a reading, for limit.json below.
jq -cn --arg r "$NOWISO" '{limit: {usedPct: 41.5, resetsAt: $r, goalPct: 50, usd: 12}, error: "the usage read failed (test); showing the last reading"}' > "$OUT/cache/part-limit.json"
# Each jq run of --publish is counted. The feed runs one --publish per change, up to one each 2 s, so its cost is the
# Board's CPU. Bug caught: one --publish ran jq about ten times: stream.json read twice, every part checked again and
# its own data.js parsed again.
stub jq "echo jq >> '$T/jq-runs'; exec '$(type -P jq)' \"\$@\""; rm -f "$T/jq-runs"
env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" \
  CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 20)" bash "$DASH" --publish || fail "--publish exited non-zero"
rm "$BIN/jq" "$BIN/sleep"
[ "$(( $(wc -l < "$T/jq-runs") ))" -le 3 ] || fail "one --publish ran jq $(( $(wc -l < "$T/jq-runs") )) times, not at most 3"
[ ! -s "$T/ssh-calls" ] || fail "--publish asked the host: $(cat "$T/ssh-calls")"
# Bug caught (fix ca8583b91e, review follow-ups of #2973): the publisher left out the snapshot's selfheals.fixable, so
# the live Board's Fix comments button of the self-heals list was always off, with no price.
q '.panels.declined.data.heals | map(.fixable) == [{ids: ["h0123456789ab"], estimate: 0.25}]' "--publish keeps the self-heals ids and the price a start of heals fix takes"
# Bug caught (issue 3139): the publisher left out selfheals.batched, so a batch sheet whose filing got no answer could
# not count the cards that hold the entries that left the list.
q '.panels.declined.data.heals | map([.batched, .docs.batched]) == [[{h0123456789cd: 7}, {}]]' "--publish keeps the batch card of each batched self-heals entry"
# Bug caught: a --publish stamps the snapshot it keeps with a new updatedAt, and the batch sheet whose filing got no
# answer took that list as new and said "Nothing was filed". Each list carries when its record's snapshot began.
q '(.panels.declined.data.heals | map(.readAt)) == ["2026-01-02T03:04:05Z"] and .updatedAt != "2026-01-02T03:04:05Z"' "--publish gives each self-heals list its snapshot's start, not the publish time"
# Bug caught (#3087): the publisher left out selfheals.stepModels, so Fix comments named no fixer and the Rules tab's
# Self-heals rows named no default model.
q '(.panels.declined.data.heals | map(.stepModels)) == [{"fix.fixer": "m1"}] and .panels.rules.data.healsModels == {"fix.fixer": "m1"}' \
  "--publish keeps the default model of each Self-heals step, on the Self-heals tab and the Rules tab"
# An older feed could pass a stale Plan model list through to the Board.
q '(.panels.rules.data | has("planModels") | not)' "--publish drops the old Plan model list"
# Bug caught: the publisher left out the snapshot's researchReports, so Start plan's Research report listed no report.
q '.panels.rules.data.researchReports == [{"path": "reports/a.md", "title": "A"}]' "--publish gives the Rules tab the research lane's reports"
# Bug caught (#3087): the Self-heals tab had no models a step may take, so it named a saved fixer the pack no longer
# allows, which the engine passes over.
q '(.panels.declined.data.heals | map(.seats)) == [{"builder": {"choices": ["m1"]}, "reviewer": null}]' "--publish gives the Self-heals tab the builder's and reviewer's models"
q '(.panels.belt.data.cards | map(.card)) == ["c-later"] and (.panels.health.data.stream | .live == false and .error == "devbox: no line in 30 s")' \
  "--publish puts the feed's newest part on the page, stale marker and all"
q '.panels.needs.data.decisions == [] and .panels.health.data.limitError != null' "--publish keeps the slower parts the cycle read"
# #858: the plugin's pane reads the limit from limit.json alone, as data.js outgrows any reader's cap; a publish that left it out
# or stale lost the pane's weekly limit and pause warning.
# The feed's snapshot has no rates, so no hour ran: the projection is there, each figure null.
jq -e --argjson d "$(json)" '. == {limit: ($d.panels.health.data.limit | {usedPct, resetsAt, readAt, reading}), projection: {ptsPerHour: null, projectedPct: null, hoursToReset: null}}
  and .limit.usedPct == 41.5' "$OUT/limit.json" >/dev/null \
  || fail "limit.json beside data.js holds the health panel's usedPct and resetsAt: $(cat "$OUT/limit.json" 2>&1)"
[ -z "$(find "$OUT" -maxdepth 1 \( -name '.run.*' -o -name '.data.js.*' -o -name '.publish.lock' \) | sed -n 1p)" ] || fail "--publish leaves a temporary file or its lock: $(ls -A "$OUT")"
# The first start: no cycle has kept its slow parts yet. The feed's card still reaches the page, those parts "not read yet".
mkdir -p "$T/kept" && mv "$OUT"/cache/part-*.json "$T/kept/" && feed true c-first
env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" \
  CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 20)" bash "$DASH" --publish || fail "--publish with no kept part exited non-zero"
q '(.panels.belt.data.cards | map(.card)) == ["c-first"] and (.panels.health.data.limitError | test("not read yet"))
   and (.panels.lanes.error | test("not read yet")) and (.panels.needs.data.decisionsError | test("not read yet"))' \
  "--publish before the first cycle kept its parts puts the feed's card on the page at once"
[ "$(jq -c . "$OUT/limit.json")" = '{"limit":null,"projection":{"ptsPerHour":null,"projectedPct":null,"hoursToReset":null}}' ] || fail "with no limit in the health panel limit.json says null, never the last limit: $(cat "$OUT/limit.json")"
mv "$T/kept"/part-*.json "$OUT/cache/"
touch -d '2 minutes ago' "$OUT/stream.json"; quiet; : > "$T/ssh-calls"
run
[ -s "$T/ssh-calls" ] || fail "a stream.json the feed no longer writes was taken for a live one"
q '.panels.health.data.stream.live == false and (.panels.health.data.stream.error | test("live feed has stopped"))' "a stopped feed is said to be stopped"
# Issue 2672: the feed rewrites stream.json only on a change, and stream-alive.json after every line. Bug caught: a
# quiet feed's minutes-old stream.json beside a fresh alive file was taken for a stopped feed, so each cycle asked the host.
feed true c-quiet; touch -d '2 minutes ago' "$OUT/stream.json"; echo '{"heardAt":null,"host":"devbox"}' > "$OUT/stream-alive.json"; : > "$T/ssh-calls"
run
[ ! -s "$T/ssh-calls" ] || fail "a quiet feed (stream.json 2 minutes old, stream-alive.json fresh) was taken for a stopped one: $(cat "$T/ssh-calls")"
q '(.panels.belt.data.cards | map(.card)) == ["c-quiet"]' "a cycle takes Conveyor's part from a quiet feed whose alive file is fresh"
rm "$OUT/stream.json" "$OUT/stream-alive.json"
) & PIECES+=($!)
pieces
) & started contract

# --- --history (#524): the snapshot holds only the newest of each list that grows with landed cards; GET /history
# gives the Landed, Metrics, Cost and Declined parts built from every record's `conveyor.sh history`, once a minute at
# most. Bugs: the older cards never reach the page; each ask is a host read; a host that gives no history is passed off
# as one with nothing in it ---
( fresh history
quiet; run  # a cycle, which keeps the slower parts
card() { jq -cn --arg c "$1" --arg t "$2" '{card: $c, issue: 7, title: $c, step: "landed", time: $t, usd: 1, reviews: 1, followups: [], sha: "abc", pushed: true}'; }
NEW=$(card c-new "$(ago 60)") OLD=$(card c-old "$(ago 7200)")
jq -cn --argjson s "$(snap "{\"landed\": [$NEW], \"landedCount\": 2, \"historySum\": \"1-1\"}")" --argjson w "$(snap '{"historySum": "2-2"}')" --arg at "$NOWISO" '{host: "devbox", reachable: true, error: null,
  records: [{repo: "sample", snap: $s, steered: true, repoUrl: "https://github.com/o/r", lastPushAt: null}, {repo: "widgetshop", snap: $w, steered: false, repoUrl: null, lastPushAt: null}],
  stream: {live: true, heardAt: $at, since: null, error: null}}' > "$OUT/stream.json"
hist() { jq -cn --argjson l "$1" --arg day "${2:-$DAY}" '{day: $day, landed: $l, metrics: {cards: []}, cost: {cards: [], unpriced: []}, declinedRest: []}'; }
printf '%s\n%s\n@@end\n' "$(hist "[$NEW, $OLD]")" "$(hist '[]')" > "$T/ssh-out"; : > "$T/ssh-calls"
hrun() { env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" \
  CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 20)" bash "$DASH" --history; }
h=$(hrun) || fail "--history exited non-zero"
[ "$(jq -c '[(.panels | keys), (.panels.landed.data.cards | map(.card))]' <<<"$h")" = '[["cost","declined","landed","metrics"],["c-new","c-old"]]' ] \
  || fail "--history does not give the four parts with the older card of the day: $(jq -c '.panels.landed' <<<"$h" | cut -c1-600)"
[ "$(grep -c "conveyor.sh' history" "$T/ssh-calls")" = 1 ] && [ "$(wc -l < "$T/ssh-calls")" = 1 ] || fail "--history asks the host for every record's history in one command: $(cat "$T/ssh-calls")"
[ "$(hrun | jq -c '.panels.landed.data.cards | length')" = 2 ] && [ "$(wc -l < "$T/ssh-calls")" = 1 ] || fail "a second --history with no ledger change asked the host again: $(cat "$T/ssh-calls")"
# Bug caught: near midnight the host's history is of the new day while the live feed is still of the day before, and
# its landings were put under that day (Landed today added a new day's card to the old day's count).
rm "$OUT/cache/history.json"; printf '%s\n%s\n@@end\n' "$(hist "[$NEW, $OLD]" 2001-01-02)" "$(hist '[]' 2001-01-02)" > "$T/ssh-out"
h=$(hrun) && [ "$(jq -c '.panels.landed.data.cards | map(.card)' <<<"$h")" = '["c-new"]' ] \
  || fail "a history of another day put its landings into the live day: $(jq -c '.panels.landed' <<<"$h" | cut -c1-600)"
rm "$OUT/cache/history.json"; echo 255 > "$T/ssh-rc"
h=''; ! h=$(hrun 2>/dev/null) && [ -z "$h" ] || fail "a host that gave no history was passed off as one: $h"
) & started history

# --- GET /history (#551): the page server's handler, run on stand-in requests, on the real dashboard.sh --history and
# the ssh stub. Bugs: the history was read from the host each minute for each page though the ledger had not changed;
# two asks at once both read it; the whole history went again to a page that had it; a dismiss from the Board was not
# shown until the copy aged out ---
( fresh historyserver
quiet; run  # a cycle, which keeps the slower parts
CARD=$(jq -cn --arg t "$(ago 60)" '{card: "c-new", issue: 7, title: "c-new", step: "landed", time: $t, usd: 1, reviews: 1, followups: [], sha: "abc", pushed: true}')
feed() {  # stream.json, as the live feed writes it, sample's snapshot with landedCount $1 and historySum $2
  jq -cn --argjson s "$(snap "{\"landed\": [$CARD], \"landedCount\": $1, \"historySum\": \"$2\"}")" --argjson w "$(snap '{"historySum": "2-2"}')" --arg at "$NOWISO" '{host: "devbox", reachable: true, error: null,
    records: [{repo: "sample", snap: $s, steered: true, repoUrl: null, lastPushAt: null}, {repo: "widgetshop", snap: $w, steered: false, repoUrl: null, lastPushAt: null}],
    stream: {live: true, heardAt: $at, since: null, error: null}}' > "$OUT/stream.json"
}
feed 1 1-1
hist=$(jq -cn --argjson c "$CARD" '{landed: [$c], metrics: {cards: []}, cost: {cards: [], unpriced: []}, declinedRest: []}')
printf '%s\n%s\n@@end\n' "$hist" "$hist" > "$T/ssh-out"; : > "$T/ssh-calls"
env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" \
  CONVEYOR_SCRATCH="$SCR" CONVEYOR_DASHBOARD_DIR="$OUT" CONVEYOR_DASHBOARD_AUTH="$T/auth/dashboard-auth.json" CONVEYOR_RULING_LOG="$T/rulings.jsonl" \
  timeout "$(loadlimit 120)" "$PY" - "$SOURCE/.claude/scripts" "$OUT" "$T/ssh-calls" <<'EOF' || fail "GET /history: exit $? (see the lines above)"
import io, json, os, subprocess, sys, threading, time
sys.path.insert(0, sys.argv[1])
import dashboard_server as ds
OUT, CALLS = sys.argv[2], sys.argv[3]
SSH_OUT = os.path.join(os.path.dirname(CALLS), 'ssh-out')
bad = []
def reads():  # the host's history reads so far
    return sum("conveyor.sh' history" in l for l in open(CALLS))
started = []  # the --history processes started: an ask the kept copy answers starts none (#566 D2)
real_run = ds.run_script
def counted(cmd, *a, **k):
    if '--history' in cmd:
        started.append(cmd)
    return real_run(cmd, *a, **k)
ds.run_script = counted
class Page(ds.Handler):
    """A stand-in request: logged in, from the page's own address, its reply kept."""
    def __init__(self, inm=None, body=None, patch='2'):  # patch: the X-History-Patch it sends, as the Board's page does
        self.directory, self.out, self.code, self.tag, self.close_connection = OUT, io.BytesIO(), None, None, False
        self.headers = ({'If-None-Match': inm} | ({'X-History-Patch': patch} if patch else {})) if inm else {}
        if body is not None:
            raw = json.dumps(body).encode()
            self.headers['Content-Length'], self.rfile = str(len(raw)), io.BytesIO(raw)
        self.wfile, self.client_address = self.out, ('192.0.2.1', 0)
    def authed(self, store=None): return 'ann'
    def own_page(self): return True
    def send_response(self, code): self.code = code
    def send_header(self, *a): return None
    def end_headers(self): return None
    def reply(self, code, text, headers=None): self.code, self.text = code, text
    def send_error(self, code): self.code = code
def get(inm=None, patch='2'):
    p = Page(inm, patch=patch)
    p.history()
    return p
def dismiss(did):
    """POST /control dismiss of did, then the host's history after it: the line in sample's declinedRest."""
    d = Page(body={'action': 'dismiss', 'args': [did], 'repo': 'sample'})
    d.control()
    lines = open(SSH_OUT).read().split('\n')
    h = json.loads(lines[0])
    h['declinedRest'] = h['declinedRest'] + [{'id': did, 'repo': 'sample', 'finding': '[P2] a.txt:1 a line', 'dismissed': {'by': 'ann'}}]
    lines[0] = json.dumps(h)
    open(SSH_OUT, 'w').write('\n'.join(lines))
    return d.code
ds.conveyor_host = lambda: ('devbox', 'user@devbox', '/srv/main', {'sample': '/srv/main', 'widgetshop': '/srv/cd'})
a = get()
if not (a.code == 200 and a.tag and reads() == 1):
    bad.append('a first ask reads the host and sends an ETag: %s %r, %d reads' % (a.code, a.tag, reads()))
b = get(a.tag)
if not (b.code == 304 and b.out.getvalue() == b'' and reads() == 1 and len(started) == 1):
    bad.append('a second ask with the first ETag and no ledger change is a 304 with no host read and no process: %s, %d reads, %d started'
               % (b.code, reads(), len(started)))
STREAM = os.path.join(OUT, 'stream.json')
def snap(**kw):  # sets fields of sample's snapshot in the live feed
    s = json.load(open(STREAM))
    s['records'][0]['snap'].update(kw)
    json.dump(s, open(STREAM, 'w'))
snap(landedCount=2, historySum='3-3')  # a new landed card: the snapshot's history, and so its sum, changes
c = get(a.tag)
if not (c.code == 200 and reads() == 2 and c.tag != a.tag):
    bad.append('a new landedCount reads the host again, under a new ETag: %s, %d reads' % (c.code, reads()))
snap(day='2000-01-02')  # midnight: Cost's rows past the live cut are of another day, with the same history
if not (get(c.tag).code == 200 and reads() == 3):
    bad.append('a new day reads the host again: %d reads' % reads())
# The dismissed line goes to declinedRest; the live feed's snapshot, taken before the dismiss, has the same key.
dcode = dismiss('d0123456789ab')
e = get(c.tag)
if not (dcode == 200 and e.code == 200 and reads() == 4 and b'd0123456789ab' in e.out.getvalue()):
    bad.append('a POST /control dismiss makes the next ask read the host again: %s %s, %d reads' % (dcode, e.code, reads()))
# Bug caught: a page of an older Board, which reads no patch, sent the ETag of a copy sent lately and got a patch with
# no panels; it dropped it and asked again with the same ETag, its older entries stale. The Board's page, which says it
# reads one (X-History-Patch: 2), gets the patch from the same ETag, so the page with no header is what gets it whole.
# Also caught: a tab opened before the patch form changed sends X-History-Patch: 1 and reads only {a} splices; it got
# an {r} patch, which its patched() drops, so its history stayed stale until the next poll. It too gets the whole copy.
new, old, splice = (json.loads(get(c.tag, patch=p).out.getvalue()) for p in ('2', None, '1'))
if not ('patch' in new and 'panels' not in new and reads() == 4
        and all(isinstance(o.get('panels'), dict) and 'patch' not in o for o in (old, splice))):
    bad.append('only a page that sends X-History-Patch: 2 gets a patch: with it %s, without it %s, with 1 %s'
               % (sorted(new), sorted(old), sorted(splice)))
for name in ('history.json', 'history.key'):
    if os.path.exists(os.path.join(OUT, 'cache', name)):
        os.remove(os.path.join(OUT, 'cache', name))
two = [Page(), Page()]
runs = [threading.Thread(target=ds.Handler.history, args=(p,)) for p in two]
for t in runs: t.start()
for t in runs: t.join()
if not ([p.code for p in two] == [200, 200] and two[0].out.getvalue() == two[1].out.getvalue() and reads() == 5):
    bad.append('two asks at once on a cold copy read the host once: %s, %d reads' % ([p.code for p in two], reads()))
old = time.time() - 120  # the live feed stopped: no ledger key, the copy kept while it is young
os.utime(STREAM, (old, old))
# Issue 2672: the feed rewrites stream.json only on a change, and stream-alive.json after every line: a fresh alive
# file beside an old stream.json is a quiet feed that runs. Bug caught: a quiet feed lost its ledger key.
ALIVE = os.path.join(OUT, 'stream-alive.json')
json.dump({'heardAt': None, 'host': 'devbox'}, open(ALIVE, 'w'))
if ds.ledger_key(OUT) is None:  # dashboard_server_base.py, re-exported by dashboard_server.py
    bad.append('a quiet feed (stream.json 120 s old, stream-alive.json fresh) has no ledger key')
os.utime(ALIVE, (old, old))
if ds.ledger_key(OUT) is not None:
    bad.append('a feed whose stream.json and stream-alive.json are both 120 s old has a ledger key')
os.remove(ALIVE)
n = len(started)
f = get()
if not (f.code == 200 and json.loads(f.out.getvalue()).get('panels') and reads() == 5 and len(started) == n):
    bad.append('with no live feed a young copy is given with no host read and no process: %s, %d reads' % (f.code, reads()))
dcode = dismiss('d0123456789ac')  # with no live feed, a dismiss drops the young copy too
g = get()  # not the young copy: the host is read again (then its records too, which the stub does not answer: a 502)
if not (dcode == 200 and g.code != 200 and reads() == 6):
    bad.append('with no live feed a POST /control dismiss makes the next ask read the host again: %s %s, %d reads' % (dcode, g.code, reads()))
for why in bad:
    print('FAIL: GET /history: ' + why, file=sys.stderr)
sys.exit(1 if bad else 0)
EOF
) & started historyserver

# --- --work (#197): the Health panel's Work now, the first record's `conveyor.sh work --json`, which reads every
# record's cards, in one host command. Bugs: each record was asked for its work and the answers merged, so one card
# showed once a record; the groups are not the heaviest first; a long command line reaches the page whole; a host
# that gives no reading is passed off as an idle machine ---
( fresh work
long=$(printf 'x%.0s' $(seq 300))
jq -cn --arg l "node $long" '{groups: [{card: "c20261117T000001-sample-5", project: "sample", step: "test", closed: false, cpu: 40,
    stop: null, processes: [{pid: 10, cpu: 40, command: $l}]}, {card: "c20261117T000002-widgetshop-6", project: "widgetshop", step: null,
    closed: true, cpu: 60, stop: "kill 30", processes: [{pid: 30, cpu: 50, command: "node b.js"}]}],
    other: [{pid: 20, cpu: 90, command: "firefox", test: false}]}' > "$T/ssh-out"
: > "$T/ssh-calls"
wrun() { env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" \
  CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 20)" bash "$DASH" --work; }
w=$(wrun) || fail "--work exited non-zero"
[ "$(jq -c '[.host, [.groups[].card[-1:]], [.other[].pid], (.groups[1].processes[0].command | length)]' <<<"$w")" = '["devbox",["6","5"],[20],200]' ] \
  || fail "--work does not give every record's cards, the heaviest first, and the work no card owns: $(cut -c1-600 <<<"$w")"
[ "$(grep -o "work --json" "$T/ssh-calls" | wc -l)" = 1 ] && grep -q "CONVEYOR_MAIN='/srv/main' bash .*conveyor.sh' work --json" "$T/ssh-calls" \
  || fail "--work does not ask the host once, for the first record: $(cat "$T/ssh-calls")"
: > "$T/ssh-out"
w=''; ! w=$(wrun 2>/dev/null) && [ -z "$w" ] || fail "a host that gave no work reading was passed off as an idle machine: $w"
# A host that stops answering: the time limit ends the read (exit 124) before ssh writes an error. Bug caught: the
# reason (GET /work and /tuning's 502) named no cause, "gave no work reading: " and nothing after it.
echo 124 > "$T/ssh-rc"; e=$(wrun 2>&1 >/dev/null) && fail "--work passed with a host that timed out"
grep -qE 'gave no work reading: no answer in [0-9]+ s$' <<<"$e" || fail "--work with ssh exit 124 and no error does not say the host gave no answer in time: $e"
) & started work

# --- the host's price notes in a group's Foreman folder (foremen()): sample's note is copied; then sample gives none
# and widgetshop gives the same model's note at another time. Bug caught: the copy was taken out (its line was in no
# snapshot) while the add skipped widgetshop's line (price-notes.txt lists the model): Health lost the note a read ---
( fresh pricenotes
jq -c '.foreman = {groups: [["sample", "widgetshop"]]}' "$MAIN/conveyor/host.json" > "$T/host.json" && mv "$T/host.json" "$MAIN/conveyor/host.json"
n1='- 2026-12-01T00:00:00Z · card - · No built-in price for claude-new-9: the belt runs it · evidence: -' n2=${n1/12-01T/12-02T}
answer "$(snap "$(jq -cn --arg n "$n1" '{priceNotes: [$n]}')")" "$P_URL" 0 "$(snap '{"priceNotes": []}')" "$C_URL" 0
run
b=$OUT/foremen/sample/plugin-bugs.md
grep -qxF -- "$n1" "$b" || fail "sample's price note was not copied to $b: $(cat "$b" 2>&1)"
answer "$(snap '{"priceNotes": []}')" "$P_URL" 0 "$(snap "$(jq -cn --arg n "$n2" '{priceNotes: [$n]}')")" "$C_URL" 0
run
grep -qF -- ' · No built-in price for claude-new-9: ' "$b" || fail "the note of a model widgetshop still gives was taken out of $b: $(cat "$b")"
# Bug caught too: sample's snapshot, not rebuilt since its group joined widgetshop's, still names the model in
# priceFiled (dismissed in its old folder), while widgetshop's gives the note open: the open note was taken out.
answer "$(snap '{"priceNotes": [], "priceFiled": ["claude-new-9"]}')" "$P_URL" 0 "$(snap "$(jq -cn --arg n "$n2" '{priceNotes: [$n]}')")" "$C_URL" 0
run
grep -qF -- ' · No built-in price for claude-new-9: ' "$b" || fail "a stale priceFiled took out the note widgetshop still gives open from $b: $(cat "$b")"
) & started pricenotes

# An inactive sibling must not hide a registered session elsewhere on the SSH client's machine.
( fresh registry
quiet
ledger=${PPL%/*}
active="$T/repos/other checkout"
for root in "$ledger" "$T/sample" "$active" "$T/widgetshop"; do
  git init -q "$root"
  repo=sample
  [ "$root" != "$T/widgetshop" ] || repo=widgetshop
  git -C "$root" remote add origin "https://example.com/org/$repo.git"
  mkdir -p "$root/.conveyor" "$root/conveyor/state/foreman"
  printf '{}\n' > "$root/.conveyor/project.json"
done
echo "ledger $NOWISO" > "$ledger/conveyor/state/foreman/session"
echo "sibling $NOWISO" > "$T/widgetshop/conveyor/state/foreman/session"
run
q '.panels.machine.data.foremen | any(.projects == ["sample"] and .session == "ledger")' "missing registry lost the ledger checkout"
echo "active $NOWISO" > "$active/conveyor/state/foreman/session"
printf '%s\n' "" "$T/gone" "$T/sample/conveyor/state/foreman" "$active/conveyor/state/foreman" > "$XDG_DATA_HOME/conveyor/foremen"
run
q '.panels.machine.data.foremen | any(.projects == ["sample"] and .held and .session == "active")' "registered session lost to inactive sibling or ledger"
q '.panels.machine.data.foremen | any(.projects == ["widgetshop"] and .session == "sibling")' "stale or unrelated entries hid the sibling checkout"
) & started registry

# A failed watcher must not hide a listening waiter, and a claimed session alone is not a live waiter.
( fresh foremen
live=$OUT/foremen/sample
down=$OUT/foremen/widgetshop
mkdir -p "$live" "$down"
echo "fm-cli-one $NOWISO" > "$live/session"
echo "42 abc123 41 fm-cli-one" > "$live/waiter.pid"
echo watch-limit.sh > "$live/watchers.down"
echo "other $NOWISO" > "$down/session"
stub ps 'case "$1" in
  -A) echo "42 41 bash /conveyor/foreman/waiter.sh"
      echo "43 42 python3 -m pylib.foreman.watch_conveyor" ;;
  *) echo "bash /conveyor/foreman/waiter.sh" ;;
esac'
answer "$(snap '{}')" "$P_URL" 0 "$(snap '{}')" "$C_URL" 0
run
q '.panels.machine.data.foremen | map(select(.projects == ["sample"])) | first |
  .session == "fm-cli-one" and .waiter == {pid:42, commit:"abc123", running:true, state:"listening"} and
  .watchers == [{name:"conveyor",state:"up"},{name:"limit",state:"down"},{name:"alerts",state:"starting"}]' "lost the listening terminal waiter or its watcher states"
q '.panels.machine.data.foremen | map(select(.projects == ["widgetshop"])) | first |
  .session == "other" and .waiter.running == false and .waiter.pid == null and .waiter.commit == null and
  (.waiter.state | startswith("down: ")) and (.watchers | length == 4 and all(.state == "down"))' "a session without a waiter must show all watchers down"
) & started foremen

# --- --older (#251): the older runs and test edits of one test file, which data.js no longer carries: the named
# record's `conveyor.sh history test <file>` in one host command, each run with its card's issue link as the Tests
# part's runs have (#217: an older run with no link had no issue on the Timeline). Bugs: another record was asked; the
# file reached the host unquoted; a host that gives no answer is passed off as a file with no older run ---
( fresh older
jq -cn '{file: "a b.test.sh", olderRuns: [{cpu: 1, card: "c4-11"}, {cpu: 2, card: null, whole: true}], olderEdits: [{card: "c3-9", file: "a b.test.sh"}]}' > "$T/ssh-out"
echo 'git@github.com:o/w.git' >> "$T/ssh-out"
: > "$T/ssh-calls"
orun() { env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" \
  CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 20)" bash "$DASH" --older "$@"; }
o=$(orun widgetshop 'a b.test.sh') || fail "--older exited non-zero"
[ "$(jq -c '[.file, (.olderRuns | map([.card, .issue, .url, .repo])), (.olderEdits | map(.card))]' <<<"$o")" = '["a b.test.sh",[["c4-11",11,"https://github.com/o/w/issues/11","widgetshop"],[null,null,null,"widgetshop"]],["c3-9"]]' ] \
  || fail "--older does not give the file's older runs, each with its card's link: $o"
[ "$(wc -l < "$T/ssh-calls")" = 1 ] && grep -q "CONVEYOR_MAIN='/srv/cd' bash .*conveyor.sh' history test 'a b.test.sh'" "$T/ssh-calls" \
  || fail "--older does not ask the host once, for the named record and the file quoted: $(cat "$T/ssh-calls")"
# Self-heals entry hcd1c947548f9. Bug caught: the Board's own copy of the URL parser gave no link for a GitHub origin
# that ends in /, which the engine's one parser (ghslug(), conveyor/lib/ghremote.sh) reads.
{ head -n 1 "$T/ssh-out" && echo 'https://github.com/o/w/'; } > "$T/ssh-out.new" && mv -f "$T/ssh-out.new" "$T/ssh-out" || fail "the host's answer could not be changed"
o=$(orun widgetshop 'a b.test.sh') && [ "$(jq -r '.olderRuns[0].url' <<<"$o")" = https://github.com/o/w/issues/11 ] \
  || fail "--older gave no issue link for the origin https://github.com/o/w/: $o"
# Bug caught (E2): --older built its issue link as https://github.com/<slug>, linking a GHES remote to github.com.
GHE=ghe.example.com
{ head -n 1 "$T/ssh-out" && printf 'git@%s:o/w.git\n' "$GHE"; } > "$T/ssh-out.new" && mv -f "$T/ssh-out.new" "$T/ssh-out" || fail "the host's answer could not be changed"
o=$(GH_HOST=$GHE orun widgetshop 'a b.test.sh') && [ "$(jq -r '.olderRuns[0].url' <<<"$o")" = "https://$GHE/o/w/issues/11" ] \
  || fail "--older built the wrong issue link for GH_HOST=$GHE: $o"
o=''; ! o=$(orun nosuch a.test.sh 2>/dev/null) && [ -z "$o" ] || fail "a record the host file does not name gave older runs: $o"
: > "$T/ssh-out"
o=''; ! o=$(orun widgetshop a.test.sh 2>/dev/null) && [ -z "$o" ] || fail "a host that gave no older runs was passed off as a file with none: $o"
) & started older

# --- --donewhen (#305): a card's Done-when items, which data.js does not carry: the named record's `conveyor.sh
# history donewhen <card>` in one host command. Bugs: another record was asked; the card reached the host unquoted; a
# host that gives no answer is passed off as a check with no item ---
( fresh donewhen
jq -cn '{card: "c1 x", items: [{n: 1, text: "the thing", builder: "D1 met: a.test.sh", reviewer: "holds"}]}' > "$T/ssh-out"
: > "$T/ssh-calls"
drun() { env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" \
  CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 20)" bash "$DASH" --donewhen "$@"; }
d=$(drun widgetshop 'c1 x') || fail "--donewhen exited non-zero"
[ "$(jq -c '.items | map([.n, .builder, .reviewer])' <<<"$d")" = '[[1,"D1 met: a.test.sh","holds"]]' ] || fail "--donewhen does not give the card's items: $d"
[ "$(wc -l < "$T/ssh-calls")" = 1 ] && grep -q "CONVEYOR_MAIN='/srv/cd' bash .*conveyor.sh' history donewhen 'c1 x'" "$T/ssh-calls" \
  || fail "--donewhen does not ask the host once, for the named record and the card quoted: $(cat "$T/ssh-calls")"
d=''; ! d=$(drun nosuch c1 2>/dev/null) && [ -z "$d" ] || fail "a record the host file does not name gave Done-when items: $d"
: > "$T/ssh-out"
d=''; ! d=$(drun widgetshop c1 2>/dev/null) && [ -z "$d" ] || fail "a host that gave no answer was passed off as a check with no item: $d"
) & started donewhen

# --- --shot (#308): one screenshot a card waiting for the owner's yes kept, from the named record's kept folder on the
# host, in one host command. Bugs: another record was asked; the card or file reached the host unquoted; a host that
# gives no image is passed off as one ---
( fresh shot
echo 'iVBORw==' > "$T/ssh-out"; : > "$T/ssh-calls"
srun() { env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" \
  CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 20)" bash "$DASH" --shot "$@"; }
o=$(srun widgetshop c1-12 a.png) || fail "--shot exited non-zero"
[ "$o" = 'iVBORw==' ] || fail "--shot does not give the host's image: $o"
[ "$(wc -l < "$T/ssh-calls")" = 1 ] && grep -q "CONVEYOR_MAIN='/srv/cd' bash .*conveyor.sh' state-dir)\"/kept/'c1-12'/shots/'a.png'" "$T/ssh-calls" \
  || fail "--shot does not ask the host once, for the named record's kept folder with the card and file quoted: $(cat "$T/ssh-calls")"
o=''; ! o=$(srun nosuch c1-12 a.png 2>/dev/null) && [ -z "$o" ] || fail "a record the host file does not name gave a screenshot: $o"
echo 1 > "$T/ssh-rc"; : > "$T/ssh-out"
o=''; ! o=$(srun widgetshop c1-12 a.png 2>/dev/null) && [ -z "$o" ] || fail "a host that gave no screenshot was passed off as one: $o"
) & started shot

# --- --excerpts (#307): the lines a card's review findings cite, which data.js does not carry: the named record's
# `conveyor.sh history excerpts <card>` in one host command. Bugs: another record was asked; the card reached the host
# unquoted; a host that gives no answer is passed off as a card with no reviewed lines ---
( fresh excerpts
jq -cn '{card: "c1 x", excerpts: [{review: "2026-01-01T00:01:00Z", at: "a.sh:2", side: "new", from: 2, lines: ["two"]}]}' > "$T/ssh-out"
: > "$T/ssh-calls"
xrun() { env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" \
  CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 20)" bash "$DASH" --excerpts "$@"; }
d=$(xrun widgetshop 'c1 x') || fail "--excerpts exited non-zero"
[ "$(jq -c '.excerpts | map([.at, .lines])' <<<"$d")" = '[["a.sh:2",["two"]]]' ] || fail "--excerpts does not give the card's reviewed lines: $d"
[ "$(wc -l < "$T/ssh-calls")" = 1 ] && grep -q "CONVEYOR_MAIN='/srv/cd' bash .*conveyor.sh' history excerpts 'c1 x'" "$T/ssh-calls" \
  || fail "--excerpts does not ask the host once, for the named record and the card quoted: $(cat "$T/ssh-calls")"
d=''; ! d=$(xrun nosuch c1 2>/dev/null) && [ -z "$d" ] || fail "a record the host file does not name gave reviewed lines: $d"
: > "$T/ssh-out"
d=''; ! d=$(xrun widgetshop c1 2>/dev/null) && [ -z "$d" ] || fail "a host that gave no answer was passed off as a card with no reviewed lines: $d"
) & started excerpts

# --- --reviews (#2032): a card's reviews with their findings and answers, which data.js does not carry: the named
# record's `conveyor.sh history reviews <card>` in one host command. Bugs: another record or kind was asked; the card
# reached the host unquoted; a host that gives no answer is passed off as a card with no review ---
( fresh reviews
jq -cn '{card: "c1 x", reviews: [{round: 1, verdict: "GO", findings: [], answers: [], loopEnd: null}]}' > "$T/ssh-out"
: > "$T/ssh-calls"
vrun() { env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" \
  CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 20)" bash "$DASH" --reviews "$@"; }
d=$(vrun widgetshop 'c1 x') || fail "--reviews widgetshop 'c1 x' exited non-zero"
[ "$(jq -c '.reviews | map([.round, .verdict])' <<<"$d")" = '[[1,"GO"]]' ] || fail "--reviews widgetshop 'c1 x' does not give the card's reviews: $d"
[ "$(wc -l < "$T/ssh-calls")" = 1 ] && grep -q "CONVEYOR_MAIN='/srv/cd' bash .*conveyor.sh' history reviews 'c1 x'" "$T/ssh-calls" \
  || fail "--reviews widgetshop 'c1 x' does not ask the host once, for the named record and the card quoted: $(cat "$T/ssh-calls")"
: > "$T/ssh-out"
d=''; ! d=$(vrun widgetshop c1 2>/dev/null) && [ -z "$d" ] || fail "--reviews widgetshop c1: a host that gave no answer was passed off as a card with no review: $d"
) & started reviews

# --- --debug: one debug run of the Tests page, which data.js does not carry: the named record's `conveyor.sh history
# debug <round>` in one host command. Bugs: another record or kind was asked; the round reached the host unquoted; a
# host whose answer has no debuggers is passed off as a run ---
( fresh debug
jq -cn '{round: "0123456789ab", moved: 2, debuggers: [{id: "0123456789ab", evidence: [{path: "a.sh", line: 2, at: "same"}]}]}' > "$T/ssh-out"
: > "$T/ssh-calls"
grun() { env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" \
  CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 20)" bash "$DASH" --debug "$@"; }
d=$(grun widgetshop 0123456789ab) || fail "--debug exited non-zero"
[ "$(jq -c '[.moved, .debuggers[0].evidence[0].at]' <<<"$d")" = '[2,"same"]' ] || fail "--debug widgetshop 0123456789ab does not give the host's debug run: $d"
[ "$(wc -l < "$T/ssh-calls")" = 1 ] && grep -q "CONVEYOR_MAIN='/srv/cd' bash .*conveyor.sh' history debug '0123456789ab'" "$T/ssh-calls" \
  || fail "--debug widgetshop 0123456789ab does not ask the host once, for the named record and the round quoted: $(cat "$T/ssh-calls")"
echo '{"round": "0123456789ab"}' > "$T/ssh-out"
d=''; ! d=$(grun widgetshop 0123456789ab 2>/dev/null) && [ -z "$d" ] || fail "--debug: a host answer with no debuggers was passed off as a debug run: $d"
) & started debug

# --- --bench (#326): the Benchmarks tab's history, or one run's tasks, which data.js does not carry: the named record's
# `conveyor.sh bench swe history` or `bench swe show <run>` in one host command. Bugs: another record was asked; the
# run reached the host unquoted; a host that gave no answer was passed off as no benchmarks ---
( fresh bench
brun() { env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$WS" CONVEYOR_SCRATCH="$SCR" \
  CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 20)" bash "$DASH" --bench "$@"; }
echo '{"runs":[],"arms":[]}' > "$T/ssh-out"; : > "$T/ssh-calls"
o=$(brun widgetshop) && [ "$o" = '{"runs":[],"arms":[]}' ] || fail "--bench does not give the record's history: $o"
o=$(brun widgetshop 'r20261117T090000-1') || fail "--bench <run> exited non-zero"
[ "$(wc -l < "$T/ssh-calls")" = 2 ] && grep -q "CONVEYOR_MAIN='/srv/cd' bash .*conveyor.sh' bench swe history$" "$T/ssh-calls" \
  && grep -q "CONVEYOR_MAIN='/srv/cd' bash .*conveyor.sh' bench swe show 'r20261117T090000-1'$" "$T/ssh-calls" \
  || fail "--bench does not ask the host once a read, for the named record and the run quoted: $(cat "$T/ssh-calls")"
o=''; ! o=$(brun nosuch 2>/dev/null) && [ -z "$o" ] || fail "a record the host file does not name gave benchmarks: $o"
: > "$T/ssh-out"
o=''; ! o=$(brun widgetshop 2>/dev/null) && [ -z "$o" ] || fail "a host that gave no benchmarks was passed off as none: $o"
) & started bench

# --- decision.sh digest (#3552): --no-picks omits the picker section and skips reading $RULINGS while preserving
# identical ledger output; default and --picks modes preserve picker output, ET date rollover, missing-ledger and
# error reporting. Bug caught: --no-picks still parsed $RULINGS into a temp file and discarded the result ---
( fresh digest
RL=$T/rulings.jsonl
cat > "$PPL" <<'EOF'
{"id":"open-1","askedAt":"2026-01-01T15:00:00Z","question":"Ship v2?","proposedDefault":"yes","source":"test","answeredAt":null,"answer":null}
{"id":"roll-1","askedAt":"2026-01-02T03:00:00Z","question":"Keep cache?","proposedDefault":"yes","source":"test","answeredAt":"2026-01-02T03:30:00Z","answer":"yes"}
{"id":"corr-1","askedAt":"2026-01-01T13:00:00Z","question":"Use dark theme?","proposedDefault":"no","source":"test","answeredAt":"2026-01-01T14:00:00Z","answer":"yes","history":[{"who":"owner","at":"2026-01-01T16:00:00Z","answer":"no"}]}
{"id":"next-1","askedAt":"2026-01-02T05:10:00Z","question":"Next day ask?","proposedDefault":"no","source":"test","answeredAt":"2026-01-02T05:30:00Z","answer":"no"}
EOF
cat > "$RL" <<'EOF'
{"id":"r-pick-1","source":"ask","utc":"2026-01-02T03:45:00Z","question":"Pick cache size?","answer":"Large"}
{"id":"r-dup","source":"ask","utc":"2026-01-01T18:00:00Z","question":"ship v2","answer":"yes"}
{"id":"r-void","source":"ask","void":true,"utc":"2026-01-01T18:30:00Z","question":"Void pick?","answer":"no"}
{"id":"r-stand","source":"standing","utc":"2026-01-01T19:00:00Z","question":"Standing rule?","answer":"yes"}
{"id":"r-next","source":"ask","utc":"2026-01-02T05:45:00Z","question":"Next day pick?","answer":"Small"}
EOF
dec() {
  env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/userhome" CONVEYOR_MAIN="$MAIN" CONVEYOR_LEDGER="$PPL" CONVEYOR_RULING_LOG="$RL" \
    timeout "$(loadlimit 10)" bash "$DECIDE" "$@"
}
full=$(dec digest 2026-01-01) || fail "decision.sh digest 2026-01-01 exited non-zero"
nopicks=$(dec digest 2026-01-01 --no-picks) || fail "decision.sh digest 2026-01-01 --no-picks exited non-zero"
picks_only=$(dec digest 2026-01-01 --picks "$PPL") || fail "decision.sh digest 2026-01-01 --picks exited non-zero"
[ "$full" = "$nopicks"$'\n'"$picks_only" ] \
  || fail "digest --no-picks plus --picks did not match full digest output (full: $full)"
want_ledger=$'# The owner\'s decisions, 2026-01-01 (ET)\n## Open (1)\n- open-1, asked 2026-01-01 10:00 ET: Ship v2? (default: yes)\n## Answered 2026-01-01 (2)\n- 11:00 corr-1: Use dark theme? -> yes (corrected; earlier: no)\n- 22:30 roll-1: Keep cache? -> yes'
want_picks=$'## Other picker answers 2026-01-01 (1)\n- 22:45 r-pick-1: Pick cache size? -> Large'
[ "$nopicks" = "$want_ledger" ] || fail "digest --no-picks output mismatch: $nopicks"
[ "$picks_only" = "$want_picks" ] || fail "digest --picks output mismatch: $picks_only"
# Bug caught (#3552): --no-picks read $RULINGS even though the picker section is omitted; a FIFO with no writer blocks
# open(O_RDONLY) until timeout if $RULINGS is opened or read.
mkfifo "$T/rulings.fifo"
nopicks_fifo=$(RL="$T/rulings.fifo" dec digest 2026-01-01 --no-picks) \
  || fail "digest --no-picks attempted to read \$RULINGS (blocked on FIFO or exited non-zero)"
[ "$nopicks_fifo" = "$nopicks" ] || fail "digest --no-picks with FIFO \$RULINGS differed from normal --no-picks: $nopicks_fifo"
# ET date rollover: 2026-01-02T05:30Z/05:45Z fall on 2026-01-02 ET; 03:30Z/03:45Z stayed on 2026-01-01 ET.
day2=$(dec digest 2026-01-02) || fail "decision.sh digest 2026-01-02 exited non-zero"
day2_np=$(dec digest 2026-01-02 --no-picks) || fail "decision.sh digest 2026-01-02 --no-picks exited non-zero"
want_day2_ledger=$'# The owner\'s decisions, 2026-01-02 (ET)\n## Open (1)\n- open-1, asked 2026-01-01 10:00 ET: Ship v2? (default: yes)\n## Answered 2026-01-02 (1)\n- 00:30 next-1: Next day ask? -> no'
want_day2_picks=$'## Other picker answers 2026-01-02 (1)\n- 00:45 r-next: Next day pick? -> Small'
[ "$day2_np" = "$want_day2_ledger" ] || fail "digest 2026-01-02 --no-picks rollover mismatch: $day2_np"
[ "$day2" = "$want_day2_ledger"$'\n'"$want_day2_picks" ] || fail "digest 2026-01-02 rollover mismatch: $day2"
# Missing ruling log without --no-picks reports NOT READ; --no-picks still succeeds with ledger output only.
missing_rl=$T/no-such-rulings.jsonl
unreadable=$(RL="$missing_rl" dec digest 2026-01-01) || fail "digest with missing \$RULINGS exited non-zero"
[ "$unreadable" = "$want_ledger"$'\n'"## Other picker answers 2026-01-01 (not read)"$'\n'"- NOT READ: $missing_rl" ] \
  || fail "digest with missing \$RULINGS did not report NOT READ: $unreadable"
nopicks_missing=$(RL="$missing_rl" dec digest 2026-01-01 --no-picks) || fail "digest --no-picks with missing \$RULINGS exited non-zero"
[ "$nopicks_missing" = "$want_ledger" ] || fail "digest --no-picks with missing \$RULINGS mismatch: $nopicks_missing"
# Missing ledger, invalid date, bad usage and malformed ledger still report errors.
rc=0; err=$(PPL="$T/missing.jsonl" dec digest 2026-01-01 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 1 ] && grep -qF "no ledger at $T/missing.jsonl" <<<"$err" || fail "missing ledger (default) gave rc=$rc err=$err"
rc=0; err=$(PPL="$T/missing.jsonl" dec digest 2026-01-01 --no-picks 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 1 ] && grep -qF "no ledger at $T/missing.jsonl" <<<"$err" || fail "missing ledger (--no-picks) gave rc=$rc err=$err"
rc=0; err=$(dec digest 2026-02-30 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 2 ] && grep -qF "is not a date" <<<"$err" || fail "bad date (default) gave rc=$rc err=$err"
rc=0; err=$(dec digest 2026-01-01 --no-picks extra 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 2 ] && grep -qF "usage:" <<<"$err" || fail "extra arg after --no-picks gave rc=$rc err=$err"
printf '%s\nnot-json\n' "$(head -n 1 "$PPL")" > "$T/bad.jsonl"
rc=0; err=$(PPL="$T/bad.jsonl" dec digest 2026-01-01 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 1 ] && grep -qF "malformed ledger (line 2)" <<<"$err" || fail "malformed ledger (default) gave rc=$rc err=$err"
rc=0; err=$(PPL="$T/bad.jsonl" dec digest 2026-01-01 --no-picks 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 1 ] && grep -qF "malformed ledger (line 2)" <<<"$err" || fail "malformed ledger (--no-picks) gave rc=$rc err=$err"
) & started digest

# --- #3553: deferred workspace discovery, backward chunked latest_cwd() with fallback, bounded flock publish_lock(),
# and subprocess-trimmed alive() ---
( fresh collector
stub git "printf '%s\n' \"\$*\" >> '$T/git-calls'; exec $(printf %q "$(type -P git)") \"\$@\""
dcall() { local script=$1 body=$2; shift 2; timeout "$(loadlimit 20)" bash -c 'source <(sed "/^case \"\${1:-}\" in/,\$d" "$0"); '"$body" "$script" "$@"; }
drun() { env -u CONVEYOR_HOOK_FIRE_LOG -u CONVEYOR_WORKSPACES -u CONVEYOR_SCRATCH -u CODEX_HOME HOME="$T/userhome" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 60)" bash "$DASH" "$@"; }
mkstream() { jq -cn --arg h "$1" --argjson s "$(snap)" --arg at "$NOWISO" '{host: $h, reachable: true, error: null, records: [{repo: "sample", snap: $s, steered: true, repoUrl: null, lastPushAt: null}], stream: {live: true, heardAt: $at, since: null, error: null}}'; }
# Bug caught (#3553): eager startup ran `git worktree list` and `state-dir` even for --work, --publish and --check,
# and broke hostfile precedence or explicit overrides.
jq -cn '{groups: [], other: []}' > "$T/ssh-out"
: > "$T/git-calls"
drun --work >/dev/null || fail "--work failed without CONVEYOR_WORKSPACES"
mkstream devbox > "$OUT/stream.json"
drun --publish || fail "--publish failed without CONVEYOR_WORKSPACES"
# --check with XDG hostfile overriding $MAIN/conveyor/host.json and no CONVEYOR_DASHBOARD_DIR skips state-dir & worktree scan.
mkdir -p "$T/xdg/conveyor"
jq -cn '{host: "xdgbox", ssh: "user@xdgbox", main: "/srv/main", records: [{repo: "sample", main: "/srv/main"}]}' > "$T/xdg/conveyor/host.json"
printf '%s\n%s\n%s\n@@end\n' "$(snap)" "$P_URL" 0 > "$T/ssh-out"
chk=$(OUT='' XDG_CONFIG_HOME="$T/xdg" drun --check) || fail "--check with XDG hostfile failed"
[[ $chk == *"xdgbox"*"user@xdgbox"* ]] || fail "--check did not preserve XDG hostfile precedence: $chk"
! grep -qF "worktree list" "$T/git-calls" || fail "non-limit commands ran git worktree list eagerly: $(cat "$T/git-calls")"
# Bug caught (E2): conveyor() built repoUrl as https://github.com/<slug>, linking a GHES remote to github.com.
GHE=ghe.example.com
printf '%s\ngit@%s:o/w.git\n%s\n@@end\n' "$(snap)" "$GHE" 0 > "$T/ssh-out"
chk=$(GH_HOST=$GHE XDG_CONFIG_HOME="$T/xdg" PATH="$BIN:$PATH" CONVEYOR_MAIN="$MAIN" CONVEYOR_DASHBOARD_DIR="$OUT" dcall "$DASH" 'RUN=$(mktemp -d "$OUT/.run.XXXXXX"); conveyor') \
  && [ "$(jq -r '.records[0].repoUrl' <<<"$chk")" = "https://$GHE/o/w" ] \
  || fail "conveyor() built the wrong repoUrl for GH_HOST=$GHE: $chk"
# Bug caught (self-heals h5d649c3231a9): local conveyor() built GHURLRE from GH_HOST alone, ignoring pack tracker.host.
mkdir -p "$T/loc/.conveyor" "$T/loc-xdg/conveyor"
jq --arg h "$GHE" '.tracker = {type: "github", host: $h}' "$SOURCE/.conveyor/project.json" > "$T/loc/.conveyor/project.json"
jq -cn --arg m "$T/loc" '{host: "localbox", main: $m, records: [{repo: "sample", main: $m}]}' > "$T/loc-xdg/conveyor/host.json"
chk=$(XDG_CONFIG_HOME="$T/loc-xdg" PATH="$BIN:$PATH" CONVEYOR_MAIN="$T/loc" CONVEYOR_DASHBOARD_DIR="$OUT" _S="$(snap)" _U="git@$GHE:o/w.git" \
  dcall "$DASH" 'unset GH_HOST; onhost() { printf "%s\n%s\n0\n@@end\n" "$_S" "$_U"; }; RUN=$(mktemp -d "$OUT/.run.XXXXXX"); conveyor') \
  && [ "$(jq -r '.records[0].repoUrl' <<<"$chk")" = "https://$GHE/o/w" ] \
  || fail "local conveyor() ignored tracker.host without GH_HOST: $chk"

# Deferred limit() discovery: discovers Fast-lane parent when unset, honors CONVEYOR_WORKSPACES/CONVEYOR_SCRATCH overrides when set.
g worktree add -q --detach "$T/wt-base/Fast-lane"
stub python3 'if [ "${1-}" = "'"$SOURCE"'/.claude/scripts/dashboard_limit.py" ] && [ "${2-}" = build ]; then
  printf "%s\t%s\n" "${PP_SCRATCH:-}" "${10-}" > "'"$T"'/limit-args"; echo "{}"; exit 0
fi
case "${1-}" in */dashboard_limit.py) exit 1 ;; esac; exec '"$(printf %q "$REALPY")"' "$@"'
quiet
: > "$T/git-calls"
drun || fail "collect without overrides failed"
grep -qF "worktree list" "$T/git-calls" || fail "collect with unset CONVEYOR_WORKSPACES did not resolve worktrees in limit()"
[ "$(cat "$T/limit-args")" = "${TMPDIR:-/tmp}/conveyor/scratch/${MAIN//[^A-Za-z0-9]/-}"$'\t'"$T/wt-base" ] \
  || fail "deferred workspace/scratch discovery gave wrong paths: $(cat "$T/limit-args")"
: > "$T/git-calls"
run CONVEYOR_WORKSPACES="$T/ov-ws" CONVEYOR_SCRATCH="$T/ov-scr"
! grep -qF "worktree list" "$T/git-calls" || fail "collect with explicit CONVEYOR_WORKSPACES still ran git worktree list"
[ "$(cat "$T/limit-args")" = "$T/ov-scr"$'\t'"$T/ov-ws" ] || fail "explicit overrides lost: $(cat "$T/limit-args")"

# Worktree layout vs installed-plugin layout: worktree copy uses primary checkout's BOARD/VIEW_SRC; non-git install keeps its own.
mkdir -p "$MAIN/.claude/dashboard" "$T/wt-base/Fast-lane/.claude/scripts" "$T/inst/.claude/scripts" "$T/inst/conveyor/lib" "$T/wt-base/Fast-lane/conveyor/lib"
for d in "$T/wt-base/Fast-lane" "$T/inst"; do
  cp "$SOURCE/.claude/scripts/dashboard.sh" "$SOURCE/.claude/scripts/dashboard_panels.sh" "$SOURCE/.claude/scripts/dashboard_service.sh" "$SOURCE/.claude/scripts/dashboard_ssh.sh" "$SOURCE/.claude/scripts/dashboard_limit.sh" "$d/.claude/scripts/"
  cp "$SOURCE/conveyor/lib/ghremote.sh" "$SOURCE/conveyor/lib/heals.sh" "$SOURCE/conveyor/lib/hostlocal.sh" "$SOURCE/conveyor/lib/portable.sh" "$d/conveyor/lib/"
done
wt_res=$(unset CONVEYOR_MAIN; CONVEYOR_DASHBOARD_DIR="$OUT" dcall "$T/wt-base/Fast-lane/.claude/scripts/dashboard.sh" 'ensure_board; printf "%s\t%s\t%s\n" "$PP_MAIN" "$BOARD" "$VIEW_SRC"')
[ "$wt_res" = "$MAIN"$'\t'"$MAIN/.claude"$'\t'"$MAIN/.claude/dashboard" ] || fail "worktree board resolution mismatch: $wt_res"
inst_res=$(CONVEYOR_MAIN="$MAIN" CONVEYOR_DASHBOARD_DIR="$OUT" dcall "$T/inst/.claude/scripts/dashboard.sh" 'ensure_board; printf "%s\t%s\n" "$BOARD" "$VIEW_SRC"')
[ "$inst_res" = "$T/inst/.claude"$'\t'"$T/inst/.claude/dashboard" ] || fail "installed-plugin layout took checkout BOARD: $inst_res"

# Bug caught (#3553): latest_cwd() scanned whole transcripts from byte 0; naive tail slicing can miss boundary-straddling or distant cwds.
"$REALPY" - "$T" <<'PY'
import json, os, sys
t, pad = sys.argv[1], '{"type":"progress","msg":"' + ('x' * 980) + '"}\n'
straddle = json.dumps({"cwd": "/straddle", "pad": "y" * 3000}) + '\n'
for name, body in [
    ('tail.jsonl', '{"cwd":"/early"}\n' + pad * 80 + '{"cwd":"/tail-dir"}\n{"cwd":123}\n{"cwd":"bad\\nline"}\n{"text":"\\"cwd\\":\\"/fake\\""}\n'),
    ('straddle.jsonl', '{"cwd":"/older"}\n' + pad * 20 + straddle + pad * 64),
    ('distant.jsonl', '{"cwd":"/distant"}\n' + pad * 1150 + '{"cwd":"bad\\nline"}\n'),
    ('empty.jsonl', ''),
]:
    open(os.path.join(t, name), 'w').write(body)
PY
stub grep "printf '%s\n' \"\$*\" >> '$T/grep-calls'; exec $(printf %q "$(type -P grep)") \"\$@\""
: > "$T/grep-calls"
cwd_out=$(PATH="$BIN:$PATH" CONVEYOR_MAIN="$MAIN" CONVEYOR_DASHBOARD_DIR="$OUT" dcall "$DASH" \
  'printf "%s\t%s\t%s\t%s\t%s\n" "$(latest_cwd "$1/tail.jsonl")" "$(latest_cwd "$1/straddle.jsonl")" "$(latest_cwd "$1/distant.jsonl")" "$(latest_cwd "$1/empty.jsonl")" "$(latest_cwd "$1/missing.jsonl")"' "$T")
rm -f "$BIN/grep"
[ "$cwd_out" = $'/tail-dir\t/straddle\t/distant\t\t' ] || fail "latest_cwd tail/straddle/distant/empty mismatch: $cwd_out"
! grep -qF "tail.jsonl" "$T/grep-calls" || fail "latest_cwd scanned tail.jsonl whole instead of reading tail chunks"
grep -qF "distant.jsonl" "$T/grep-calls" || fail "latest_cwd did not fall back to full-file scan for distant.jsonl"

# Bug caught (#3553, #3819): publish_lock() must fail bounded without writing data.js, release in publish_unlock(),
# and build panels() outside .publish.lock so slow jq runs never block concurrent builds.
mkfifo "$T/lck.ready" "$T/lck.go" "$T/lck.enter"
( exec {hfd}>>"$OUT/cache/.publish.lock"; flock -x "$hfd"; echo ok > "$T/lck.ready"; read -r _ < "$T/lck.go"; exec {hfd}>&- ) &
HPID=$!
trap 'kill "${HPID:-}" "${PPID_PUB:-}" 2>/dev/null || true' EXIT
read -r _ < "$T/lck.ready"
rm -f "$OUT/data.js"
# Earlier collector checks can outlast STREAM_FRESH. A stale feed skips the lock and returns success.
touch -c "$OUT/stream.json"
rc=0
lerr=$(CONVEYOR_MAIN="$MAIN" CONVEYOR_DASHBOARD_DIR="$OUT" dcall "$DASH" 'PUBLISH_LOCK_WAIT=1; ensure_board; republish' 2>&1) || rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$OUT/data.js" ] && [[ $lerr == *".publish.lock"* ]] || fail "contended republish did not fail bounded without writing data.js: rc=$rc err=$lerr"
mkstream before-lock > "$OUT/stream.json.new" && mv -f "$OUT/stream.json.new" "$OUT/stream.json"
stub flock "rf=$(printf %q "$(type -P flock)"); if \"\$rf\" -n \"\${@: -1}\" 2>/dev/null; then exit 98; fi; echo in > '$T/lck.enter'; exec \"\$rf\" \"\$@\""
drun --publish &
PPID_PUB=$!
exec {efd}<>"$T/lck.enter"; read -t 15 -r _ <&"$efd" || fail "--publish did not finish panels() while lock was held"; exec {efd}>&-
mkstream after-unlock > "$OUT/stream.json.new" && mv -f "$OUT/stream.json.new" "$OUT/stream.json"
rm -f "$BIN/flock"
echo go > "$T/lck.go"
wait "$HPID" && wait "$PPID_PUB" || fail "--publish failed after lock release"
grep -qF '"host":"before-lock"' "$OUT/data.js" || fail "--publish did not swap its prebuilt snapshot after lock release"
CONVEYOR_MAIN="$MAIN" CONVEYOR_DASHBOARD_DIR="$OUT" dcall "$DASH" 'publish_lock && ! flock -n "$CACHE/.publish.lock" true && publish_unlock && flock -n "$CACHE/.publish.lock" true' || fail "publish_lock/publish_unlock did not hold and release $CACHE/.publish.lock"

# Bug caught (#3553): alive() forked cat/date/subshells every 15 s; verify valid DASH_ALIVE JSON with failing cat and date stubs.
stub cat 'exit 99'
stub date 'exit 99'
printf '12345\n' > "$OUT/.view"
printf '"cycleStartedAt":"2026-01-01T00:00:00Z","lastCycleSec":4' > "$OUT/.cycle"
printf '{"heardAt":"2026-01-01T00:00:00Z","host":"devbox"}\n' > "$OUT/stream-alive.json"
printf '{"idle":true,"since":"2026-01-01T00:00:00Z"}\n' > "$OUT/idle.json"
PATH="$BIN:$PATH" CONVEYOR_MAIN="$MAIN" CONVEYOR_DASHBOARD_DIR="$OUT" dcall "$DASH" 'alive' || fail "alive() forked cat or date or failed"
rm -f "$BIN/cat" "$BIN/date"
sed -e '1s/^window\.DASH_ALIVE = //' -e '$s/;$//' "$OUT/alive.js" | jq -e '
  (.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")) and .view == "12345" and (.snapshotAgeSec | type == "number")
  and .stream == {heardAt: "2026-01-01T00:00:00Z", host: "devbox"} and .idleSec == 600 and .lastCycleSec == 4' >/dev/null \
  || fail "alive.js shape wrong: $(cat "$OUT/alive.js" 2>&1)"
) & started collector

# Every part ended and passed; a part that failed stopped at its FAIL line, above.
bad=()
for p in "${PARTS[@]}"; do wait "${p#*:}" || bad+=("${p%%:*}"); done
[ ${#bad[@]} -eq 0 ] || fail "these parts failed (their FAIL lines are above): ${bad[*]}"
echo "ok: dashboard"
