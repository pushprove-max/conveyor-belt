# SPDX-License-Identifier: Apache-2.0
# Landing fixtures shared by engine tests.

landturn_in() { # <commands for B>
  # These fixtures test the landing order and have no release notes model.
  loop control rules relnotes=off >/dev/null || fail "could not turn notes off"
  # cardland()'s variables, as card() sets them (lib/card.sh); its waits, the reading and the room under the cap are
  # stand-ins. A lands just before B takes the lock.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    redbrief() { :; }; began() { :; }; landextra() { :; }; caphold() { :; }; reading() { :; }
    releasewait() { [ "$c" = c7 ] && [ ! -e "$STUB/a-landed" ] || return 0; : > "$STUB/a-landed"
      ( c=c8 n=8 issue=$(jq -c ".[1]" "$STUB/issues.json") wt=${FXWT%/*}/c8 cmsg=$'"'"'title 8 (#8)\n\nCloses #8'"'"'; cardland; echo "c8 $go" ); }
    go="" br="" sprompt="" issue=$(jq -c ".[0]" "$STUB/issues.json") last="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" cland="" parsecheck="" fileup="" cwaived="" me=$BASHPID
    '"$1"
}

# Card B (c7, fx_wt) makes BCHANGE (else: adds line 7 to a.txt) on main at X; card A (c8) makes ACHANGE (else: adds
# b.txt) on X. The pack's lint command is the stub linter $STUB/lint on *.txt, its product check $STUB/check and its
# project's checks (test.checkCommand) $STUB/cc: each notes its run in $STUB/ran as "<lint|check|cc> <fitted|old>"
# (fitted: A's b.txt is in the tree), then runs its body: <linter>, <check>, CC (else exit 0). B's claim is held by
# this shell. A lands at B's release check. PASSMAIN holds extra files and content on X.
landpass_fixture() { # <linter> <check> <ready> <before> <after> <post setup> <B step> [main files...]
  local skip='poststart() { :; }'
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02),$(issue 9 2026-01-03)]"
  tune --arg l "bash $STUB/lint {files}" --arg k "$STUB/check" --arg cc "bash $STUB/cc" \
    '.lint = {commands: [{files: ["*.txt"], run: $l}]} | .checks = [$k] | .test.checkCommand = $cc'
  [ -z "$6" ] || git -C "$R" add -f .conveyor/project.json || fail "could not stage the pack for the lint baseline"
  fx_wt "${BCHANGE:-echo seven >> a.txt}" a.txt $'one\ntwo\nthree\nfour\nfive\nsix' "${@:8}"
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c8" main && (cd "$T/$CASE/cards/c8" && eval "${ACHANGE:-echo eight > b.txt}") \
    && git -C "$T/$CASE/cards/c8" add -A || fail "A's change could not be staged"
  local n body; for n in lint check cc; do
    case $n in lint) body=$1 ;; check) body=$2 ;; cc) body=${CC:-exit 0} ;; esac
    # shellcheck disable=SC2016 # expanded by the stub, which runs with the case's STUB
    printf '%s\n' 'echo "'"$n"' $([ -e b.txt ] && echo fitted || echo old)" >> "$STUB/ran"' "$body" > "$STUB/$n" || fail "the stub $n"
  done
  printf '%s\n' "$3" > "$STUB/ready"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  landturn_in '
    echo "{\"pid\":$me,\"paths\":[\"a.txt\"]}" > "$FXWT.claim" && echo "{\"issue\": 7, \"msg\": \"title 7 (#7)\", \"extra\": {}}" > "$FXWT.ready" || exit 3
    [ "$(cat "$STUB/ready")" = untested ] || { tested "$FXWT" && readyput "$FXWT" "$(cat "$STUB/ready")"; } || exit 3
    '"${6:-$skip}"'
    '"$4"'
    c=c7 n=7 wt=$FXWT cmsg=$'"'"'title 7 (#7)\n\nCloses #7'"'"'; '"$7"'; echo "c7 $go: $t"
    '"$5"
  [ "$RC" = 0 ] || fail "the landings could not run (exit $RC): $(cat "$T/$CASE/run.out")"
}

# One engine function, in the loop's shell (conveyor.sh's own engine files, then the ones commands/run.sh loads).
la_eng() { la_rec la_loop "$@"; } # <command...>
la_loop() { eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")"; names || exit 1; "$@"; }
# One command in the shell of conveyor.sh's own engine files alone (paths.sh, records.sh): all that writing a card's
# lines needs. The loop's other files and names() were most of each la_eng call's time.
la_rec() { # <command...>
  local a=("$@")
  # shellcheck disable=SC2034 # HERE is read by the lines of conveyor.sh (and commands/run.sh: la_loop) run by the eval
  ( HERE=$SRC; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; set --
    # Skip the checkout-independent dispatch block (no-arg / help / version / login) so set -- initializes the shell.
    eval "$(sed -n '/^\. "\$HERE\/lib\/portable.sh"/,/^# Checkout-independent commands/p; /^\. "\$HERE\/lib\/paths.sh"/,/^\. "\$HERE\/lib\/records.sh"/p' "$SRC/conveyor.sh")"
    "${a[@]}" )
}

# Card <n> of issue <n> lands: a commit on main and its lines, as a card that passed its Done-when check (its reply's
# D<n> lines on the build line) and tests: a run of two cases of one file (its why names a second file, which the test
# cache kept off: the body must not list it as run), then a pass that reused that run (its line
# names no test, as card() writes it), then later runs that must not hide the cases run before: one that names both
# files and no case (the cache kept them all), one that ran one case of a third file and case one of the first again
# (the body names each case once: #1435), one that selected that file
# and no case (its times carried from the run before), and one that selected no file. With <fix rounds>, that many
# fix lines come before the tests. The lines are made as record() makes them (line()), then appended in one state
# database call, not one call a line as record() makes.
la_land() { # <n> [<fix rounds>]
  local sha fx='' i
  for ((i = 0; i < ${2:-0}; i++)); do fx+="line c$1 $1 fix ok '{}' &&"$'\n'; done
  echo "$1" > "$R/f$1.txt"; git -C "$R" add -A; git -C "$R" commit -qm "card $1"; sha=$(git -C "$R" rev-parse HEAD)
  la_rec eval "l=\$(line c$1 $1 picked ok '{\"title\":\"T$1\"}' &&
    line c$1 $1 build ok '{\"doneWhen\":{\"items\":2,\"met\":2,\"failed\":[]},\"doneLines\":[\"D1 met: t/a.test.sh case one\",\"D2 met: f$1.txt holds $1\"],
      \"doneWhenItems\":[{\"n\":1,\"text\":\"Check the test\",\"said\":\"D1 met: t/a.test.sh case one\"},{\"n\":2,\"text\":\"Check the file\",\"said\":\"D2 met: f$1.txt holds $1\"}]}' &&
    $fx line c$1 $1 test pass '{\"ended\":\"passed\",\"tests\":{\"passed\":4,\"failed\":0},\"ran\":[\"t/a.test.sh\"],\"why\":{\"t/a.test.sh\":[\"changed\"],\"t/b.test.sh\":[\"passed before with the same inputs\"]},\"ranCases\":{\"t/a.test.sh\":[\"one\",\"two\"]}}' &&
    line c$1 $1 test pass '{\"sec\":1,\"usage\":{\"input\":0,\"write\":0,\"write1h\":0,\"read\":0,\"output\":0},\"reused\":true}' &&
    line c$1 $1 test pass '{\"ended\":\"passed\",\"tests\":{\"passed\":0,\"failed\":0},\"ran\":[\"t/a.test.sh\",\"t/c.test.sh\"],\"ranCases\":{}}' &&
    line c$1 $1 test pass '{\"ended\":\"passed\",\"tests\":{\"passed\":2,\"failed\":0},\"ran\":[\"t/a.test.sh\",\"t/c.test.sh\"],\"ranCases\":{\"t/a.test.sh\":[\"one\"],\"t/c.test.sh\":[\"three\"]}}' &&
    line c$1 $1 test pass '{\"ended\":\"passed\",\"tests\":{\"passed\":null,\"failed\":null},\"selected\":{\"files\":1,\"filesOf\":null,\"cases\":0,\"casesOf\":12,\"kept\":1},\"carried\":[\"t/c.test.sh\"],\"times\":{\"t/c.test.sh\":1}}' &&
    line c$1 $1 test pass '{\"ended\":\"nothing selected\",\"tests\":{\"passed\":0,\"failed\":0},\"selected\":{\"files\":0,\"filesOf\":12,\"cases\":null,\"casesOf\":null}}' &&
    line c$1 $1 landed ok '{\"sha\":\"$sha\",\"product\":false}') && locked append \"\$l\"" \
    || fail "card $1's lines could not be written"
}
# gh's pull requests, in front of the shared stub (its issues): each one a file $STUB/pr.<n>, numbered from 7 (one with
# .cross true is a fork's: listed by its branch name, as GitHub lists it, with isCrossRepository true, and by REST's
# pulls?head={owner}:<branch> as from the owner's fork o/fork; .cross "gone" as from a deleted fork); a list is
# newest first (highest number first), at most --limit of them (30 when none is given), of the --state asked (open when
# none is), as gh lists them, each with a mergedAt once merged and the mergeCommit ({oid}) of a merge made here (a list of merged ones exits 124, as timeout does, while
# $STUB/merged-fail is there); a view gives its state, with its mergedAt, closedAt and mergeCommit (or exits 124 while
# $STUB/view-fail is there; $STUB/view-first, when there is one, is sourced before a view); every
# pr call, and every REST pulls call, is logged in $STUB/pr-calls ($STUB/pulls-then, when there is one, is sourced
# after a REST pulls read), and the length of each of its arguments, one a line,
# in $STUB/pr-arglens. A merge (gh pr merge <n> --merge --match-head-commit <sha>) makes GitHub's merge commit on origin's
# main, of it and the head branch, unless $STUB/merge-refuse holds the reason GitHub gives (gh then exits with the
# status $STUB/merge-exit holds, or 1); $STUB/merge-first, when there is one, is sourced before a merge, and
# $STUB/merge-then after one.
la_prstub() {
  mv "$STUB/gh" "$STUB/gh.issues"
  echo "$T/$CASE/origin" > "$STUB/origin"
  # stub: the shared gh has no pull requests (pr list, create, edit, view, merge) for it to answer
  cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = pr ] || [[ "$1 $2" = 'api repos/{owner}/{repo}/pulls?'* ]] || exec "$STUB/gh.issues" "$@"
echo "$*" >> "$STUB/pr-calls"; for a; do echo "${#a}"; done >> "$STUB/pr-arglens"; c=$2; n=''; [ "$c" != edit ] && [ "$c" != merge ] && [ "$c" != view ] || { n=$3; shift; }; shift 2
# The body is kept in a file and given to jq by --rawfile: a body over 131,072 bytes is too long for one argument.
: > "$STUB/prbody"
l=30; s=open; while [ $# -gt 0 ]; do case $1 in --head) h=$2 ;; --base) b=$2 ;; --title) t=$2 ;; --body) printf '%s' "$2" > "$STUB/prbody" ;; --body-file) cat -- "$2" > "$STUB/prbody" ;; --limit) l=$2 ;; --state) s=$2 ;; --match-head-commit) expected=$2 ;; --merge) shift; continue ;; esac; shift 2; done
case $c in
  list) [ "$s" != merged ] || [ ! -e "$STUB/merged-fail" ] || exit 124
    cat "$STUB"/pr.* 2>/dev/null | jq -cs --arg h "$h" --arg b "$b" --argjson l "$l" --arg s "${s^^}" '[.[] | select(.head == $h and .base == $b and .state == $s)] | sort_by(-.number) | .[:$l] | [.[] | {number, url: "https://github.com/o/r/pull/\(.number)", isCrossRepository: (.cross // false), mergedAt: (.mergedAt // (if .state == "MERGED" then "2026-01-02T00:00:00Z" else null end)), mergeCommit: (if .mergeCommit then {oid: .mergeCommit} else null end)}]' ;;
  repos/*) IFS='&' read -ra q <<<"${c#*\?}"; for i in "${q[@]}"; do case ${i%%=*} in head) h=${i#*=} ;; base) b=${i#*=} ;; state) s=${i#*=} ;; per_page) l=${i#*=} ;; esac; done
    head=$(git -C "$(cat "$STUB/origin")" rev-parse -q --verify "refs/heads/${h#*:}" 2>/dev/null)
    cat "$STUB"/pr.* 2>/dev/null | jq -cs --arg sha "$head" --arg h "$h" --arg b "$b" --argjson l "$l" --arg s "${s^^}" '[.[] | select("{owner}:\(.head)" == $h and .base == $b and .state == $s)] | sort_by(-.number) | .[:$l] | map({number, html_url: "https://github.com/o/r/pull/\(.number)", head: {sha: $sha, ref: .head, repo: (if .cross == "gone" then null else {full_name: (if .cross then "o/fork" else "o/r" end)} end)}, base: {ref: .base, repo: {full_name: "o/r"}}})'
    [ ! -e "$STUB/pulls-then" ] || . "$STUB/pulls-then" ;;
  merge) [ ! -e "$STUB/merge-first" ] || . "$STUB/merge-first"
    [ ! -e "$STUB/merge-refuse" ] || { cat "$STUB/merge-refuse" >&2; exit "$(cat "$STUB/merge-exit" 2>/dev/null || echo 1)"; }
    o=$(cat "$STUB/origin"); export GIT_AUTHOR_NAME=gh GIT_AUTHOR_EMAIL=gh@example.com GIT_COMMITTER_NAME=gh GIT_COMMITTER_EMAIL=gh@example.com
    hd=$(git -C "$o" rev-parse "refs/heads/$(jq -r .head "$STUB/pr.$n")") || exit 1
    [ -z "$expected" ] || [ "$hd" = "$expected" ] || { echo "head changed from $expected to $hd" >&2; exit 1; }
    bs=refs/heads/$(jq -r .base "$STUB/pr.$n") \
      && m=$(git -C "$o" commit-tree "$hd^{tree}" -p "$bs" -p "$hd" -m "Merge pull request #$n") && git -C "$o" update-ref "$bs" "$m" || exit 1
    jq --arg m "$m" '.state = "MERGED" | .mergeCommit = $m' "$STUB/pr.$n" > "$STUB/pr.new" && mv "$STUB/pr.new" "$STUB/pr.$n"
    [ ! -e "$STUB/merge-then" ] || . "$STUB/merge-then" ;;
  create) n=$((7 + $(cat "$STUB"/pr.* 2>/dev/null | jq -s length)))
    jq -n --argjson n "$n" --arg h "$h" --arg b "$b" --arg t "$t" --rawfile y "$STUB/prbody" '{number: $n, head: $h, base: $b, title: $t, body: $y, state: "OPEN"}' > "$STUB/pr.$n"
    echo "https://github.com/o/r/pull/$n" ;;
  view) [ ! -e "$STUB/view-fail" ] || exit 124
    [ ! -e "$STUB/view-first" ] || . "$STUB/view-first"
    jq -c '{state, mergedAt: (.mergedAt // (if .state == "MERGED" then "2026-01-02T00:00:00Z" else null end)), closedAt: (.closedAt // null), mergeCommit: (if .mergeCommit then {oid: .mergeCommit} else null end)}' "$STUB/pr.$n" ;;
  edit) jq --arg t "$t" --rawfile y "$STUB/prbody" '.title = $t | .body = $y' "$STUB/pr.$n" > "$STUB/pr.new" && mv "$STUB/pr.new" "$STUB/pr.$n" ;;
esac
EOF
  chmod +x "$STUB/gh"
}

# The pushed lines of each of cards 1 to 3, as "<card>:<count>:<pr>" (the pr of its last one).
la_pushedof() { jq -rs '[.[] | select(.step == "pushed")] as $p | ["c1", "c2", "c3"] | map(. as $c | [$p[] | select(.card == $c)]
  | "\($c):\(length):\(last.pr // "-")") | join(" ")' "$ST/cards.jsonl"; }

# The state of pull request <n> in the stub (OPEN or MERGED).
la_prst() { jq -r .state "$STUB/pr.$1" 2>/dev/null; }

# Pull request <n> of the gh stub set to <state> (OPEN, CLOSED or MERGED), as when it is closed, reopened or merged on
# GitHub; with <time>, GitHub's closedAt (CLOSED) or mergedAt (MERGED) for it.
la_prset() { # <n> <state> [<time>]
  jq --arg s "$2" --arg at "${3:-}" '.state = $s | if $at == "" then . elif $s == "MERGED" then .mergedAt = $at else .closedAt = $at end' "$STUB/pr.$1" > "$STUB/pr.new" \
    && mv "$STUB/pr.new" "$STUB/pr.$1" || fail "#$1 could not be set $2"
}

# For `release` with Land as pr and Merge PR release: cutsetup's main (O) here and on conveyor/landing, origin's main one
# commit behind it, and pull request #7 open from conveyor/landing.
# cutsetup is helpers/release.sh's: the file that calls this sources it too.
la_relpr() {
  cutsetup true; la_prstub; tune '.push.landAs = "pr" | .push.prMerge = "release"'
  git -C "$R" push -q origin "$O:refs/heads/conveyor/landing" && git -C "$T/$CASE/origin" update-ref refs/heads/main "$O^" \
    && jq -n '{number: 7, head: "conveyor/landing", base: "main", title: "T", body: "", state: "OPEN"}' > "$STUB/pr.7" \
    || fail "the fixture could not be made"
}
# For a case after la_relpr whose release merges #7: the stub's merge keeps the merge in $STUB/m and puts origin's main
# back at the commit before it, as a fetch made before GitHub shows the merge reads it.
la_relstale() {
  # shellcheck disable=SC2016 # sourced by the stub's merge, which sets o (origin) and m (the merge)
  printf '%s\n' 'echo "$m" > "$STUB/m"; git -C "$o" update-ref refs/heads/main "$m^1"' > "$STUB/merge-then"
}

# `conveyor.sh <args>` as loop runs it, from a copy of the engine with no lib/fulltest.sh: a command that loads a lib it
# does not use (issue 465: pr.sh loaded lib/fulltest.sh) fails here, at the load.
la_nofull() { # <args...>
  # The state reader needs the pricing script beside this engine (summaries.version).
  [ -d "$T/$CASE/eng" ] || { ln -s "$SRC/../.claude" "$T/$CASE/.claude" &&
    copy_engine "$T/$CASE/eng" && rm -f "$T/$CASE/eng/lib/fulltest.sh"; } \
    || fail "the engine could not be copied"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$T/$CASE/eng/conveyor.sh" "$@"
}

# Pause the real push inside Git, before or just after it updates the remote ref.
la_pushbarrier() {
  local hook
  setup '[]'; la_prstub
  if [ "$1" = pre-push ]; then hook=$R/.git/hooks/$1; else hook=$T/$CASE/origin/hooks/$1; fi
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 || fail "the first push failed"
  la_land 2
  ev_open testing && ev_open finish || fail "cannot open push barriers"
  { echo '#!/usr/bin/env bash'
    printf 'echo testing > %q && read -rt 30 _ < %q\n' "$T/$CASE/ev/testing" "$T/$CASE/ev/finish"
  } > "$hook" && chmod +x "$hook" || fail "cannot install $hook"
  la_eng push c2 2 & p=$!
  ev_wait testing || fail "later push never reached $hook"
}

# Issue 3153's state: card 1 lands and is pushed into pull request 7 (the last push that worked); cards 2 and 3 land,
# and their push fails once main is on conveyor/landing (the pull request's update fails, so no pushed line); then 7
# is merged on GitHub, which puts both commits on origin's main with no push step, and origin's main is fetched here.
la_mergednopush() {
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01),$(issue 3 2026-01-01)]"; la_prstub; tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 > /dev/null 2>&1 || fail "card 1's push failed: $(tail -n 1 "$ST/cards.jsonl")"
  la_land 2; la_land 3
  # shellcheck disable=SC2016 # run in the loop's shell: the update of the pull request fails after git push worked
  ! la_eng eval 'landpr() { echo "pull request #7 could not be updated: HTTP 502"; return 1; }; push c3 3' > /dev/null 2>&1 \
    && [ "$(git -C "$T/$CASE/origin" rev-parse refs/heads/conveyor/landing)" = "$(git -C "$R" rev-parse HEAD)" ] \
    || fail "the push of cards 2 and 3 did not fail after main reached conveyor/landing: $(tail -n 1 "$ST/cards.jsonl")"
  "$STUB/gh" pr merge 7 --merge > /dev/null && git -C "$R" fetch -q origin '+refs/heads/main:refs/remotes/origin/main' \
    || fail "pull request 7 could not be merged on the stub's GitHub, or origin's main fetched"
}

# The stub's GitHub shows the merge of #7 on origin's main again from the next view of #7 on.
la_relshow() {
  # shellcheck disable=SC2016 # sourced by the stub's view
  printf '%s\n' 'git -C "$(cat "$STUB/origin")" update-ref refs/heads/main "$(cat "$STUB/m")"' > "$STUB/view-first"
}
