# SPDX-License-Identifier: Apache-2.0
# A case helper of the cases of the kept visibility (privmode(), lib/privmode.sh) that hold one ask of GitHub: each
# file that uses it sources this file.

# privheld <dir> <bin dir>: the kept row of the case's origin an hour old (private, so due to be asked again), the gh
# stub's answer PUBLIC with no ask yet, the FIFOs <dir>/a-in and <dir>/go, and <bin dir>/gh, a gh wrapper whose first
# `repo view` writes "a" to a-in and waits for a line on go; each other call, and that one after go, runs the stub.
privheld() {
  local g w
  g=$(type -P gh) || fail "no gh stub on PATH"
  mkdir -p "$2" && mkfifo "$1/a-in" "$1/go" && echo PUBLIC > "$STUB/visibility" && rm -f "$STUB/visibility-asked" \
    && jq -cn --arg r "$T/$CASE/origin" --arg a "$(jq -nr 'now - 3700 | floor | todate')" '{repo: $r, visibility: "private", at: $a}' > "$ST/privacy-visibility.json" \
    || fail "the kept visibility fixture could not be made"
  w='#!/usr/bin/env bash\nif [ "$1 $2" = "repo view" ] && mkdir %q 2>/dev/null; then echo a > %q; read -r -t 60 _ <> %q; fi\nexec %q "$@"\n'
  # stub: the shared stub cannot hold one ask: the first visibility ask tells the case and waits for go
  printf "$w" "$1/held" "$1/a-in" "$1/go" "$g" > "$2/gh" && chmod +x "$2/gh" || fail "the gh wrapper could not be made"
}
