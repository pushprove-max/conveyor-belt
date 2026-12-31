# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh perf-export <prof> <out>`: a trusted local Python pstats file as schema v1 JSON
# (tools/perfprofile.py), at the HEAD commit of the checkout it is called in (CALLED, lib/records.sh). It is the only
# command that reads marshal data. Every text of the export passes psprivate() (lib/patternscan.sh) before <out> is
# written, and <out> is written whole or not at all. Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/patternscan.sh" || exit 1
. "$HERE/lib/codeaudit-profile.sh" || exit 1 # perfprivate()
names || exit 1
[ $# = 3 ] && [ -n "$2" ] && [ -n "$3" ] || { echo "usage: conveyor.sh perf-export <prof> <out>" >&2; exit 2; }
perfexport() { # <prof> <out>
  local prof=$1 out=$2 top sha json why tmp
  [[ $prof == /* ]] || prof=$CALLED/$prof
  [[ $out == /* ]] || out=$CALLED/$out
  [ ! -d "$out" ] || { echo "conveyor: perf-export: <out> is a folder; give a file name" >&2; return 1; }
  [ ! "$prof" -ef "$out" ] || { echo "conveyor: perf-export: <out> is the profile itself; give another file name" >&2; return 1; }
  top=$(git -C "$CALLED" rev-parse --show-toplevel) && sha=$(git -C "$top" rev-parse --verify 'HEAD^{commit}') \
    || { echo "conveyor: perf-export: run it in a checkout that has a commit" >&2; return 1; }
  json=$(python3 "$CODE/tools/perfprofile.py" export "$prof" "$top" "$sha") || return 1
  why=$(perfprivate <<<"$json") || { echo "conveyor: perf-export: the export could not be read; nothing written" >&2; return 1; }
  [ -z "$why" ] || { echo "conveyor: perf-export: the export $why; nothing written" >&2; return 1; }
  tmp=$(mktemp "${out%/*}/.perf-export.XXXXXX") || { echo "conveyor: perf-export: the folder of <out> cannot be written" >&2; return 1; }
  printf '%s\n' "$json" > "$tmp" && mv -f "$tmp" "$out" || { rm -f "$tmp"; echo "conveyor: perf-export: <out> could not be written" >&2; return 1; }
  echo "conveyor: perf-export: wrote $(jq '.entries | length' <<<"$json") entries of project code at commit ${sha:0:9} to $2"
  echo "conveyor: perf-export: the metric is $(jq -r .metric <<<"$json"), because a pstats file does not say if its times are wall time or CPU time"
}
perfexport "$2" "$3"
