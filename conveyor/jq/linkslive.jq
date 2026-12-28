# linkslive() in lib/testlist.sh: the test links (the input, .conveyor/test-links.json) less each link the last passes
# rule out. $t: each test file followed by its manifest inputs, tab separated, one row per file. $s: of
# those files and the links' keys, the project's test files (testpaths(), lib/issues.sh: the pack's tests.patterns),
# one a line. A project's own selector of the changed tests reads its links through this file too, so it and the
# engine follow the same links. eng, src and tst are the shapes of retryreaders() (lib/testlines.sh): a pass of a test
# file there brings no reader for a change to another test file, so such a link stands. glob: a key with a * that the
# links match as a pattern (LINKRX, lib/prompts.sh; linkslive() puts LINKBAD, lib/pack.sh, before this program): a file
# added under it later is one no pass read, so its link stands (bug: src/x/**'s link to a test with a pass was dropped,
# and a new file under src/x got no test).
def glob: contains("*") and (linkbad | not);
def eng: test("^conveyor/tests/[^/]+\\.test\\.sh$");
def src: eng or test("^conveyor/lib/[^/]+\\.sh$");
def set: split("\n") | map(select(. != "") | {key: ., value: true}) | from_entries;
($t | split("\n") | map(select(. != "") | split("\t") | {key: .[0], value: .[1:]}) | from_entries) as $p | ($s | set) as $q
| def tst: $q[.] // false;
objects | with_entries(.key as $k | if ($k | startswith("main:")) or (.value | type) != "array" then .
    else .value |= map(strings | select(($p[.] | not) or ($p[.] | index($k)) or ($k | glob) or (eng and ($k | src)) or (tst and ($k | tst) and . != $k))) end)
