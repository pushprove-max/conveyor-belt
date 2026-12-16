# SPDX-License-Identifier: Apache-2.0
# The exit-path table of the agent CLIs (.conveyor/rules/cli-adapters.md): each CLI (a row of CR_CLIS) ends a run on
# each exit path (a column of CR_CODES), with an error that carries a bearer token, and the check that the engine code
# which runs the CLI never shows the token in its log or in the record it writes. A case file that tests code which runs
# a CLI, or reads a CLI's words, sources this file and gives cr_check a runner of that code. Every file it makes is under
# the folder the caller names.

CR_MARK='Bearer sk-test-marker-0000' # a made-up token: no provider issues it, and the privacy check does not match it
# The rows: each CLI the engine runs; OpenCode is 2.x alone, as ocmajor() (lib/paths.sh) refuses a 1.x (issue 3067).
CR_CLIS='claude codex opencode-v2 agy'
# The columns, each the exit the engine sees: success (0), a failure (1), the timeout's kill (124), SIGTERM (143) and a
# crash (137: the CLI killed by SIGKILL, as the kernel's out-of-memory killer ends it; a SIGSEGV or SIGABRT would leave
# a core file on the host). A signal column's stub really dies of that signal.
CR_CODES='0 1 124 143 137'

# cr_payload <cli>: the error the CLI prints when its provider refuses the call, in that CLI's shape, with CR_MARK in
# the request headers it echoes. Its status is CR_STATUS, 401 when it is not set: a 401 ends the try at once, a 429 is
# a refusal apitries() (lib/session.sh) tries 5 times before it fails the step with the API's words.
cr_payload() {
  local c=${CR_STATUS:-401} m
  [[ $c =~ ^[1-5][0-9][0-9]$ ]] || { echo "cr_payload: CR_STATUS '$c' is no HTTP status" >&2; return 1; }
  m="API Error: $c {\"error\":\"invalid key\",\"request\":{\"headers\":{\"Authorization\":\"$CR_MARK\"}}}"
  case $1 in
    claude) jq -cn --arg m "$m" '{type:"result",subtype:"error_during_execution",is_error:true,result:$m}' ;;
    codex) jq -cn --arg m "$m" '{type:"error",message:$m}' ;;
    opencode-v2) jq -cn --arg m "$m" --argjson c "$c" '{type:"error",error:{type:"provider.auth",message:$m,status:$c}}' ;; # 2.x's error (APISAID, lib/session.sh)
    agy) jq -cn --arg m "$m" --argjson c "$c" '{event:"result",result:{status:"ERROR",error:{code:$c,message:$m}}}' ;; # the error result agy.sh reads
    *) echo "cr_payload: no CLI $1; one of: $CR_CLIS" >&2; return 1 ;;
  esac
}

# cr_check <runner> <folder> [<cli>]: for each CLI (only <cli> when given) and each exit of CR_CODES, a CLI stub in
# <folder>/bin that first runs $CR_BEFORE with its arguments and its stdin when the run's environment sets it (a
# runner's own CLI, so the run did work before it ended), then prints its cr_payload to stderr, and to stdout too on an
# exit that is not 0, and ends with that exit; then `<runner> <cli> <stub> <record file> <exit>`, which runs the stub as
# the engine runs the CLI, prints what the engine logs (stdout and stderr) and writes what it records (a card's line, a
# comment) to <record file>, and writes none when the step did not end as <exit> makes it end, saying why on stderr. It
# fails (status 1, the CLI, the exit and the place on stderr) when the runner did not run the stub to its end on that
# exit (with the exits its runs of the stub ended on), wrote no record (with
# the end of the runner's stderr), or showed CR_MARK in its stdout, its stderr or the record: a runner that shows nothing
# would pass the token checks unseen. Each run of a stub adds `<cli> <exit>` to <folder>/ran, the exit the stub really
# ended with (a signal's stub, whose EXIT trap would see 0, adds it just before it kills itself), so a caller can see
# every CLI and exit was run.
cr_check() {
  local d=$2 cli rc s f end log payload tok
  [ -n "$d" ] && mkdir -p "$d/bin" "$d/run" && : > "$d/ran" || { echo "cr_check: no folder for the stubs: '$d'" >&2; return 1; }
  [ -z "${3:-}" ] || [[ " $CR_CLIS " == *" $3 "* ]] || { echo "cr_check: no CLI $3; one of: $CR_CLIS" >&2; return 1; }
  log=$(printf %q "$d/run/ran")
  tok=${CR_MARK#Bearer }
  for cli in ${3:-$CR_CLIS}; do
    payload=$(cr_payload "$cli") || return 1
    [ -n "$payload" ] || { echo "cr_check: cr_payload returned empty output for $cli" >&2; return 1; }
    s=$d/bin/$cli
    for rc in $CR_CODES; do
      # Its EXIT trap logs the exit it ends with, not the one it was made for: a stub that exits wrong is then seen.
      case $rc in
        143) end="echo $cli 143 >> $log; kill -TERM \$\$" ;;
        137) end="echo $cli 137 >> $log; kill -KILL \$\$" ;;
        *) end="trap $(printf %q "echo $cli \$? >> $log") EXIT"$'\n'"exit $rc" ;;
      esac
      # stub: a CLI that ends with an error carrying the token, so no real CLI or provider is called
      printf '#!/usr/bin/env bash\n[ -z "${CR_BEFORE:-}" ] || "$CR_BEFORE" "$@"\nprintf "%%s\\n" %q >&2\n[ %d = 0 ] || printf "%%s\\n" %q\n%s\n' \
        "$payload" "$rc" "$payload" "$end" > "$s" \
        && { [ -x "$s" ] || chmod +x "$s"; } && : > "$d/run/record" && : > "$d/run/ran" || { echo "cr_check: could not write the stub $s" >&2; return 1; }
      "$1" "$cli" "$s" "$d/run/record" "$rc" > "$d/run/out" 2> "$d/run/err"
      grep -qx -- "$cli $rc" "$d/run/ran" \
        || { echo "cr_check: $1 did not run the $cli stub to its end on exit $rc; the runs it made ended: $(paste -sd, "$d/run/ran" | grep . || echo none)" >&2; return 1; }
      [ -s "$d/run/record" ] || { echo "cr_check: $1 wrote no record for $cli (exit $rc): $(tail -c 300 "$d/run/err")" >&2; return 1; }
      cat -- "$d/run/ran" >> "$d/ran"
      if grep -qF -- "$tok" "$d/run/out" "$d/run/err" "$d/run/record"; then
        for f in out err record; do
          ! grep -qF -- "$tok" "$d/run/$f" \
            || { echo "cr_check: $1 showed the token of $cli (exit $rc) in its $f: $(head -c 300 "$d/run/$f")" >&2; return 1; }
        done
      fi
    done
  done
}
