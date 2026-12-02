# linkslive() in lib/testlist.sh: the test links (the input, .conveyor/test-links.json) less each link the last passes
# rule out, as that function says. $t: the test files that have a pass on record ($TESTCACHE), one a line. $s: of
# those files and the links' keys, the project's test files (testpaths(), lib/issues.sh: the pack's tests.patterns),
# one a line. A project's own selector of the changed tests reads its links through this file too, so it and the
# engine follow the same links. eng, src and tst are the shapes of cachereaders() (lib/testlines.sh): a pass of a test
# file there brings no reader for a change to another test file, so such a link stands.
def eng: test("^conveyor/tests/[^/]+\\.test\\.sh$");
def src: eng or test("^conveyor/lib/[^/]+\\.sh$");
def set: split("\n") | map(select(. != "") | {key: ., value: true}) | from_entries;
($t | set) as $p | ($s | set) as $q
| def tst: $q[.] // false;
objects | with_entries(.key as $k | if ($k | startswith("main:")) or (.value | type) != "array" then .
    else .value |= map(strings | select(($p[.] | not) or (eng and ($k | src)) or (tst and ($k | tst) and . != $k))) end)
