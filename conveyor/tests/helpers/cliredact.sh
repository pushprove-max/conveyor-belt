# SPDX-License-Identifier: Apache-2.0
# Credential redaction cases: an error from each agent CLI (claude, codex, opencode, agy) that carries a bearer token,
# and the check that the engine code which runs the CLI never shows the token. A case file that tests a reader of a
# CLI's error sources this file. Every file it makes is under the folder the caller names.

CR_MARK='Bearer sk-test-marker-0000' # a made-up token: no provider issues it, and the privacy check does not match it
CR_CLIS='claude codex opencode agy'
CR_CODES='1 2 124' # the exits a run ends with on an error: a failed call, bad usage, and the timeout's kill

# cr_payload <cli>: the error the CLI prints when its provider refuses the call, in that CLI's shape, with CR_MARK in
# the request headers it echoes.
cr_payload() {
  local m="API Error: 401 {\"error\":\"invalid key\",\"request\":{\"headers\":{\"Authorization\":\"$CR_MARK\"}}}"
  case $1 in
    claude) jq -cn --arg m "$m" '{type:"result",subtype:"error_during_execution",is_error:true,result:$m}' ;;
    codex) jq -cn --arg m "$m" '{type:"error",message:$m}' ;;
    opencode) jq -cn --arg m "$m" '{type:"error",error:{name:"APIError",data:{message:$m,statusCode:401}}}' ;;
    agy) jq -cn --arg m "$m" '{event:"result",result:{status:"ERROR",error:{code:401,message:$m}}}' ;; # the error result agy.sh reads
    *) echo "cr_payload: no CLI $1; one of: $CR_CLIS" >&2; return 1 ;;
  esac
}

# cr_check <runner> <folder>: for each CLI and each exit of CR_CODES, a CLI stub in <folder>/bin that prints its
# cr_payload to stdout and to stderr and exits with that code; then `<runner> <cli> <stub> <comment file>`, which runs
# the stub as the engine runs the CLI and writes the comment it would post to <comment file>. It fails (status 1, the
# CLI, the exit and the place on stderr) when the runner did not run the stub, posted no comment, or showed CR_MARK
# in its stdout, its stderr or the comment: a runner that shows nothing would pass the token checks unseen. Each run
# of a stub adds `<cli> <exit>` to <folder>/ran, the exit the stub really ended with, so a caller can see every CLI and
# exit was run.
cr_check() {
  local d=$2 cli rc s f
  [ -n "$d" ] && mkdir -p "$d/bin" "$d/run" && : > "$d/ran" || { echo "cr_check: no folder for the stubs: '$d'" >&2; return 1; }
  for cli in $CR_CLIS; do
    for rc in $CR_CODES; do
      s=$d/bin/$cli
      # stub: a CLI that fails with an error carrying the token, so no real CLI or provider is called
      # Its EXIT trap logs the exit it ends with, not the one it was made for: a stub that exits wrong is then seen.
      printf '#!/usr/bin/env bash\ntrap %q EXIT\nprintf "%%s\\n" %q\nprintf "%%s\\n" %q >&2\nexit %d\n' \
        "echo $cli \$? >> $(printf %q "$d/run/ran")" "$(cr_payload "$cli")" "$(cr_payload "$cli")" "$rc" > "$s" \
        && chmod +x "$s" && : > "$d/run/comment" && : > "$d/run/ran" || { echo "cr_check: could not write the stub $s" >&2; return 1; }
      "$1" "$cli" "$s" "$d/run/comment" > "$d/run/out" 2> "$d/run/err"
      grep -qx -- "$cli $rc" "$d/run/ran" || { echo "cr_check: $1 did not run the $cli stub (exit $rc)" >&2; return 1; }
      [ -s "$d/run/comment" ] || { echo "cr_check: $1 posted no comment for $cli (exit $rc)" >&2; return 1; }
      cat -- "$d/run/ran" >> "$d/ran"
      for f in out err comment; do
        ! grep -qF -- "${CR_MARK#Bearer }" "$d/run/$f" \
          || { echo "cr_check: $1 showed the token of $cli (exit $rc) in its $f: $(head -c 300 "$d/run/$f")" >&2; return 1; }
      done
    done
  done
}
