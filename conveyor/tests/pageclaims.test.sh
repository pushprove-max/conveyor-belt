#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the guide pages state what the code does now, for each page sentence a self-heals finding of area:docs
# named as out of date. A page is text, so no behaviour of it can run: each case first finds the behaviour in its one
# source file (a fixed piece of its code or message), then checks that the page says it. A change of that code fails
# the case until the page follows it, so the page and the code cannot drift apart again in silence.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A page of the repository says <text> (lines joined, spaces folded); named after this file, as review.test.sh's own is.
pagesays_pageclaims() { grep -qF -- "$2" <<<"$(tr '\n' ' ' < "$SRC/../$1" | tr -s ' ')" || fail "$1 does not say \"$2\": $3"; } # <page> <text> <the code fact>
# A source file of the repository has <text> on one line; else the case's fact is gone and the page must be read again.
codehas_pageclaims() { grep -qF -- "$2" "$SRC/../$1" || fail "$1 no longer has \"$2\": read the page sentence of this case again"; } # <file> <text>

# Bug: the old claim made closed issues wait for a card that might never be picked after retry.
t_pageclaimsretried() {
  codehas_pageclaims conveyor/lib/heals.sh 'retries: ($ri - ($g | map(.[0].issue)))'
  codehas_pageclaims conveyor/lib/heals.sh 'openissues number'
  codehas_pageclaims conveyor/lib/heals.sh '.retries |= map(select($open[tostring] != null))'
  local page
  for page in docs/cards.md conveyor/README.md; do
    pagesays_pageclaims "$page" "the issue's review entries wait until its next card lands or closes" 'card records take precedence'
    pagesays_pageclaims "$page" 'the entries wait while the issue is open on GitHub or Conveyor cannot read the list of open issues' 'heals keeps retries if the read fails'
    pagesays_pageclaims "$page" 'If the issue is closed on GitHub and has no open card, the entries are ready for a batch' 'heals filters retries by open issue number'
  done
}

# Bug: docs/cards.md said a yes to a lint policy change lands the kept patch, but after the fast resolver's merge
# claim.sh reads the policy diff again and stops for a new yes when it is not the approved one.
t_pageclaimsfastlint() {
  codehas_pageclaims conveyor/lib/claim.sh 't=$(lintpolicy "$3" "$(git -C "$3" rev-parse HEAD)" "$lp" "$(pw=${ph:-}'
  pagesays_pageclaims docs/cards.md 'It also stops again when the fast resolver merges the card with main and the merge changes the policy change that you approved.' 'claim.sh reads the policy diff again after the fast merge'
}

# Bug: docs/foreman.md ended the release-fix wakes with the merge request and left out the "merged" wake, which
# names the merged landing pull request and, with no loop running, tells the Foreman to start the loop.
t_pageclaimsmergedwake() {
  codehas_pageclaims conveyor/pylib/foreman/watch_jq.py "is merged, and release-prep starts again only at the loop's next look at its fixes"
  codehas_pageclaims conveyor/pylib/foreman/watch_jq.py ': no loop is running, so start the loop'
  pagesays_pageclaims docs/foreman.md "When the landing pull request that holds each fix is merged, the wake names it and says that release-prep starts again at the loop's next look at its fixes. When no loop runs, it also tells you to start the loop." 'the merged wake of watch_jq.py'
}

# Bug: docs/setup.md and commands/setup.md left out that setup refuses a key file when the settings file's env holds
# another key under the same variable, so the user was not told to answer again.
t_pageclaimsotherkey() {
  codehas_pageclaims conveyor/lib/setup.sh 'holds another key than the key file'"'"'s, and sessions read the settings first: remove it there, or answer settings'
  pagesays_pageclaims docs/setup.md 'Setup also refuses a key file when the `env` of `~/.claude/settings.json` holds another key in the same variable' 'the refusal in conveyor/lib/setup.sh'
  pagesays_pageclaims commands/setup.md 'or another key in the env of the settings file than the file'"'"'s), or a key that is not in the settings file, show its message and ask the same question again' 'the refusal in conveyor/lib/setup.sh'
}

# Bug: docs/board.md said each run reason shows when a run stops, but the Release panel shows them only while the
# version field has that run's version.
t_pageclaimsrunversion() {
  codehas_pageclaims .claude/dashboard/panels/release.js 'if (run && run.ended !== null && run.version === v) list(run.reasons)'
  pagesays_pageclaims docs/board.md 'The reasons show only while the version field has the version of that run.' 'the version gate of panels/release.js'
}
