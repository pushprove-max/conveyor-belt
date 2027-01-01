#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# What the README (the front page) holds: its sections in order, no OWNER placeholder, and CONTRIBUTING.md,
# CODE_OF_CONDUCT.md and SECURITY.md there and linked (the engine reference and the issue forms from CONTRIBUTING.md);
# the brand, badges, diagram and Belt 3D GIF shown, and each file the README links or shows in the repo. Its Install,
# Optional Claude Code plugin, Set up and Start parts are the user's steps alone: standalone onboarding commands or
# Claude Code slash commands in their code blocks, and no host file, terms file, CONVEYOR_MAIN, clone or conveyor.sh,
# which setup does. And what the pages hold (the README
# and docs/*.md, which the README links for the rest): each part of the belt, every command conveyor.sh takes, named,
# and each slash command they name one of the plugin's commands.
set -uo pipefail
SRC=$(cd "$(dirname "$0")/../.." && pwd -P)
fail() { echo "FAIL [readme]: $*" >&2; exit 1; }

# A reader finds each part of the belt named on a page, the sections in the front page's order, the real account in
# the install commands (not a placeholder), and the Contributing, Code of conduct and security policy files and the
# issue forms (bug: a reporter finds no private way to report a vulnerability).
R=$SRC/README.md
PAGES=("$R" "$SRC"/docs/*.md)
want='What_Conveyor_is Install Core_features All_features Quick_start Commands Requirements Documentation License'
got=$(sed -n 's/^## //p' "$R" | tr ' ' _ | grep -xF -f <(tr ' ' '\n' <<<"$want") | tr '\n' ' ')
[ "${got% }" = "$want" ] || fail "the README's sections are not, in this order: $want (it has: $got)"
# Bug (#176): a new user skipped the test map at setup, and every card ran the whole suite. The part of Quick start
# right after Set up says what the map does and links its settings (a page has no behaviour to run, so its text is
# checked).
[ "$(sed -n 's/^### //p' "$R" | grep -A1 -xF 'Set up' | sed -n 2p)" = 'The test map' ] || fail "the README's part after Set up is not The test map"
grep -qF '](docs/configuration.md#the-test-map)' <(awk '/^##+ / { on = ($0 == "### The test map"); next } on' "$R") \
  || fail "the README's test map part does not link docs/configuration.md#the-test-map"
# Bug (#638): the front page did not name the Tests page, one of the Board's main parts. All features, on the front
# page, links it.
grep -qF '](docs/board.md#tests-page)' <(awk '/^## / { on = ($0 == "## All features"); next } on' "$R") \
  || fail "the README's All features part does not link docs/board.md#tests-page"
! grep -qw OWNER "$R" || fail "the README still says OWNER where the account name belongs"
for s in 'judge' 'Declined' 'with no second run' '/conveyor-belt:foreman' 'setup --foreman' 'lane fast review' \
  'lane fast land' 'lane fast reset' 'Research lane**, read-only' '/conveyor-belt:review' '/conveyor-belt:away' \
  'control hold' 'control release' 'conveyor.sh retry' 'Users and authenticator codes' 'Accounts' 'API proxy' 'Belt 3D' \
  'Depends on: #N' 'waiting list' 'Wait for the issues it depends on' 'control dep-guard off' 'control force <issue>' 'Queue anyway' \
  'control reviewer opencode ' 'opencode auth login' 'codex debug models' 'conveyor.sh clis' \
  '`history` prints, whole, the lists the snapshot cuts'; do # bug: a reader cannot find the cut lists' full history
  grep -qF -- "$s" "${PAGES[@]}" || fail "no page names: $s"
done
for f in CONTRIBUTING.md CODE_OF_CONDUCT.md SECURITY.md; do
  [ -s "$SRC/$f" ] && grep -qF "]($f)" "$R" || fail "$f is missing, or the README does not link it"
done
# Pages for contributors, not users, are reached from CONTRIBUTING.md (bug: an engine reference or issue form no page links).
for f in conveyor/README.md .github/ISSUE_TEMPLATE/; do
  [ -e "$SRC/$f" ] && grep -qF "]($f)" "$SRC/CONTRIBUTING.md" || fail "$f is missing, or CONTRIBUTING.md does not link it"
done
# Bug (#1982): the core card rules only grew, as no author was told a size ceiling or where a new rule goes. A rule for
# authors has no behaviour to run, so its text is checked: the
# ceiling, and the placement order with each file it names there.
c=$SRC/CONTRIBUTING.md
grep -qF 'The core file stays at 2,560 words or fewer' "$c" || fail "CONTRIBUTING.md states no ceiling for card-core.md"
# Each item is checked whole, with its number, so a swap of two items' texts (each rule and its place) fails too.
# Bug: the rule the code or the docs already state came last, after three places that fit every rule by its scope,
# so the first place that fits was never "none" and such a rule went into a rule file. It comes first.
mapfile -t got < <(grep -E '^  [0-9]+\. A rule ' "$c")
exp=("A rule that a session can find by reading the code or the docs goes in none of the rule files below."
  "A rule for every card of every project goes in \`conveyor/rules/card-core.md\`."
  "A rule for every card of one project goes in that project's \`.conveyor/card-rules.md\`."
  "A rule for the cards of one area goes in that area's rule file")
[ "${#got[@]}" = 4 ] || fail "CONTRIBUTING.md has ${#got[@]} numbered rule places, not 4"
for i in 0 1 2 3; do
  [[ ${got[i]-} == "  $((i + 1)). ${exp[i]}"* ]] || fail "CONTRIBUTING.md's rule place $((i + 1)) is not \"${exp[i]}\" (it is: ${got[i]-none})"
done
for f in conveyor/rules/card-core.md .conveyor/card-rules.md .conveyor/project.json; do
  [ -e "$SRC/$f" ] && grep -qF "\`$f\`" "$c" || fail "$f is missing, or CONTRIBUTING.md's placement rule does not name it"
done
grep -q 'Contributor Covenant' "$SRC/CODE_OF_CONDUCT.md" || fail "the code of conduct is not the Contributor Covenant"
# The visuals: the brand, the badges and the diagram are shown (the owner removed the demo video). Bug: a picture
# dropped from the README.
for s in 'src="docs/brand.svg"' 'src="https://img.shields.io/' 'src="docs/how-it-works.svg"'; do
  grep -qF -- "$s" "$R" || fail "the README does not show: $s"
done
# Bug (#641): the Belt 3D GIF missing, or shown with no alt text. Its alt text says what it shows. (It is no longer
# the picture before the diagram: the diagram moved into What Conveyor is.)
gif=$(grep -oE '<img [^>]*src="docs/belt-3d.gif"[^>]*>' "$R")
[ -n "$gif" ] || fail "the README does not show docs/belt-3d.gif"
grep -qE 'alt="[^"]{20,}"' <<<"$gif" || fail "docs/belt-3d.gif has no alt text that says what it shows"
# Each file the README links or shows is in the repo. Bug: a link or picture to a file that was moved or never added.
listed=$(git -C "$SRC" -c core.quotePath=false ls-files -co --exclude-standard) || fail "git could not list the checkout"
declare -A paths=()
while IFS= read -r path; do
  while [[ -n $path && -z ${paths[$path]:-} ]]; do
    paths[$path]=1
    [[ $path == */* ]] || break
    path=${path%/*}
  done
done <<<"$listed"
while read -r f; do
  path=${f#./}
  [ -e "$SRC/$f" ] && [[ -n ${paths[${path%/}]:-} ]] || fail "the README links $f, which the repo does not have"
done < <(grep -oE '(src|href)="[^"]+"|\]\([^)]+\)' "$R" | sed -E 's/^(src|href)="//; s/"$//; s/^\]\(//; s/\)$//; s/#.*//' \
  | grep -vE '^(https?:|mailto:|$)' | sort -u)
# Every command conveyor.sh takes (a line of its command table, `cmd <command> ...`) is named on a page. Bug: a
# command added to the engine and never documented.
cmds=$(sed -nE 's/^cmd ([a-z][a-z-]*) .*/\1/p' "$SRC/conveyor/conveyor.sh"); [ -n "$cmds" ] || fail "conveyor.sh's command table was not read"
page_commands() {
  perl -ne 'print "$1\n" while /`(?:conveyor\.sh )?([a-z][a-z-]*)(?=[ `])/g' "$@" | sort -u
}
# A longer command must not cover its prefix. Two examples on one line must both count.
[ "$(page_commands <<<'`run-all` and `conveyor.sh test files`, then `open.')" = $'run-all\ntest' ] ||
  fail "the command scan missed a name or accepted a partial name"
documented=$(page_commands "${PAGES[@]}") || fail "the pages could not be read"
while read -r c; do
  [[ $'\n'$documented$'\n' == *$'\n'"$c"$'\n'* ]] || fail "no page names the command conveyor.sh $c"
done <<<"$cmds"
# Bug (#630): the user's steps on the front page asked for a clone, a host file and a terms file written by hand, and
# a foreground run with CONVEYOR_MAIN, which setup does or the docs hold. Install, Optional Claude Code plugin, and
# Quick start's Set up and Start: each line of their code blocks is a documented standalone onboarding command
# (`sh install.sh`, `brew tap|install`, `conveyor setup|login|board|install-service|doctor`) or an optional Claude Code
# plugin slash command (`/plugin ...`, `/conveyor-belt:...`), and none of those. Nor conveyor.sh: setup does not put
# it on PATH, so a bare `conveyor.sh` command there fails with "command not found" on a fresh machine.
steps=$(awk '/^##+ / { on = ($0 ~ /^(## Install|### Optional Claude Code plugin|### Set up|### Start)$/); next } on' "$R")
[ -n "$steps" ] || fail "the README has no Install, Optional Claude Code plugin, Set up or Start part"
shell=$(awk '/^```/ { code = !code; next } code' <<<"$steps" \
  | grep -vE '^(sh install\.sh( |$)|brew (tap|install) |conveyor (setup|login|board|install-service|doctor)( |$)|/(plugin [a-z]|conveyor-belt:[a-z]))')
[ -z "$shell" ] || fail "the README's Install, Optional Claude Code plugin, Set up and Start parts hold a step that is not an onboarding command: $shell"
for s in host.json terms CONVEYOR_MAIN 'git clone' conveyor.sh; do
  ! grep -qF -- "$s" <<<"$steps" || fail "the README's Install, Optional Claude Code plugin, Set up and Start parts name $s"
done
# Bug (#635): the Board's page installed it by a clone of its own and four commands; `conveyor.sh board` does it.
b=$(awk '/^## / { on = ($0 == "## Install the Board"); next } on' "$SRC/docs/board.md")
grep -qF 'conveyor.sh board' <<<"$b" && ! grep -qF 'git clone' <<<"$b" || fail "docs/board.md does not install the Board by conveyor.sh board alone"
# Each plugin command the pages name is one the plugin has.
while read -r c; do
  [ -f "$SRC/commands/${c#/conveyor-belt:}.md" ] || fail "a page names $c, which the plugin does not have"
done < <(cat "${PAGES[@]}" | grep -oE '/conveyor-belt:[a-z-]+' | sort -u)
echo "ok readme"
