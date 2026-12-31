# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh perf-export <prof> <out>`: a trusted local Python pstats file as schema v1 JSON
# (tools/perfprofile.py), at the HEAD commit of the checkout it is called in (CALLED, lib/records.sh). It is the only
# command that reads marshal data. Every text of the export passes psprivate() (lib/patternscan.sh) before <out> is
# written, and <out> is written whole or not at all. Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/patternscan.sh" || exit 1
names || exit 1
[ $# = 3 ] && [ -n "$2" ] && [ -n "$3" ] || { echo "usage: conveyor.sh perf-export <prof> <out>" >&2; exit 2; }
# Why the exported texts may not be kept, or nothing. They go to psprivate() in parts, as one argument of a program has
# a size limit. The project's own name (REPO) is allowed: a package often has it in each of its paths.
perfprivate() { # <texts, one a line>
  local line part='' why
  while IFS= read -r line; do
    part+=$line$'\n'
    [ "${#part}" -ge 20000 ] || continue
    why=$(REPO='' psprivate "" "$part"); [ -z "$why" ] || { echo "$why"; return; }
    part=''
  done <<<"$1"
  REPO='' psprivate "" "$part"
}
perfexport() { # <prof> <out>
  local prof=$1 out=$2 top sha json texts why tmp
  [[ $prof == /* ]] || prof=$CALLED/$prof
  [[ $out == /* ]] || out=$CALLED/$out
  [ ! -d "$out" ] || { echo "conveyor: perf-export: <out> is a folder; give a file name" >&2; return 1; }
  [ ! "$prof" -ef "$out" ] || { echo "conveyor: perf-export: <out> is the profile itself; give another file name" >&2; return 1; }
  top=$(git -C "$CALLED" rev-parse --show-toplevel) && sha=$(git -C "$top" rev-parse --verify 'HEAD^{commit}') \
    || { echo "conveyor: perf-export: run it in a checkout that has a commit" >&2; return 1; }
  json=$(python3 "$CODE/tools/perfprofile.py" export "$prof" "$top" "$sha") || return 1
  texts=$(jq -r '[.commit, .capturedAt, .source, .metric, (.entries[] | .path, .symbol // empty)] | unique[]' <<<"$json") \
    || { echo "conveyor: perf-export: the export could not be read; nothing written" >&2; return 1; }
  why=$(perfprivate "$texts")
  [ -z "$why" ] || { echo "conveyor: perf-export: the export $why; nothing written" >&2; return 1; }
  tmp=$(mktemp "${out%/*}/.perf-export.XXXXXX") || { echo "conveyor: perf-export: the folder of <out> cannot be written" >&2; return 1; }
  printf '%s\n' "$json" > "$tmp" && mv -f "$tmp" "$out" || { rm -f "$tmp"; echo "conveyor: perf-export: <out> could not be written" >&2; return 1; }
  echo "conveyor: perf-export: wrote $(jq '.entries | length' <<<"$json") entries of project code at commit ${sha:0:9} to $2"
  echo "conveyor: perf-export: the times are given as wall time, which is wrong if the profile did not use cProfile's default timer"
}
perfexport "$2" "$3"
