# SPDX-License-Identifier: Apache-2.0
# The title in a plan's Markdown. Sourced by lib/planrun.sh, and with lib/issueform.sh (FENCES_PY) alone by the Board's
# preview of a spec (dashboard_server_term_plan.py), so both show one title. It needs no state folder and no host file.
PLANTITLE=80     # the most characters of a plan's title in plan list (plantitle())
# <answer>: the answer as the fence reader marks it in its loose read (unfenced() of pylib/fences.py), for the block
# readers of jq/plandecision.jq (plandecsave(), plandraftsave()). Isolated (-I), with the engine's own pylib first on
# the path: a host project's `pylib` or `fences` is never read. [nohtml]: the lines of its HTML blocks are left out, a
# script, pre, style or textarea block up to its own closing tag, so no text of a script gives a title (planspectitle()).
planmarked() {
  printf '%s' "$1" | python3 -I -S -c 'import sys
sys.path.insert(0, sys.argv[1])
import fences
t, no = sys.stdin.buffer.read().decode("utf-8", "surrogateescape"), sys.argv[2] == "nohtml"
sys.stdout.buffer.write(fences.unfenced(t, mark=True, loose=True, html=not no, own=no).encode("utf-8", "surrogateescape"))' "${FENCES_PY%/*}" "${2-}"
}
PLANTRIM='def trimtitle: sub("^\\s+"; "") | sub("\\s+$"; "")
    | if length <= $k then .
      else .[0:$k] as $p
        | (if ($p | test("\\s")) then ($p | sub("\\s+\\S*$"; "")) else "" end) as $w
        | (if ($w | length) > 0 then $w else .[0:($k - 1)] end) + "…"
      end;'
# <any>: the title (JSON) in the `# ` H1 heading that is the first line with text of the Markdown on stdin, or, with any
# true, in the first line that is one; nothing with none.
planh1() {
  jq -Rs --argjson k "$PLANTITLE" --argjson any "$1" "$PLANTRIM"'
    ltrimstr("\ufeff") | split("\n") | map(select(test("\\S"))) | if $any then . else .[:1] end
    | first(.[] | rtrimstr("\r") | select(test("^#[ \t]+")) | sub("^#[ \t]+"; "") | sub("(^|[ \t]+)#+[ \t]*$"; "") | trimtitle
      | select(length > 0))'
}
# <text>: the title (JSON) in the first H1 of a spec outside fenced and HTML blocks (planmarked()); nothing with none.
planspectitle() {
  local s=$1 h
  h=$(planh1 false <<<"$s") || return 1
  # A heading that is not the first line can be a line of a code or HTML block: only then is the fence reader started.
  if [ -z "$h" ] && grep -q '^#[[:blank:]]' <<<"$s"; then
    s=$(planmarked "$s" nohtml) && h=$(planh1 true <<<"$s") || return 1
  fi
  [ -z "$h" ] || printf '%s\n' "$h"
}
