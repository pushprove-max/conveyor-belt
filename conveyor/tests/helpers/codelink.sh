# SPDX-License-Identifier: Apache-2.0
# Main's test links for a case whose card changes code. A case file whose card's build writes a code file and whose
# sessions and reviews are written for no extra round sources this file.

# codelink <file>...: linkset (tests/lib.sh) with a.txt and each <file> linked to the fixture's stub test a.test.sh. A
# change of code with no linked test goes back to a fix session once (zerobounce(), lib/zerotests.sh), a round the
# case's sessions and reviews are not written for.
codelink() {
  linkset "$(jq -cn '{"a.txt": ["a.test.sh"]} + ([$ARGS.positional[] | {(.): ["a.test.sh"]}] | add)' --args "$@")"
}
