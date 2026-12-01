# SPDX-License-Identifier: Apache-2.0
# Case helpers from testmap.test.sh that other case files use too: each file that uses one sources this file.
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)

# Runs <command> (engine functions, eval'd) as the loop's commands do, in main's checkout, its output in $T/$CASE/eng.out.
mapeng() { # <command>
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" || exit 1
    names || exit 1; eval "$1" ) > "$T/$CASE/eng.out" 2>&1
}

# Main as a Node project: src/a.js and src/b.js, each read by its own test (test/a.test.js, test/b.test.js), and
# src/util.js, a helper every test reads, test/c.test.js too. A file runs alone with node --test (test.fileCommand),
# as the map's run takes it; the pack's test command is $STUB/list-cmd (test.list args).
nodemain() {
  local t
  setup '[]'; git -C "$R" rm -q a.test.sh || fail "the fixture's a.test.sh"
  mkdir -p "$R/src" "$R/test" && echo '{"name": "fixture"}' > "$R/package.json" || fail "the fixture"
  for t in a b; do echo "module.exports = () => '$t';" > "$R/src/$t.js"; done
  echo 'module.exports = (x) => x;' > "$R/src/util.js"
  for t in a b; do printf "const t = require('node:test'); const f = require('../src/%s.js'); const u = require('../src/util.js');\nt('%s', () => u(f()));\n" "$t" "$t" > "$R/test/$t.test.js"; done
  printf "const t = require('node:test'); const u = require('../src/util.js');\nt('c', () => u(1));\n" > "$R/test/c.test.js"
  git -C "$R" add -A && git -C "$R" commit -qm node || fail "main's files could not be committed"
  echo 'printf "%s\n" "$*" > "$STUB/got"' > "$STUB/list-cmd"
  tune '.test.list = "args" | .test.command = "bash \"$STUB/list-cmd\"" | .test.fileCommand = "node --test"'
}

# The map mapbuild makes of nodemain's files (t_testmapnode proves it), written as it is, on main's commit: the other
# cases start from it and pay for no run of the suite.
nodemap() {
  jq -n --arg c "$(git -C "$R" rev-parse HEAD)" --arg cmd "$(jq -r .test.command "$R/.conveyor/project.json")" '{commit: $c, command: $cmd,
    language: "node", made: "2026-11-16T00:00:00Z", seconds: 1, tests: ["test/a.test.js", "test/b.test.js", "test/c.test.js"],
    sources: {"src/a.js": ["test/a.test.js"], "src/b.js": ["test/b.test.js"], "src/util.js": ["test/a.test.js", "test/b.test.js", "test/c.test.js"]}}' \
    > "$R/.conveyor/test-map.json" || fail "the map could not be written"
}
mapis() { # <jq filter that must hold of the made map> <what>
  jq -e "$1" "$R/.conveyor/test-map.json" >/dev/null 2>&1 || fail "$2: $(cat "$R/.conveyor/test-map.json" 2>&1)"
}
