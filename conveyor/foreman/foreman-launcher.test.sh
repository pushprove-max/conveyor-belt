#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's start names foreman.sh by one command whose path is the same in every engine version (lib.sh launcher),
# not by its path in a version folder, and that command runs the project's current engine.
# Bug it catches: the start named foreman.sh by its path in the engine's version folder (in every place it names it, about 1 KB); the
# folder was gone when the Foreman ran the command, because the project's engine had moved to a newer one.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_LAUNCH CONVEYOR_CARD CONVEYOR_LANE CLAUDE_CONFIG_DIR CLAUDE_PROJECT_DIR CONVEYOR_MACHINE_ID
export CLAUDE_PLUGIN_OPTION_boardAutoOpen=false ENG=$SRC/../conveyor.sh
# The ask seam (lib.sh ask): `auto standing <run>` runs the engine on the record's main; any other ask fails.
export CONVEYOR_FOREMAN_ASK='[[ $CONVEYOR_CMD == "auto standing "?* ]] || exit 3; cd "$CONVEYOR_MAIN" && bash "$ENG" auto standing "${CONVEYOR_CMD#auto standing }"'
fail() { echo "FAIL [launcher-$CASE]: $*" >&2; exit 1; }
# fixture <case>: the Foreman's checkout of alpha, which follows the plugin's main and has every standing kind on.
fixture() {
  T=$B/$1 CASE=$1
  export HOME=$T/home XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/xstate
  M=$T/alpha FD=$T/foreman L=$T/data/conveyor/foreman.sh
  export CONVEYOR_FOREMAN_DIR=$FD CONVEYOR_MAIN=$M
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$FD" "$M/.conveyor" && git init -q "$M" \
    && jq '.plugin = {follow: "main"} | .auto.standing = ["asked-fix", "review-followup", "release-check", "fixed-block", "review-retry"]' \
      "$SRC/../lib/test-pack.json" > "$M/.conveyor/project.json" \
    && git -C "$M" remote add origin https://example.com/acme/alpha.git \
    && jq -n --arg h "$M" '{records: [{repo: "alpha", main: $h}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the fixture was not made"
}
# install <commit>: a version folder whose foreman.sh says which engine ran it; record <commit>: the project's engine record.
install() { mkdir -p "$XDG_DATA_HOME/conveyor/versions/$1/conveyor/foreman" \
  && printf '#!/usr/bin/env bash\necho "engine %s: $*"\n' "$1" > "$XDG_DATA_HOME/conveyor/versions/$1/conveyor/foreman/foreman.sh" || fail "install $1 failed"; }
record() { jq -n --arg c "$1" '{commit: $c}' > "$M/.git/conveyor-engine.json" || fail "the engine record was not made"; }
start() { (cd "$M" && bash "$SRC/foreman.sh" claim sA) || fail "the claim failed"; }
# nosuch_ok <foreman.sh>: `procedures nosuch` exits 2 with an empty stdout and stderr the same bytes as $T/err.want (sets rc).
nosuch_ok() { (cd "$M" && bash "$1" procedures nosuch > "$T/ns.out" 2> "$T/proc.err"); rc=$?
  [ "$rc" = 2 ] && [ ! -s "$T/ns.out" ] && cmp -s "$T/proc.err" "$T/err.want"; }
# sections_ok <foreman.sh>: `procedures "filing an issue"` prints the same bytes as $T/sec.want, and nosuch_ok holds.
sections_ok() { (cd "$M" && bash "$1" procedures "filing an issue" > "$T/sec.out") && cmp -s "$T/sec.out" "$T/sec.want" && nosuch_ok "$1"; }

# The start and the standing kinds name the one command, no version-folder path (not the engine's own folder either),
# and the start is shorter than it was with the versioned path in the same places.
t_text() {
  local st old n rc v=0123456789abcdef0123456789abcdef01234567
  # The fixture's folder is padded to its length in a card's test slot (/tmp/tmp.<x>.tmp/f/tmp.<y>, 40 characters). Bug
  # (#1557): the start, which names the launcher's path in each place, kept its standing kinds at a short /tmp path (and
  # failed only the count below), but went over its limit in the slot and lost its standing kinds.
  local B=$B; [ "${#B}" -ge 39 ] || B+=/$(printf '%*s' $((39 - ${#B})) '' | tr ' ' p)
  fixture text
  st=$(start)
  grep -qF -- '# STANDING YES' <<<"$st" || fail "the start has no standing kinds: $st"
  [ -x "$L" ] || fail "the start did not make $L"
  # Two places that run `ask`: the filing line's `testissue`, which also says that each `ask <project>` below it (the
  # procedures' `release-run atonce`, `control` and `suite-machine`) starts with that path, and one in the standing text
  # all kinds share (the line that gives the command each kind's commands follow); and a third, the command that prints
  # the procedures. The command is counted with its path alone too, so a start that grows or drops a command does not
  # pass on its own copy.
  n=$(grep -oF "$L ask" <<<"$st" | wc -l)
  proc=$(cd "$M" && bash "$SRC/foreman.sh" procedures) || fail "foreman.sh procedures failed"
  # The start's section form through the wrapper (#2751; the cases are in pylib/tests/foreman/test_main.py). Bug it
  # catches: a wrapper that drops the argument, so the Foreman gets the whole 12.7K-character file at each step, or a
  # section that loses a line (its Benefit: or Guards: rule) or runs on into "A mockup issue": the output must be the
  # file's own section, every line of it and no other.
  # Bug it catches: a name with no section losing exit code 2 through the wrapper, printing on stdout (which the
  # Foreman would follow), or giving no list of the sections to pick from.
  # Each output is compared byte for byte through a file with cmp: $(...) strips trailing newlines, so a check through
  # it passed a wrapper that printed one more newline, or printed only newlines on stdout for a name with no section.
  awk '/^## / { p = ($0 == "## Filing an issue") } p' "$SRC/procedures.md" > "$T/sec.want" && grep -qF 'Benefit:' "$T/sec.want" \
    && { echo 'no section "nosuch"; sections:'; sed -n 's/^## //p' "$SRC/procedures.md"; } > "$T/err.want" || fail "the expected outputs were not made"
  sections_ok "$SRC/foreman.sh" \
    || fail "foreman.sh procedures \"filing an issue\" did not print that section whole and alone, or procedures nosuch gave exit $rc, stdout '$(head -c 200 "$T/ns.out")', stderr '$(head -c 300 "$T/proc.err")'; section: $(head -c 300 "$T/sec.out")"
  # The bug's input: a wrapper that does all the above and prints one newline more, on stdout and then on stderr.
  printf '%s\n' 'bash "$REAL" "$@"; rc=$?; echo >&"$MUT_FD"; exit $rc' > "$T/mutant.sh" || fail "the mutant was not made"
  ! REAL=$SRC/foreman.sh MUT_FD=1 sections_ok "$T/mutant.sh" || fail "the check passed a wrapper that prints one more newline on stdout"
  ! REAL=$SRC/foreman.sh MUT_FD=1 nosuch_ok "$T/mutant.sh" || fail "the check passed a wrapper that prints only a newline on stdout for procedures nosuch"
  ! REAL=$SRC/foreman.sh MUT_FD=2 nosuch_ok "$T/mutant.sh" || fail "the check passed a wrapper that prints one more newline on stderr for procedures nosuch"
  # Bug it catches (a trim of the fixed text): it dropped where a command runs, so the Foreman released an issue, or
  # committed a pack, in the current project and not the project that owns it; and the path in front of the `ask <project>`
  # commands of the release suite line, so a Foreman that read them ran a command that does not exist. The rules are text
  # the Foreman's model reads, so their text is the behaviour here.
  grep -qF "release it (conveyor.sh control release <issue>, in that issue's project record) only once the owner has said yes" <<<"$st" \
    && grep -qF "In a project's main checkout, run conveyor.sh setup pack-commit" <<<"$proc" \
    && grep -qF 'on no the same with no; say what it printed' <<<"$proc" \
    && grep -qF "with $L ask <project> testissue <test file> <title> <body> (each ask <project> below starts with that path too)" <<<"$st" \
    && grep -qF 'Each `ask <project> ...` below is run as the start gives it' <<<"$proc" \
    && grep -qF 'the JSON ask <project> control prints' <<<"$proc" \
    && grep -qF 'the JSON ask <project> suite-machine check --json prints' <<<"$proc" \
    && grep -qF "run $L procedures \"<section>\" (the section for that step) and follow what it prints" <<<"$st" \
    || fail "the start lost where a command runs or the command in front of one (filing, procedures, pack-commit, control, suite-machine): $(grep -E '^# (Filing|Procedures):' <<<"$st" | cut -c1-400)"
  # The line that sends the Foreman to the plugin's owner-rules.md (a start over its limit, as this one is with the long
  # fixture paths) names the plugin's folder, not a command, so it is left out of the folder check below.
  [ "$n" -eq 2 ] && [ "$(grep -oF "$L" <<<"$st" | wc -l)" -eq 3 ] || fail "the start names $L ask $n times, not the 2 places the versioned path was in, or $L not 3 times with its procedures command: $st"
  ! grep -qE 'versions/|foreman/foreman\.sh|bash [^ ]*foreman\.sh' <<<"$st" && ! grep -vF 'owner-rules.md did not fit' <<<"$st" | grep -qF "$SRC" || fail "the start names a version-folder path: $(grep -E 'versions/|foreman/foreman\.sh|bash [^ ]*foreman\.sh' <<<"$st" | head -3)"
  # Today's text names `bash <data>/conveyor/versions/<commit>/conveyor/foreman/foreman.sh` where it now names $L: the
  # start, with the 2 commands put back, is longer by the paths removed (each over 60 characters).
  old=${st//"$L ask"/"bash $XDG_DATA_HOME/conveyor/versions/$v/conveyor/foreman/foreman.sh ask"}
  [ $((${#old} - ${#st})) -ge $((n * 60)) ] || fail "the start is ${#st} characters, only $((${#old} - ${#st})) shorter than with the versioned path in its $n places"
}

# The command runs foreman.sh of the project's current engine: the engine the record names, from the project's checkout
# or with CONVEYOR_MAIN named; when the engine moves and the version folder that was current is removed, the next run is
# on the new one; and when the folder the project's engine names is gone, it says so and runs nothing.
t_engine() {
  local a=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa b=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb out
  fixture engine
  install "$a"; record "$a"; start > /dev/null
  out=$(cd "$M" && env -u CONVEYOR_MAIN "$L" ask alpha setup 2>&1) && [ "$out" = "engine $a: ask alpha setup" ] || fail "run in the checkout: '$out' is not the engine $a's foreman.sh ask alpha setup"
  out=$(cd "$T" && CONVEYOR_MAIN=$M "$L" ask alpha setup 2>&1) && [ "$out" = "engine $a: ask alpha setup" ] || fail "run with CONVEYOR_MAIN: '$out' is not the engine $a's foreman.sh ask alpha setup"
  install "$b"; record "$b"; chmod -R u+w "$XDG_DATA_HOME/conveyor/versions/$a" && rm -rf "$XDG_DATA_HOME/conveyor/versions/${a:?}"
  out=$(cd "$M" && env -u CONVEYOR_MAIN "$L" ask alpha testissue 2>&1) && [ "$out" = "engine $b: ask alpha testissue" ] || fail "after $a was removed: '$out' is not the engine $b's foreman.sh ask alpha testissue"
  rm -rf "$XDG_DATA_HOME/conveyor/versions/${b:?}"
  out=$(cd "$M" && env -u CONVEYOR_MAIN "$L" ask alpha setup 2>&1) && fail "it ran with no engine installed: $out"
  grep -qF 'is not installed' <<<"$out" || fail "no message that the engine is not installed: $out"
}

# Bug caught (#1445): the launcher's text was moved in after a write that failed part way (cat's status was not read),
# so a cut launcher replaced the whole one; and the start said nothing of a launcher it could not make.
t_unwritten() {
  local out rc
  fixture unwritten
  start > /dev/null; cp "$L" "$T/whole"
  # A write that stops part way, as on a full disk: cat writes the first 40 bytes and fails.
  out=$( . "$SRC/lib.sh" && cat() { head -c 40; return 1; } && LAUNCHER=$L launcher 2>&1 ); rc=$?
  [ "$rc" != 0 ] && cmp -s "$L" "$T/whole" && [ -z "$(find "$T/data/conveyor" -maxdepth 1 -name 'foreman.sh.*')" ] \
    || fail "a launcher write that failed part way (exit $rc: $out) replaced the launcher, or left its temporary file: $(head -c 200 "$L"); $(ls "$T/data/conveyor")"
  # The launcher's folder cannot be written: the start says the launcher could not be made, and still prints.
  chmod a-w "$T/data/conveyor"; out=$(start); chmod u+w "$T/data/conveyor"
  grep -qxF "# WARNING: foreman: $L cannot be made new: the start's foreman.sh command may not run, or runs the launcher already there" <<<"$out" \
    && grep -qF -- '# STANDING YES' <<<"$out" \
    || fail "the start, with $L's folder not writable, does not say the launcher could not be made: $(head -c 600 <<<"$out")"
}

cases=(text engine unwritten)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" launcher- "${cases[@]}" || exit 1
echo "ok [launcher]"
