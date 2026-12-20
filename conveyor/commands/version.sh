# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh version`: prints this copy's version and commit without reading a project checkout, host file, or state
# folder. Sourced by conveyor.sh before lib/paths.sh and lib/records.sh.
manifest=$HERE/../.claude-plugin/plugin.json
v=''
if [ -e "$manifest" ] || [ -L "$manifest" ]; then
  v=$(jq -ser 'select(length == 1) | .[0] | objects | .version | strings | select(length > 0)' "$manifest" 2>/dev/null) \
    || { echo "conveyor: $manifest: cannot read version from plugin manifest" >&2; exit 1; }
fi
c=''
top=$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null) \
  && [ "$(cd "$top/conveyor" 2>/dev/null && pwd -P)" = "$HERE" ] \
  && c=$(git -C "$HERE" rev-parse -q --verify HEAD 2>/dev/null) || c=''
if [ -n "$v" ] && [ -n "$c" ]; then
  printf 'conveyor %s (%s)\n' "$v" "$c"
elif [ -n "$v" ]; then
  printf 'conveyor %s\n' "$v"
elif [ -n "$c" ]; then
  printf 'conveyor (%s)\n' "$c"
else
  echo "conveyor unknown"
fi
