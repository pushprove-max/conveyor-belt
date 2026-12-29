# SPDX-License-Identifier: Apache-2.0
# Case helpers of fulltest.test.sh. landasfill.test.sh also uses the push lock wait.

# Stand-in files fail in the whole run and individually. Read the rerun list just once per pass.
ftfailfiles() { # <count> <reason>
  echo "$1 $2" > "$STUB/failures"
  tune '.test.full = ". \"$STUB/full-cmd\""'
  cat > "$STUB/full-cmd" <<'EOF'
rr=${CONVEYOR_TEST_RERUN:-}; log=$CONVEYOR_TEST_LOG/run.log; echo "h ${rr:+alone}" >> "$STUB/fulls"
declare -A pass=()
if [ -n "$rr" ]; then while IFS=$'\t' read -r k f _ || [ -n "$k" ]; do [ "$k" != pass ] || pass[$f]=1; done < "$rr"; fi
exec {lfd}>>"$log"
read -r count reason < "$STUB/failures"
for i in $(seq -w 1 "$count"); do
  f=n$i.test
  [ -z "${pass[$f]:-}" ] || continue
  printf '== %s\n./%s: line 3: %s\n' "$f" "$f" "$reason"
  printf '== %s\n-- FAIL %s\n' "$f" "$f" >&"$lfd"
done
exec {lfd}>&-
exit 1
EOF
}

# Block on the release hold's shared landing lock (taken by pushnow() before forking and held until push() exits after
# pushlast() clears $ST/pushing) instead of polling every 0.1 s.
ftpushdone() { flock -w "${WAIT_CEILING:-120}" "$ST/release.landing" true && [ ! -e "$ST/pushing" ] || fail "push-now did not end: $(cat "$ST/pushnow.log" "$ST/cards.jsonl" 2>&1)"; }
# Cached templates for cases starting from a landed card on main (rules.push off, test.full set): made once per run
# under a lock so parallel workers do not race to build duplicates.
ftlandmake() { # <folder>
  ( CASE=${1#"$T/"}; setup "[$(issue 7 2026-01-01)]"
    # In ftsuite, net.test is a failed step with no file. The other results name tracked files.
    touch "$R"/{ok,code,old,flaky}.test && git -C "$R" add ok.test code.test old.test flaky.test || exit 1
    ftland; ckpt_end )
}
ftnowmake() { # <folder>
  ( CASE=${1#"$T/"}; ftnow; ckpt_end )
}
ftcopy() { # <template name> <maker>
  { flock 9 && template "$1" "$2" 9>&-; } 9>"$FIXTURE.$1.lock" || fail "the $1 template could not be made"
  export R=$T/$CASE/main STUB=$T/$CASE/stub ST=$T/$CASE/main/conveyor/state
  mkdir -p "$T/$CASE" && cp -a "$FIXTURE.$1/main" "$FIXTURE.$1/stub" "$FIXTURE.$1/origin" "$T/$CASE/" \
    || fail "the $1 template could not be copied"
  caseown
  tune '.test.full = ". \"$STUB/full-cmd\""' || fail "the pack's test.full could not be set"
  PATH=$STUB:$PATH
}
# Sets up FIFO barriers at/go and writes $STUB/full-cmd to run <body>, signal at, and wait on go.
ftgate() { # <body before barrier>
  local evp at go
  ev_pipe at && at=$evp && ev_pipe go && go=$evp || fail "the barriers could not be made"
  printf 'exec {g}<> %q; %s; echo 1 > %q; read -r -t 120 -u "$g" _; exec {g}<&-\n' "$go" "$1" "$at" > "$STUB/full-cmd"
}
ftgo() { echo 1 1<> "$T/$CASE/ev/go"; }
# The suite of t_fullred (and thin: code.test + old.test only for t_fullredagain), honouring CONVEYOR_TEST_RERUN via
# a single bash associative-array pass-list read instead of repeated grep forks: code.test fails once a.txt holds two,
# old.test always fails, flaky.test fails only in the whole run, net.test fails with ECONNREFUSED, ok.test passes.
# With $STUB/full-slow, the whole run sleeps 1 s so wall time is distinct from 0 and from its files' seconds summed.
ftsuite() { # [thin]
  cat > "$STUB/full-cmd" <<'EOF'
rr=${CONVEYOR_TEST_RERUN:-}; log=$CONVEYOR_TEST_LOG/run.log; rc=0; echo "$(git rev-parse HEAD) ${rr:+alone}" >> "$STUB/fulls"
[ -n "$rr" ] || [ ! -e "$STUB/full-slow" ] || sleep 1 # sleep: time the whole run spends in no file
declare -A pass=()
if [ -n "$rr" ]; then while IFS=$'\t' read -r k f _ || [ -n "$k" ]; do [ "$k" != pass ] || pass[$f]=1; done < "$rr"; fi
one() { # <file> <case> <1: it fails> <its failure>
  [ -z "${pass[$1]:-}" ] || return 0
  echo "== $1"; echo "== $1" >> "$log"
  if [ "$3" = 1 ]; then echo "FAIL [$2]: $4"; echo "-- FAIL $1" >> "$log"; rc=1; else echo "ok $2"; echo "-- ok $1" >> "$log"; fi
}
EOF
  [ "${1:-}" = thin ] || echo 'one ok.test fine 0 -' >> "$STUB/full-cmd"
  cat >> "$STUB/full-cmd" <<'EOF'
a=$(<a.txt); case $'\n'$a$'\n' in *$'\ntwo\n'*) f=1 ;; *) f=0 ;; esac
one code.test breaks "$f" "a.txt holds two"
one old.test old 1 "expected 1, got 2"
EOF
  [ "${1:-}" = thin ] || cat >> "$STUB/full-cmd" <<'EOF'
f=1; [ -z "$rr" ] || f=0
one flaky.test flips "$f" "at random"
one net.test fetch 1 "connect ECONNREFUSED 192.0.2.1:443"
EOF
  echo 'exit $rc' >> "$STUB/full-cmd"
}
