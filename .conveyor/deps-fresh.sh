#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Whether ./node_modules holds each package at the version ./package-lock.json pins: exit 0 when it does; else it names
# the first package that differs, or why it cannot tell, and exits 1. The worktree's setup (worktree.setup in
# .conveyor/project.json) runs it first: the node_modules linked from the main checkout can be older than this
# checkout's lock file, and then the setup installs this checkout's own. A checkout of an older commit has no copy of
# this script, so the setup runs the main checkout's copy, found through the link, in that checkout.
set -u
[ -d node_modules ] && [ -f package-lock.json ] || { echo "deps-fresh: node_modules or package-lock.json is missing" >&2; exit 1; }
# Each package the lock file installs (a link has no version of its own; an optional one can be left out on this
# machine), and its package.json under node_modules.
want=$(jq -c '[.packages | to_entries[] | select((.key | startswith("node_modules/")) and .value.link != true) | {key, version: .value.version, optional: (.value.optional == true)}]' package-lock.json 2>/dev/null) \
  || { echo "deps-fresh: package-lock.json cannot be read" >&2; exit 1; }
mapfile -t files < <(jq -r '.[] | .key + "/package.json"' <<<"$want")
have='{}'
if [ "${#files[@]}" -gt 0 ]; then
  # A package.json that is not there is left out: the comparison below finds that package missing.
  mapfile -t there < <(for f in "${files[@]}"; do [ ! -f "$f" ] || printf '%s\n' "$f"; done)
  [ "${#there[@]}" = 0 ] || have=$(jq -nc '[inputs | {key: (input_filename | rtrimstr("/package.json")), value: .version}] | from_entries' "${there[@]}" 2>/dev/null) \
    || { echo "deps-fresh: a package.json under node_modules cannot be read" >&2; exit 1; }
fi
bad=$(jq -r --argjson have "$have" 'map(select($have[.key] != .version and (.optional and $have[.key] == null | not)))
  | first // empty | "\(.key) is \($have[.key] // "missing"), and package-lock.json pins \(.version)"' <<<"$want") || exit 1
[ -z "$bad" ] || { echo "deps-fresh: $bad" >&2; exit 1; }
