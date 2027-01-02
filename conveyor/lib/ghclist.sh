# SPDX-License-Identifier: Apache-2.0
# Sorted list of present githubJobs/probe/prep JSON state files (builtins only), shared by snapshot-inputs.sh
# (to detect removals in snapinputs()) and hooks/units-fetch.sh (for the short stamp check).
snapghclist() { # [<state dir> <cards dir>]
  local st=${1:-$ST} cards=${2:-$CARDS} ghc p ng=0
  ghc=$st/github-checks
  shopt -q nullglob && ng=1 || shopt -s nullglob
  for p in "$st/suite-actions-probe.json" "$cards/release/prep.json" "$ghc"/*-job.json "$ghc"/*-setup.json; do
    [ -e "$p" ] && printf '%s\n' "$p"
  done
  [ "$ng" = 1 ] || shopt -u nullglob
  return 0
}
