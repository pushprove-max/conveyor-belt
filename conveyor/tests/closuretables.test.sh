#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the release set takes the files the run-time tables name (tools/closure.sh TABLES: the command table
# of conveyor.sh, SNAPLIBS of commands/snapshot.sh, Foreman watchers of foreman/waiter.sh, FETCH of hooks/units.tsx),
# the files a computed load declares and the files hooks/hooks.json and .claude-plugin/plugin.json name.
# A missing file or an undeclared load fails the check.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug (issue 776): the command-table reader dropped a script that was missing or untracked, so the set shipped a
# command whose script was not in it, and SNAPLIBS and FETCH were not read at all. In a checkout of the set, a new
# entry of each table, with its file, is in the set with no other change; an unused sibling of a library the snapshot
# loads is not (only --unreached names it); and each entry whose file is untracked or missing fails the set, naming the
# file that holds the table and the path it expects, as does a table the reader no longer finds. Bug (issue 775): every
# tracked file of conveyor/foreman/ shipped for being in that folder; a new one no file reaches is not in the set
# (only --unreached names it).
t_closuretables() {
  local c=$T/$CASE/co o=$T/$CASE/out
  mkdir -p "$c"
  ( cd "$SRC/.." && bash conveyor/tools/closure.sh | tar -cf - -T - ) | tar -C "$c" -xf - || fail "cannot copy the release set"
  # Bug: a bare import (import './cells.js' in hooks/elements.ts) was not followed, so in a copy of the set /units and
  # mockup-diff.mjs failed to load: each imports the width helper, which was not there.
  [ -f "$c/hooks/cells.js" ] || fail "the release set misses hooks/cells.js, which hooks/elements.ts loads by a bare import"
  echo 'hello() { :; }' > "$c/conveyor/commands/hello.sh" && echo 'extra() { :; }' > "$c/conveyor/lib/extra.sh" \
    && echo 'unused() { :; }' > "$c/conveyor/lib/zzunused.sh" && echo 'echo fetch' > "$c/hooks/units-fetch2.sh" \
    && echo 'unused() { :; }' > "$c/conveyor/foreman/zzunused.sh" \
    && sed -i '/^cmd watch /a cmd hello hello.sh -' "$c/conveyor/conveyor.sh" \
    && sed -i "s/^SNAPLIBS='/SNAPLIBS='extra /" "$c/conveyor/commands/snapshot.sh" \
    && sed -i "s|^const FETCH = 'hooks/units-fetch.sh'|const FETCH = 'hooks/units-fetch2.sh'|" "$c/hooks/units.tsx" \
    && grep -qx 'cmd hello hello.sh -' "$c/conveyor/conveyor.sh" && grep -q "^SNAPLIBS='extra " "$c/conveyor/commands/snapshot.sh" \
    && grep -q "^const FETCH = 'hooks/units-fetch2.sh'" "$c/hooks/units.tsx" || fail "cannot make the fixture's table entries"
  git -C "$c" init -q && git -C "$c" add -A && git -C "$c" commit -qm set || fail "cannot make the checkout a repository"
  bash "$c/conveyor/tools/closure.sh" "$c" > "$o" || fail "closure.sh failed with every table entry's file in place"
  for f in conveyor/commands/hello.sh conveyor/lib/extra.sh hooks/units-fetch2.sh; do
    grep -qxF "$f" "$o" || fail "the set misses $f, which a table names"
  done
  ! grep -qxF conveyor/lib/zzunused.sh "$o" || fail "the set holds an unused sibling of the snapshot's libraries"
  ! grep -qxF conveyor/foreman/zzunused.sh "$o" || fail "the set holds a file of conveyor/foreman/ that no file reaches"
  [ "$(bash "$c/conveyor/tools/closure.sh" --unreached "$c")" = $'conveyor/foreman/zzunused.sh\nconveyor/lib/zzunused.sh' ] \
    || fail "--unreached did not name only the two unused files"
  # Each missing target in turn: untracked (the file is still on disk), then gone from the checkout.
  git -C "$c" rm -q --cached conveyor/commands/hello.sh || fail "cannot untrack the command's script"
  ! bash "$c/conveyor/tools/closure.sh" "$c" > /dev/null 2> "$o" || fail "closure.sh passed with a command's script untracked"
  grep -qxF 'closure: conveyor/conveyor.sh: cmd names hello.sh, but conveyor/commands/hello.sh is missing or untracked' "$o" \
    || fail "closure.sh did not name conveyor/conveyor.sh and the missing script: $(cat "$o")"
  git -C "$c" add conveyor/commands/hello.sh && git -C "$c" rm -q conveyor/lib/extra.sh || fail "cannot remove the library"
  ! bash "$c/conveyor/tools/closure.sh" "$c" > /dev/null 2> "$o" || fail "closure.sh passed with a SNAPLIBS library missing"
  grep -qxF 'closure: conveyor/commands/snapshot.sh: SNAPLIBS names extra, but conveyor/lib/extra.sh is missing or untracked' "$o" \
    || fail "closure.sh did not name snapshot.sh and the missing library: $(cat "$o")"
  echo 'extra() { :; }' > "$c/conveyor/lib/extra.sh" && git -C "$c" add conveyor/lib/extra.sh && git -C "$c" rm -q hooks/units-fetch2.sh \
    || fail "cannot remove the fetch"
  ! bash "$c/conveyor/tools/closure.sh" "$c" > /dev/null 2> "$o" || fail "closure.sh passed with the FETCH file missing"
  grep -qxF 'closure: hooks/units.tsx: FETCH names hooks/units-fetch2.sh, but hooks/units-fetch2.sh is missing or untracked' "$o" \
    || fail "closure.sh did not name units.tsx and the missing fetch: $(cat "$o")"
  # A table the reader no longer finds (renamed) fails too, not read as one with no entries.
  echo 'echo fetch' > "$c/hooks/units-fetch2.sh" && git -C "$c" add hooks/units-fetch2.sh \
    && sed -i 's/^SNAPLIBS=/LIBS=/' "$c/conveyor/commands/snapshot.sh" && git -C "$c" add conveyor/commands/snapshot.sh || fail "cannot rename SNAPLIBS"
  ! bash "$c/conveyor/tools/closure.sh" "$c" > /dev/null 2> "$o" || fail "closure.sh passed with no SNAPLIBS table"
  grep -qxF 'closure: conveyor/commands/snapshot.sh: its SNAPLIBS table names no file' "$o" \
    || fail "closure.sh did not name snapshot.sh and its missing table: $(cat "$o")"
}

# A checkout of the release set, a git repository, in $T/$CASE/co.
relset() {
  c=$T/$CASE/co o=$T/$CASE/out
  mkdir -p "$c" && ( cd "$SRC/.." && bash conveyor/tools/closure.sh | tar -cf - -T - ) | tar -C "$c" -xf - \
    && git -C "$c" init -q && git -C "$c" add -A && git -C "$c" commit -qm set || fail "cannot make a checkout of the release set"
}
# Precheck used to pass both a missing Spine helper and an undeclared release load.
t_closureprecheck() {
  local c o helper=conveyor/tests/helpers/reviewacct.sh
  relset
  mkdir -p "$c/.conveyor" && cp "$SRC/../.conveyor/"{checks.sh,project.json} "$c/.conveyor/" \
    && git -C "$c" add -f .conveyor && git -C "$c" commit -qm pack || fail "cannot add the pack"
  jq --arg h "$helper" '.test.spineHelpers -= [$h]' "$SRC/../.conveyor/project.json" > "$c/.conveyor/project.json" || fail "cannot remove $helper"
  ! bash "$c/.conveyor/checks.sh" > "$o" 2>&1 && grep -F 'test.spineHelpers' "$o" | grep -F "$helper" > /dev/null \
    || fail "precheck missed $helper: $(cat "$o")"
  cp "$SRC/../.conveyor/project.json" "$c/.conveyor/" && echo '. "$(dirname "$0")/lib/$PART.sh"' >> "$c/conveyor/report.sh" \
    || fail "cannot prepare the computed load"
  ! bash "$c/.conveyor/checks.sh" > "$o" 2>&1 && grep -Fq 'closure: conveyor/report.sh: the computed load' "$o" \
    || fail "precheck missed the computed load: $(cat "$o")"
}

# closure.sh on the checkout fails, and its message is the one given.
closurefails() { # <message> <why the set would ship wrong>
  ! bash "$c/conveyor/tools/closure.sh" "$c" > /dev/null 2> "$o" || fail "closure.sh passed: $2"
  grep -qxF "$1" "$o" || fail "closure.sh did not say '$1' ($2): $(cat "$o")"
}

# Bug (issue 777): a source or run of a path a variable completes, with no table, was not followed and not reported,
# so the set shipped without the file it loads. Such a load in a file of the set fails, naming that file; with its
# declaration (the variable's assignment marked `# closure: load`) the file it names is in the set, a missing one
# fails, and so does a declaration no load reads, which would keep a stale file in the set. A declaration of two
# words fails: the load opens 'lib/part1 part2.sh' as one path, so neither part1.sh nor part2.sh is what it loads.
t_closureloads() {
  local c o
  relset
  echo 'PART=$1; . "$(dirname "$0")/lib/$PART.sh"' >> "$c/conveyor/report.sh" && git -C "$c" add -A || fail "cannot add the load"
  closurefails 'closure: conveyor/report.sh: the computed load conveyor/lib/$PART.sh has no table and no declaration' \
    "a computed load with no table and no declaration"
  sed -i 's/^PART=$1; /PART=\x27part1 part2\x27 # closure: load\n/' "$c/conveyor/report.sh" && echo 'p() { :; }' > "$c/conveyor/lib/part1.sh" \
    && echo 'p() { :; }' > "$c/conveyor/lib/part2.sh" && git -C "$c" add -A || fail "cannot add the declaration"
  closurefails 'closure: conveyor/report.sh: the declaration of PART must hold one name, as the load reads it as one path' \
    "a declaration of two names, which the load opens as one path"
  sed -i 's/^PART=.part1 part2. /PART=part1 /' "$c/conveyor/report.sh" && git -C "$c" add -A || fail "cannot make the declaration one name"
  bash "$c/conveyor/tools/closure.sh" "$c" > "$o" || fail "closure.sh failed with a declared load's file in place: $(cat "$o")"
  grep -qxF conveyor/lib/part1.sh "$o" || fail "the set misses the file the declaration names"
  git -C "$c" rm -qf conveyor/lib/part1.sh || fail "cannot remove the declared file"
  closurefails 'closure: conveyor/report.sh: the declaration of PART names part1, but conveyor/lib/part1.sh is missing or untracked' \
    "the file the declaration names is missing"
  echo 'p() { :; }' > "$c/conveyor/lib/part1.sh" && echo 'OLD=gone # closure: load' >> "$c/conveyor/report.sh" && git -C "$c" add -A \
    || fail "cannot add an unread declaration"
  closurefails 'closure: conveyor/report.sh: no computed load reads the declaration of OLD' "a declaration no load reads"
}

# Bug: a relative Python import (from . import tables, from .controlrecord import ...) was not followed, so the set
# shipped pylib/state.py without pylib/tables.py, which it imports at its start, nor pylib/daemon.py, which
# state.py --daemon runs. Each module such an import names (two in one line, a list in parentheses over lines, a
# dotted one, one a folder up) is in the set; a name that is no file (a name the package holds) is not followed.
# Bug: the list over lines (as pylib/snapshot/assemble.py imports most of its package) was not followed, so the set
# shipped `conveyor.sh snapshot`'s build without the modules it imports.
t_closurepyrel() {
  local c o f
  relset
  for f in conveyor/pylib/tables.py conveyor/pylib/daemon.py conveyor/pylib/schema.py; do
    [ -f "$c/$f" ] || fail "the release set misses $f, which pylib/state.py imports"
  done
  mkdir -p "$c/conveyor/pylib/zzsub" && touch "$c/conveyor/pylib/zza.py" "$c/conveyor/pylib/zzb.py" \
    "$c/conveyor/pylib/zzsub/zzc.py" "$c/conveyor/zzup.py" "$c/conveyor/pylib/zzout.py" "$c/conveyor/pylib/zzp1.py" \
    "$c/conveyor/pylib/zzp2.py" \
    && printf '%s\n' 'from . import zza, zzb as b, NOFILE' 'from .zzsub.zzc import x' 'from .. import zzup' \
      'from . import (' '    zzp1,' '    zzp2 as p2,' ')' >> "$c/conveyor/pylib/state.py" \
    && git -C "$c" add -A || fail "cannot add the imports"
  bash "$c/conveyor/tools/closure.sh" "$c" > "$o" || fail "closure.sh failed with every imported file in place: $(cat "$o")"
  for f in conveyor/pylib/zza.py conveyor/pylib/zzb.py conveyor/pylib/zzsub/zzc.py conveyor/zzup.py conveyor/pylib/zzp1.py conveyor/pylib/zzp2.py; do
    grep -qxF "$f" "$o" || fail "the set misses $f, which a relative import in pylib/state.py names"
  done
  ! grep -qxF conveyor/pylib/zzout.py "$o" || fail "the set holds conveyor/pylib/zzout.py, which no file imports"
}

# Bug: the Foreman's wrappers (foreman/tell.sh and the rest) ran their module by its path, and it imported common by
# its full name (from pylib.foreman import common), which the walk does not follow: the set shipped no
# pylib/foreman/common.py nor its __init__.py, and each ported Foreman command failed at its start. Bug: the Foreman
# modules reach the scripts by common.FHERE (os.path.join(common.FHERE, "note.sh") in main.py), which the walk did not
# read as the foreman folder, so the set shipped no note.sh nor the pylib/foreman/note.py it runs. Bug: watch_conveyor.py
# waitpoll() sources "$1/pollwait.sh" in a bash -c script given common.FHERE as $1, which the walk did not read, so
# --unreached named foreman/pollwait.sh and the shipped watcher fell back to a fixed wait.
t_closureforeman() {
  local o=$T/$CASE.out f
  (cd "$SRC/.." && bash conveyor/tools/closure.sh --unreached) > "$o" || fail "closure.sh --unreached failed on this checkout: $(head -c 500 "$o")"
  ! grep -qxF conveyor/foreman/pollwait.sh "$o" \
    || fail "closure.sh --unreached named conveyor/foreman/pollwait.sh, which watch_conveyor.py waitpoll() sources by \$1 = common.FHERE"
  (cd "$SRC/.." && bash conveyor/tools/closure.sh) > "$o" || fail "closure.sh failed on this checkout: $(head -c 500 "$o")"
  grep -qxF conveyor/foreman/pollwait.sh "$o" || fail "the release set misses conveyor/foreman/pollwait.sh, which watch_conveyor.py waitpoll() sources"
  grep -qxF conveyor/foreman/procedures.md "$o" || fail "the release set misses the procedures that actions.py reads with Path(common.FHERE, name)"
  grep -qxF hooks/codex-relay.sh "$o" || fail "the release set misses the Codex wake relay"
  grep -qxF hooks/relay.sh "$o" || fail "the release set misses the shared wake loop"
  # The waiter builds filenames at run time. Following only literal paths dropped watch-idle.sh.
  local watchers
  watchers=$(bash "$SRC/foreman/waiter.sh" --watchers) || fail "cannot list the Foreman watchers"
  for f in $watchers; do
    grep -qxF "conveyor/foreman/watch-$f.sh" "$o" || fail "the release set misses the waiter's watch-$f.sh"
  done
  for f in __init__ common tell note watch_alerts flaky_fresh watch_idle watch_limit stop overlines plugin_notes unreported; do
    grep -qxF "conveyor/pylib/foreman/$f.py" "$o" || fail "the release set misses conveyor/pylib/foreman/$f.py, which a Foreman wrapper runs or its module imports"
  done
}

# Bug (issue 1756): the engine runs its Python modules by name (PYTHONPATH="$HERE" python3 -S -m pylib.state), which
# names no path, so the set shipped without pylib/ and every stdb() call failed in the install. Each module a file of
# the set runs that way is in the set with the package's __init__.py; a standard library module (py_compile) adds
# nothing and fails nothing; a missing module or __init__.py fails, naming the file that runs it. Bug: the engine parts
# run their modules from $CODE (PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.claim.state), which the walk did not
# read as the engine folder, so the set shipped no pylib/claim/ and no fastfit.py or nofollow.py.
t_closuremodules() {
  local c o f
  relset
  # testsel/: the package lib/testlist.sh and lib/testlines.sh run (python3 -S -c "$PYMOD" pylib.testsel).
  for f in __init__ state cardruns fastfit nofollow watch testsel/__init__ testsel/__main__; do
    [ -f "$c/conveyor/pylib/$f.py" ] || fail "the release set misses conveyor/pylib/$f.py"
  done
  echo 'PYTHONPATH="$(dirname "$0")" python3 -S -m pylib.extra; PYTHONPATH="$(dirname "$0")" python3 -m py_compile x.py' >> "$c/conveyor/report.sh" \
    && echo 'pass' > "$c/conveyor/pylib/extra.py" && git -C "$c" add -A || fail "cannot add the module run"
  # Bug: a run of a package (python3 -m pylib.testsel, from lib/testlist.sh) was read as pylib/testsel.py, which is no
  # file, so the set failed; the package's __init__.py and __main__.py are what it runs.
  mkdir -p "$c/conveyor/pylib/zzpkg" && echo 'PYTHONPATH="$(dirname "$0")" python3 -S -m pylib.zzpkg' >> "$c/conveyor/report.sh" \
    && echo 'pass' > "$c/conveyor/pylib/zzpkg/__init__.py" && echo 'pass' > "$c/conveyor/pylib/zzpkg/__main__.py" \
    && git -C "$c" add -A || fail "cannot add the package run"
  bash "$c/conveyor/tools/closure.sh" "$c" > "$o" || fail "closure.sh failed with the module in place: $(cat "$o")"
  grep -qxF conveyor/pylib/extra.py "$o" || fail "the set misses conveyor/pylib/extra.py, which report.sh runs by name"
  for f in __init__ __main__; do
    grep -qxF "conveyor/pylib/zzpkg/$f.py" "$o" || fail "the set misses conveyor/pylib/zzpkg/$f.py, which python3 -m pylib.zzpkg runs"
  done
  # Bug: a walk that listed a package's __main__.py when present but did not refuse the set without it.
  git -C "$c" rm -q --cached conveyor/pylib/zzpkg/__main__.py || fail "cannot untrack the package's __main__.py"
  closurefails 'closure: conveyor/report.sh: python3 -m pylib.zzpkg runs conveyor/pylib/zzpkg/__main__.py, but it is missing or untracked' \
    "a package run by name has no tracked __main__.py"
  git -C "$c" add conveyor/pylib/zzpkg/__main__.py || fail "cannot track the package's __main__.py again"
  # The same for the package the engine runs by -c "$PYMOD" (lib/testlist.sh), not by -m: a walk that refused only
  # the -m form would ship a set where each call of it fails: the test list gets no Python readers, and a rerun runs
  # the whole selection in place of the tests that had not passed and those of the files the fix changed.
  git -C "$c" rm -q --cached conveyor/pylib/testsel/__main__.py || fail "cannot untrack pylib/testsel/__main__.py"
  closurefails 'closure: conveyor/lib/testlist.sh: python3 -m pylib.testsel runs conveyor/pylib/testsel/__main__.py, but it is missing or untracked' \
    "the package lib/testlist.sh runs by -c \"\$PYMOD\" has no tracked __main__.py"
  git -C "$c" add conveyor/pylib/testsel/__main__.py || fail "cannot track pylib/testsel/__main__.py again"
  git -C "$c" rm -q --cached conveyor/pylib/extra.py || fail "cannot untrack the module"
  closurefails 'closure: conveyor/report.sh: python3 -m pylib.extra runs conveyor/pylib/extra.py, but it is missing or untracked' \
    "a module run by name is untracked"
  git -C "$c" add -A && git -C "$c" rm -qf conveyor/pylib/__init__.py || fail "cannot remove the package's __init__.py"
  # Each engine file that runs a module names it; the walk's order picks which one fails first: it can be a Foreman
  # wrapper (conveyor/foreman/watch-alerts.sh: python3 -m pylib.foreman.watch_alerts), with a - in its name and a module
  # in a package of pylib.
  ! bash "$c/conveyor/tools/closure.sh" "$c" > /dev/null 2> "$o" || fail "closure.sh passed with no conveyor/pylib/__init__.py"
  grep -qxE 'closure: conveyor/[a-z/_-]+\.sh: python3 -m pylib(\.[a-z_]+)+ runs conveyor/pylib/__init__\.py, but it is missing or untracked' "$o" \
    || fail "closure.sh did not name a file that runs a pylib module and the missing __init__.py: $(cat "$o")"
}

# Older projects refuse an update if the release drops a retired hook their settings still call through shim.sh.
t_closureretired() {
  local c o MAIN=$T/$CASE/host missing path event
  local paths=(.claude/hooks/{bash-write-rules,file-size-cop,literal-secret-warning,new-test-file-guard,suite-rerun-guard}.sh)
  relset
  . "$SRC/lib/install.sh"
  mkdir -p "$MAIN/.claude" && jq -n --args \
    '{hooks: {PreToolUse: [{hooks: [$ARGS.positional[] | {type: "command", command: ("shim.sh " + .)}]}]}}' \
    "${paths[@]}" > "$MAIN/.claude/settings.json" || fail "cannot write legacy hook settings"
  missing=$(hooksmissing "$c") || fail "cannot check legacy hook settings"
  [ -z "$missing" ] || fail "take would refuse the release for missing hooks: $missing"
  for path in "${paths[@]}"; do
    for event in PreToolUse PostToolUse; do
      "$c/$path" <<< "{\"hook_event_name\":\"$event\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"true\"}}" > "$o" \
        || fail "$path failed on $event"
      [ ! -s "$o" ] || fail "$path returned output on $event"
    done
  done
}

# Bug (issue 777): the walk did not read hooks/hooks.json's commands and modules or .claude-plugin/plugin.json's file
# fields, so a hook, a pane module or the types file Claude Code loads from the install could be missing from it. Each
# is in the set, a missing one fails naming the file that names it, and a hook only the host project runs (its
# .claude/settings.json) and a product file beside the shipped ones stay out.
t_closureplugin() {
  local c o
  relset
  for f in hooks/index.tsx hooks/sources.ts types/index.d.ts; do [ -f "$c/$f" ] || fail "the release set misses $f"; done
  mkdir -p "$c/src" && echo 'exit 0' > "$c/.claude/hooks/host-only.sh" && echo 'export {}' > "$c/hooks/product.ts" \
    && echo 'export {}' > "$c/src/app.ts" && echo 'exit 0' > "$c/.claude/hooks/new-hook.sh" && echo 'export {}' > "$c/types/next.d.ts" \
    && jq -n '{hooks: {PreToolUse: [{hooks: [{type: "command", command: "\"$CLAUDE_PROJECT_DIR\"/.claude/hooks/host-only.sh"}]}]}}' > "$c/.claude/settings.json" \
    && jq '.hooks.Stop += [{hooks: [{type: "command", command: "CONVEYOR_HOOK=1 \"${CLAUDE_PLUGIN_ROOT}\"/shim.sh .claude/hooks/new-hook.sh"}]}]' \
      "$c/hooks/hooks.json" > "$o" && mv "$o" "$c/hooks/hooks.json" \
    && jq '.types = "./types/next.d.ts"' "$c/.claude-plugin/plugin.json" > "$o" && mv "$o" "$c/.claude-plugin/plugin.json" \
    && git -C "$c" add -A || fail "cannot make the fixture"
  bash "$c/conveyor/tools/closure.sh" "$c" > "$o" || fail "closure.sh failed with every plugin file in place: $(cat "$o")"
  for f in .claude/hooks/new-hook.sh types/next.d.ts; do grep -qxF "$f" "$o" || fail "the set misses $f, which a plugin file names"; done
  for f in .claude/hooks/host-only.sh hooks/product.ts src/app.ts; do ! grep -qxF "$f" "$o" || fail "the set holds $f, which no shipped file names"; done
  [ -z "$(bash "$c/conveyor/tools/closure.sh" --unreached "$c")" ] || fail "--unreached named a file in a checkout of the set"
  git -C "$c" rm -q --cached .claude/hooks/new-hook.sh || fail "cannot untrack the new hook"
  closurefails 'closure: hooks/hooks.json: names .claude/hooks/new-hook.sh, but .claude/hooks/new-hook.sh is missing or untracked' \
    "a hook hooks.json runs is untracked"
  git -C "$c" add -A && git -C "$c" rm -qf types/next.d.ts || fail "cannot remove the types file"
  closurefails 'closure: .claude-plugin/plugin.json: names ./types/next.d.ts, but types/next.d.ts is missing or untracked' \
    "the types file plugin.json names is missing"
}
