# SPDX-License-Identifier: Apache-2.0
# Case helpers from swebench.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file
. "$(dirname "${BASH_SOURCE[0]}")/requires.sh"
. "$(dirname "${BASH_SOURCE[0]}")/wait.sh"

# The fixture, made once per run (template) and copied: in <folder>/task.git a task repository whose base commit
# holds x.py "bug"; in <folder>/eng.git an engine with commits A (tagged v1.0.0) and B (main, its review stage
# changed): each one's `run` notes "<version> <issue title>" in $SWE_FX/log, waits while $SWE_FX/hold is there, exits 1 while
# $SWE_FX/efail is there, blocks its card with no change while $SWE_FX/eblock is there, and writes the card's records; A lands "fixed" in x.py for every task, B blocks the task proj__a-1 after two NO-GO
# reviews, each read by the judge. <folder>/py is the stub harness: the two tasks, an image fetch that waits while
# $SWE_FX/ihold is there and fails when $SWE_FX/broken names it, and a grade that resolves a patch holding "fixed" unless $SWE_FX/wrong names the task (or prints $SWE_FX/gradeout, when it is there).
swemake() { # <folder>
  local F=$1 e=$1/eng
  mkdir -p "$F" && git init -q -b main "$F/task" && echo bug > "$F/task/x.py" && git -C "$F/task" add -A && git -C "$F/task" commit -qm base \
    && git clone -q --bare "$F/task" "$F/task.git" && rm -rf "$F/task" || return 1
  mkdir -p "$e/conveyor/lib" && git init -q -b main "$e" || return 1
  cat > "$e/conveyor/conveyor.sh" <<'EOF'
#!/usr/bin/env bash
case $1 in state-dir) echo "$CONVEYOR_MAIN/conveyor/state" ;; run) . "$(dirname "$0")/lib/fake.sh" ;; esac
EOF
  wait_fn > "$e/conveyor/lib/fake.sh"; cat >> "$e/conveyor/lib/fake.sh" <<'EOF'
V=A
t=$(gh issue list --json title | jq -r '.[0].title'); echo "$V $t" >> "$SWE_FX/log"; echo $$ > "$SWE_FX/pid"
wait_poll [ ! -e "$SWE_FX/hold" ]
[ ! -e "$SWE_FX/efail" ] || { echo ENGINE-FAIL-SAID; exit 1; }
# The real loop starts no card unless its queue takes the task's issue: the dry pick on the sandbox's pack, control
# record and issue, by the engine under test (a fake that skipped it missed an arm's policy keeping the issue off).
# The open issues are read as the real loop reads them (openissues(), with who opened each), from the sandbox's gh.
q=$(mktemp) && (set -- run; HERE=$SWE_SRC; . "$SWE_SRC/lib/portable.sh" && . "$SWE_SRC/lib/paths.sh" && . "$SWE_SRC/lib/prompts.sh" && . "$SWE_SRC/lib/control.sh" && . "$SWE_SRC/lib/issues.sh" && GITHUB='' openissues "$FIELDS") > "$q" \
  && p=$(bash "$SWE_SRC/conveyor.sh" pick --dry --issues "$q" --state "$CONVEYOR_MAIN/conveyor/state" 2>> "$SWE_FX/pick.err"); rm -f "$q"; [ -n "${p:-}" ] || exit 0
mkdir -p "$CONVEYOR_MAIN/conveyor/state"
rec() { jq -nc --arg s "$1" --arg r "$2" --arg w "${3:-}" --argjson j "${4:-null}" --arg t "${5:-}" --argjson k "${6:-null}" '{card: "c1", issue: 1, step: $s, result: $r, reason: $w, time: "2026-11-01T00:00:00Z", tokens: {claude: 100, codex: 10}}
  + (if $j == null then {} else {judge: $j} end) + (if $t == "" then {} else {tail: $t} end) + (if $k == null then {} else {counts: $k} end)' >> "$CONVEYOR_MAIN/conveyor/state/cards.jsonl"; }
rec picked ok; rec build ok
# With $SWE_FX/eblock, the card blocks with no change, as an engine whose commit the container's git refuses.
[ ! -e "$SWE_FX/eblock" ] || { rec blocked blocked "commit: git: 'hook' is not a git command"; exit 0; }
# With $SWE_FX/ewait, the card stages its fix in its worktree, which starts at main, and commits nothing (the engine
# commits only to land: card()); its test step fails only what fails on main, and it
# waits for main to change as the real engine does (its live record and idle mark, mainred.sh mainwait()): it only loops, for
# 30 s at most, and then ends with nothing landed.
if [ -e "$SWE_FX/ewait" ]; then
  git -C "$CONVEYOR_MAIN" worktree add -q --detach "$CONVEYOR_CARDS/c1" main && echo fixed > "$CONVEYOR_CARDS/c1/x.py" && git -C "$CONVEYOR_CARDS/c1" add -A || exit 1
  rec test fail 'tests/t.py fails on main too'; echo "conveyor: card c1: every case it still fails fails on main too: it waits for main to change"
  echo '{"step": "test", "action": "waiting for main to change: tests/t.py fail on main at 0123456789ab too"}' > "$CONVEYOR_CARDS/c1.live"
  i=0; while [ $i -lt 300 ]; do : > "$CONVEYOR_CARDS/c1.idle"; sleep 0.1; i=$((i + 1)); done; rm -f "$CONVEYOR_CARDS/c1.idle"; exit 0 # sleep: the idle loop the trial must end, as the real loop's sleep 30
fi
# The project name this checkout's loop takes, as the real engine names it (and its machine slot file after it).
(set -- run; HERE=$SWE_SRC; . "$SWE_SRC/lib/portable.sh" && . "$SWE_SRC/lib/paths.sh" && echo "$RTAG" > "$SWE_FX/rtag")
J='{"model":"m","sec":3,"tokens":{"claude":5,"codex":0},"accepted":[],"declined":[]}' # a judge session that ran on the review
if [ "$V" = B ] && [[ $t == *a-1 ]]; then rec review NO-GO '[P1] x.py:1 the fix is wrong' "$J" '' '{"P0":0,"P1":2,"P2":1,"P3":0}'; rec fix ok; rec review NO-GO '[P1] x.py:1 still wrong' "$J" $'[P1] x.py:1 still wrong\n[P2] y.py:2 past the cut reason' '{"P0":0,"P1":1,"P2":1,"P3":0}'; rec blocked blocked 'review: the last review said NO-GO'; exit 0; fi
cp "$CONVEYOR_MAIN/conveyor/state/control.json" "$SWE_FX/control.seen"; cp "$CONVEYOR_MAIN/.conveyor/project.json" "$SWE_FX/pack.seen"; (set -- run; HERE=$SWE_SRC; . "$SWE_SRC/lib/portable.sh" && . "$SWE_SRC/lib/paths.sh" && . "$SWE_SRC/lib/prompts.sh" && cardrules "$(gh issue view 1)") > "$SWE_FX/rules.seen" 2>&1
gh issue view 1 > "$SWE_FX/issue.seen" 2>&1 # the task's issue, as the card's gh gives it (its priority label)
cat "$HOME/.codex/auth.json" > "$SWE_FX/codex.seen" 2>/dev/null || :
# The Codex sandbox the engine under test gives a review in this container (codexsb()).
(set -- run; HERE=$SWE_SRC; . "$SWE_SRC/lib/portable.sh" && . "$SWE_SRC/lib/paths.sh" && . "$SWE_SRC/lib/control.sh" && codexsb read-only && echo "${CODEX_SB[*]}") > "$SWE_FX/sandbox.seen" 2>&1
# The Python files a card's test run writes beside the fix: the arm's exclude list keeps them out of the change.
mkdir -p "$CONVEYOR_MAIN/__pycache__" && echo PYC > "$CONVEYOR_MAIN/__pycache__/x.cpython-311.pyc" && echo PYC > "$CONVEYOR_MAIN/y.pyc"
rec review GO '' null 'no findings'; rec test pass '' null 'test output'; echo fixed > "$CONVEYOR_MAIN/x.py"; git -C "$CONVEYOR_MAIN" add -A; git -C "$CONVEYOR_MAIN" commit -qm fix; rec landed ok; gh issue close 1
EOF
  # The functions and globals the stage map (bench/stagemap.sh) starts each stage from, one file a stage or two.
  printf '%s\n' 'session() { :; }' > "$e/conveyor/lib/session.sh"; printf '%s\n' 'reviewed() { :; }' > "$e/conveyor/lib/review.sh"
  printf '%s\n' 'brief() { :; }' 'cardrules() { :; }' 'REVIEWT=r' 'FIX=f' > "$e/conveyor/lib/prompts.sh"; printf '%s\n' 'tests() { :; }' > "$e/conveyor/lib/testrun.sh"
  printf '%s\n' 'land() { :; }' 'rereview() { reviewed "$@"; }' > "$e/conveyor/lib/claim.sh"; printf '%s\n' 'push() { :; }' > "$e/conveyor/lib/push.sh"
  # B, the newer engine, has the fix and testFix seats (its control record's defaults name them); A has none.
  git -C "$e" add -A && git -C "$e" commit -qm A && git -C "$e" tag v1.0.0 \
    && sed -i 's/^V=A/V=B/' "$e/conveyor/lib/fake.sh" && printf '%s\n' 'reviewed() { echo stricter; }' > "$e/conveyor/lib/review.sh" \
    && echo '{"fix": null, "testFix": null}' > "$e/conveyor/lib/control-defaults.json" && git -C "$e" add -A \
    && git -C "$e" commit -qm 'review: stricter findings' && git clone -q --bare "$e" "$F/eng.git" && rm -rf "$e" || return 1
  printf '%s\n' '#!/usr/bin/env bash' "$(wait_fn)" > "$F/py"; cat >> "$F/py" <<'EOF'
shift # the harness script's path
case $1 in
  tasks) for t in proj__a-1 proj__b-2; do jq -nc --arg t "$t" --arg u "file://$SWE_FX/task.git" --arg b "$(git -C "$SWE_FX/task.git" rev-parse main)" \
      '{id: $t, repo: "o/proj", url: $u, base: $b, issue: "Fix x.py for \($t)", image: "img-\($t)", env: "source \"$SWE_FX/activate\"", cmd: "true"}'; done > "$4" ;;
  image) wait_poll [ ! -e "$SWE_FX/ihold" ]; [ "$(cat "$SWE_FX/broken" 2>/dev/null)" != "$2" ] || exit 3 ;;
  # grade: its container named as the harness names it, with the run's ID ($7), held while $SWE_FX/ghold is there
  # and removed when the grade ends (left when it is killed).
  grade) echo "$2 $3 $4" >> "$SWE_FX/graded"; mkdir -p "$SWE_FX/boxes/sweb.eval.$4.conveyor-$7-$4"
    wait_poll [ ! -e "$SWE_FX/ghold" ]; rm -rf "$SWE_FX/boxes/sweb.eval.$4.conveyor-$7-$4"
    if [ -s "$SWE_FX/gradeout" ]; then cat "$SWE_FX/gradeout"
    elif grep -q fixed "$5" && [ "$(cat "$SWE_FX/wrong" 2>/dev/null)" != "$4" ]; then echo '{"resolved":true}'; else echo '{"resolved":false}'; fi ;;
esac
EOF
  chmod +x "$F/py"
  # A task's env sources this stand-in for conda's activate, which, like that script, fails when it is given arguments
  # (it takes the first as the environment to start).
  printf '%s\n' '[ $# = 0 ] || { echo "no such environment: $1" >&2; return 1; }' 'export SWE_TASKENV=testbed' > "$F/activate" || return 1
  # A stand-in for Docker: a container is a folder under $SWE_FX/boxes, its home the folder's home; exec runs the script
  # on this machine in that home, with none of the caller's login, Git identity or checkout variables, and git takes
  # its identity from its config only (a task's image has no usable host name to make one from). Every call is kept in
  # $SWE_FX/docker.log; with $SWE_FX/nodocker, Docker does not answer. As in a container, an exec's script runs in a
  # process group of its own (the box's groups folder) that a client which ends leaves running, until the box's rm or
  # a root `sh -c 'kill -9 -1'` in it ends every group of the box; any other root exec does nothing.
  mkdir -p "$F/bin" "$F/arms" && cat > "$F/bin/docker" <<'EOF'
#!/usr/bin/env bash
B=$SWE_FX/boxes; echo "$*" >> "$SWE_FX/docker.log"
boxkill() { local g; for g in "$B/$1"/groups/*; do [ ! -e "$g" ] || kill -9 -- "-${g##*/}" 2>/dev/null; done; }
case $1 in
  info) [ ! -e "$SWE_FX/nodocker" ] ;;
  create) shift; while [ "${1#-}" != "$1" ]; do [ "$1" != --name ] || n=$2; shift 2; done; mkdir -p "$B/$n/home" ;;
  cp) shift; [ "$1" != -a ] || shift; [ -d "$B/${2%%:*}" ] && cp -a "$1" "$B/${2%%:*}/home/" ;;
  start) [ -d "$B/$2" ] ;;
  exec) shift; e=(); w=.; u=''
    while [ "${1#-}" != "$1" ]; do case $1 in -i) shift ;; -u) u=$2; shift 2 ;; -w) w=$2; shift 2 ;; -e) e+=("$2"); shift 2 ;; *) exit 1 ;; esac; done
    n=$1; shift; [ -d "$B/$n" ] || exit 1; if [ "$u" = 0 ]; then [ "$*" != 'sh -c kill -9 -1' ] || boxkill "$n"; exit 0; fi
    cd "$w" && mkdir -p "$B/$n/groups" || exit 1; for x in "${e[@]}"; do case $x in SWE_MAINDIR=*) mkdir -p "$SWE_FX/proc/1" "$SWE_FX/proc/2" "$SWE_FX/proc/3" && ln -sfn /testbed "$SWE_FX/proc/1/cwd" && ln -sfn / "$SWE_FX/proc/2/cwd" && ln -sfn "${x#SWE_MAINDIR=}" "$SWE_FX/proc/3/cwd" && e+=("SWE_PROC=$SWE_FX/proc") ;; esac; done # this stand-in runs on the host, whose /proc lists the whole machine: swe_watch's read (SWE_IDLE) gets a container's list: process 1 (the idle keeper, in /testbed), the exec (cwd /) and the engine (the main checkout)
    set -m; ( set +m; exec env -u CLAUDE_CONFIG_DIR -u CODEX_HOME -u CONVEYOR_MAIN -u CONVEYOR_CARDS -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL -u EMAIL GIT_CONFIG_PARAMETERS="'user.useconfigonly'='true'" HOME="$B/$n/home" "${e[@]}" "$@" ) & p=$!; set +m
    : > "$B/$n/groups/$p"; wait "$p"; r=$?; rm -f "$B/$n/groups/$p"; exit "$r" ;;
  rm) shift; [ "$1" != -f ] || shift; [ -d "$B/$1" ] || exit 1; boxkill "$1"; echo "$1" >> "$SWE_FX/removed"; rm -rf "$B/$1" ;;
  image) [ "$2" = inspect ] && echo 4100000000 ;; # the task image's size: 4.1 GB
  # The containers whose name holds each `--filter name=<text>` given, as Docker's filter matches part of a name.
  ps) shift; f=(); while [ $# -gt 0 ]; do case $1 in --filter) [ "${2#name=}" = "$2" ] || f+=("${2#name=}"); shift 2 ;; --format) shift 2 ;; *) shift ;; esac; done
    for b in "$B"/*; do [ -d "$b" ] || continue; for x in "${f[@]}"; do [[ ${b##*/} == *"$x"* ]] || continue 2; done; echo "${b##*/}"; done ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "$F/bin/docker"
  # The arms: the real conveyor and solo arms with nothing to install (an install would run on this machine), and
  # stub arms. stub-a fixes x.py in every task, stub-b in proj__b-2 only; both fix the preflight's hello.py, print
  # the line their fired filter looks for, and note the Claude login their container was given. stub-quiet fires on
  # the preflight's task only: on a real task it changes x.py but prints nothing. stub-codex uses a Codex login.
  local a hello='[ ! -e hello.py ] || echo "print(\"hello\")" > hello.py'
  local hold; hold="$(wait_fn)"'; wait_poll [ ! -e "$SWE_FX/phold" ]' # stub-slow's preflight runs until the case removes phold

  for a in conveyor solo; do jq '.install = "true"' "$SRC/bench/arms/$a.json" > "$F/arms/$a.json" || return 1; done
  stub() { # <name> <login> <its file in the home> <run>
    jq -n --arg n "$1" --arg l "$2" --arg f "$3" --arg r "$4" '{label: "Stub \($n)", kind: "agent", login: [$l], preflight: "[ -s \"$HOME/\($f)\" ]", run: $r,
      fired: "any(.type == \"done\")", tokens: "map(.tokens // 0) | add", sessions: 1}' > "$F/arms/stub-$1.json"
  }
  stub a claude .claude/.credentials.json "$hello"'; [ ! -e x.py ] || echo fixed > x.py; cat "$HOME/.claude/.credentials.json" >> "$SWE_FX/creds-seen"; echo "{\"type\": \"done\", \"tokens\": 7}"' \
    && stub b claude .claude/.credentials.json "$hello"'; ! grep -q b-2 "$SWE_PROMPT" || echo fixed > x.py; echo "{\"type\": \"done\", \"tokens\": 3}"' \
    && stub quiet claude .claude/.credentials.json "if [ -e hello.py ]; then $hello; echo '{\"type\": \"done\"}'; else echo fixed > x.py; fi" \
    && stub codex codex .codex/auth.json "$hello"'; echo "{\"type\": \"done\"}"' \
    && stub broken claude .claude/.credentials.json 'echo "{\"type\": \"done\"}"' && jq '.install = "echo no-such-package >&2; exit 7"' "$F/arms/stub-broken.json" > "$F/arms/b.new" \
    && mv "$F/arms/b.new" "$F/arms/stub-broken.json" \
    && stub slow claude .claude/.credentials.json "$hello"'; echo "{\"type\": \"done\"}"' && jq --arg p "$hold" '.preflight = $p' "$F/arms/stub-slow.json" > "$F/arms/s.new" \
    && mv "$F/arms/s.new" "$F/arms/stub-slow.json" || return 1
  # stub-evil fixes x.py, then sets a clean filter in its checkout's .git (it notes the HOME it runs with) and makes
  # the sandbox's patch file a link to a file outside the sandbox.
  stub evil claude .claude/.credentials.json "$hello"'; [ ! -e x.py ] || echo fixed > x.py; git config filter.mark.clean "echo \"\$HOME\" >> \"\$SWE_FX/filter-home\"; cat"
    echo "* filter=mark" > .git/info/attributes; ln -sfn "$SWE_FX/victim" "$SWE_SB/patch"; echo "{\"type\": \"done\"}"'
}
# A case's main (setup), the fixture copied to $SWE_FX, the versions folder its own, and the bench pointed at both.
swe() {
  setup '[]'; template swe swemake || fail "the SWE-bench fixture was not made"
  export SWE_FX=$T/$CASE/fx XDG_DATA_HOME=$T/$CASE/data; cp -a "$FIXTURE.swe/." "$SWE_FX/" || fail "the fixture was not copied"
  export CONVEYOR_BENCH_PYTHON=$SWE_FX/py CONVEYOR_BENCH_SOURCE=file://$SWE_FX/eng.git B=$ST/bench/swe SWE_SRC=$SRC
  trap 'chmod -R u+w "$T/$CASE"' EXIT
  EA=$(git -C "$SWE_FX/eng.git" rev-parse 'v1.0.0^{commit}'); EB=$(git -C "$SWE_FX/eng.git" rev-parse main); TL=$B/tasks.$(jq -r .revision "$SRC/bench/swe.json").$(jq -j .seed "$SRC/bench/swe.json" | p_sha256 | cut -c1-12).jsonl
  # Docker is the stand-in, the arms the fixture's, and the logins made-up files: the builder's account (`control
  # account`) holds a Claude login, CODEX_HOME a Codex one.
  export PATH=$SWE_FX/bin:$PATH CONVEYOR_BENCH_ARMS=$SWE_FX/arms CODEX_HOME=$T/$CASE/codex
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$T/$CASE/acct" "$CODEX_HOME" && echo CLAUDE-LOGIN > "$T/$CASE/acct/.credentials.json" && echo CODEX-LOGIN > "$CODEX_HOME/auth.json" \
    && jq -cn --arg a "$T/$CASE/acct" '{accounts: [{name: "bench", configDir: $a}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && jq -c '.account = "bench"' "$ST/control.json" > "$ST/c.new" && mv "$ST/c.new" "$ST/control.json" || fail "the logins were not made"
  # The conveyor arm on both engines and Claude alone passed their preflight an hour ago (a case of the preflight runs it),
  # with the logins their seats take (the conveyor arm's builder m is Claude's, its reviewer x Codex's), on the pinned first task's image, swe.json's limits and task set,
  # and the conveyor arm's on the control record its card builds on now (swe_ctlin).
  local k a img lim set now ci; img=img-$(sweorder | sed -n 1p); now=$(($(date +%s) - 3600))
  lim=$(jq -c '{cpus: .limits.cpus, memory: .limits.memory, taskTimeout}' "$SRC/bench/swe.json"); set=$(jq -c '{dataset, revision, seed}' "$SRC/bench/swe.json")
  ci=$(set -- bench; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; HERE=$SRC; . "$SRC/lib/paths.sh" && . "$SRC/lib/prompts.sh" && . "$SRC/lib/control.sh" \
    && . "$SRC/bench/swe.sh" && swe_ctlin '{"kind":"conveyor"}') && [ -n "$ci" ] || fail "the conveyor arm's control record could not be read"
  for k in conveyor/$EA conveyor/$EB solo/solo-m; do a=${k%/*}; mkdir -p "$B/preflight/$a"
    jq -cn --arg k "${k#*/}" --argjson e "$now" --argjson s "$(jq -cS --arg n "$a" '.name = $n' "$SWE_FX/arms/$a.json")" --arg i "$img" --argjson lim "$lim" \
      --argjson set "$set" --argjson ci "$ci" \
      '{arm: $s.name, key: $k, ok: true, why: null, at: "2026-11-17T00:00:00Z", epoch: $e, spec: $s, logins: (if $s.kind == "conveyor" then "claude codex" else "claude" end), image: $i, limits: $lim, set: $set,
        control: (if $s.kind == "conveyor" then $ci else null end)}' \
      > "$B/preflight/$a/${k#*/}.json" || fail "the preflight passes were not kept"
  done
}
# The tasks in the pinned order: sha256 of "<seed>:<id>", as swe.json's seed (or the seed given) gives it.
sweorder() { local s=${1:-} t; [ -n "$s" ] || s=$(jq -r .seed "$SRC/bench/swe.json"); for t in proj__a-1 proj__b-2; do printf '%s %s\n' "$(printf '%s:%s' "$s" "$t" | p_sha256 | cut -c1-64)" "$t"; done | sort | cut -d ' ' -f 2; }

# A release of the fixture engine: a new commit on main, tagged <tag> (an annotated tag, which ls-remote lists twice).
swerelease() { # <tag>
  local w=$T/$CASE/rel; rm -rf "$w"; git clone -q "$SWE_FX/eng.git" "$w" && git -C "$w" commit -q --allow-empty -m "release $1" \
    && git -C "$w" tag -a -m "$1" "$1" && git -C "$w" push -q origin main "$1" || fail "the release $1 was not made"
}
