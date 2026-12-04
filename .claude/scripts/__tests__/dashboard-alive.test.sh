#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# dashboard.sh's heartbeat (alive, every 15 s) and its page copy (copy_view, every cycle), by function: they are
# defined here from dashboard.sh itself, with no loop. Issue 566: alive read and checksummed every page file each
# 15 s, three.js too (700 KB), to stamp `view`; the checksum is now worked out when copy_view copies a file.
set -euo pipefail
SOURCE=$(git rev-parse --show-toplevel)
. "$SOURCE/conveyor/lib/portable.sh"; p_tools
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/dashboard-alive-test.XXXXXX)" && pwd -P)
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
eval "$(sed -n '/^view_files() /p; /^copy_view() {/,/^}/p; /^alive() {/,/^}/p' "$SOURCE/.claude/scripts/dashboard.sh")"
eval "$(sed -n '/^page_files() /p; /^VIEW_DATA=/p; /^prune_view() {/,/^}/p' "$SOURCE/.claude/scripts/dashboard_service.sh")"
declare -F view_files copy_view alive page_files prune_view >/dev/null \
  || fail "dashboard.sh no longer defines view_files, copy_view and alive, or dashboard_service.sh page_files and prune_view"
VIEW_SRC=$T/src OUT=$T/out
mkdir -p "$VIEW_SRC/panels" "$OUT"
echo 'page' > "$VIEW_SRC/index.html"; echo 'core' > "$VIEW_SRC/app.js"; echo 'panel' > "$VIEW_SRC/panels/belt.js"
view() { sed -e '1s/^window\.DASH_ALIVE = //' -e '$s/;$//' "$OUT/alive.js" | jq -c .view; }
sum() { (cd "$OUT" && view_files | xargs -d '\n' cat | cksum | cut -d' ' -f1); }

# Before copy_view has worked out a checksum, view is null, which the page does not compare (no reload).
alive
[ "$(view)" = null ] || fail "alive_without_a_checksum_says_null: $(cat "$OUT/alive.js")"
copy_view
[ "$(view_files)" = "$(cat "$OUT/.view-files")" ] && [ "$(cat "$OUT/.view")" = "$(sum)" ] \
  || fail "copy_view_stamps_the_page: .view must be the checksum of the installed page files: $(cat "$OUT/.view")"
alive
[ "$(view)" = "\"$(sum)\"" ] || fail "alive_gives_copy_views_checksum: $(cat "$OUT/alive.js")"
# Bug: alive read every page file each 15 s. An installed file changed behind copy_view's back must not change view:
# alive did not read it.
was=$(view); echo 'changed here' >> "$OUT/app.js"
alive
[ "$(view)" = "$was" ] || fail "alive_reads_no_page_file: view changed with an installed file copy_view did not copy: $(cat "$OUT/alive.js")"
# A landed page change: copy_view copies it and works the checksum out again, so a page left open reloads.
echo 'new core' > "$VIEW_SRC/app.js"
copy_view; alive
[ "$(view)" = "\"$(sum)\"" ] && [ "$(view)" != "$was" ] || fail "copy_view_restamps_a_changed_page: $(cat "$OUT/alive.js")"
# A page file gone from the checkout leaves the list: the checksum is worked out again, though no file was copied.
was=$(view); rm "$VIEW_SRC/panels/belt.js"
copy_view; alive
[ "$(view)" = "\"$(sum)\"" ] && [ "$(view)" != "$was" ] || fail "copy_view_restamps_when_a_page_file_goes: $(cat "$OUT/alive.js")"
# Bug caught: the installed copy stayed, served. panels/ now holds no source page file, so only the last list names it.
[ ! -e "$OUT/panels/belt.js" ] && [ -s "$OUT/alive.js" ] || fail "copy_view_deletes_a_page_file_the_last_list_named: $(ls -AR "$OUT")"
# Nothing changed: copy_view writes nothing, not even the checksum.
before=$(stat -c '%i %Y' "$OUT/.view")
copy_view
[ "$(stat -c '%i %Y' "$OUT/.view")" = "$before" ] || fail "copy_view_unchanged_writes_nothing: .view was rewritten"
# Bug caught: a source with no page file (a checkout being moved) read as "every page file is gone" and deleted the page.
rm -rf "$VIEW_SRC"; mkdir "$VIEW_SRC"; copy_view || :  # its status is the checksum of no file, not what this checks
[ -s "$OUT/index.html" ] && [ -s "$OUT/app.js" ] || fail "copy_view_with_no_source_page_deletes_nothing: $(ls -A "$OUT")"

# Issue 2672: data.js is built only on a change, so the page counts the stream's age from alive.js's `stream`, the live
# feed's stream-alive.json copied while the feed writes it. Bug caught: alive.js had no stream, so a quiet live feed
# went from Live to "the live feed stopped" with nothing wrong; or it copied a file the stopped feed left, or one of
# another shape, and the page took it for a live stream.
eval "$(grep '^STREAM_FRESH=' "$SOURCE/.claude/scripts/dashboard_panels.sh")"
stream() { sed -e '1s/^window\.DASH_ALIVE = //' -e '$s/;$//' "$OUT/alive.js" | jq -c .stream; }
alive
[ "$(stream)" = null ] || fail "alive_with_no_feed_file_has_no_stream: $(cat "$OUT/alive.js")"
for f in '{"heardAt":"2026-12-03T02:31:44Z","host":"buildhost"}' '{"heardAt":null,"host":null}'; do
  printf '%s\n' "$f" > "$OUT/stream-alive.json"; alive
  [ "$(stream)" = "$f" ] || fail "alive_copies_the_feed_file: given $f, alive.js is $(cat "$OUT/alive.js")"
done
touch -d "$((STREAM_FRESH + 30)) seconds ago" "$OUT/stream-alive.json"; alive
[ "$(stream)" = null ] || fail "alive_drops_a_stale_feed_file: given one $((STREAM_FRESH + 30)) s old, alive.js is $(cat "$OUT/alive.js")"
for f in '' 'not json' '[1]' '{"heardAt":5,"host":"h"}' '{"heardAt":null,"host":null,"live":true}' \
  '{"heardAt":null,"host":null}{"heardAt":null,"host":null}'; do
  printf '%s' "$f" > "$OUT/stream-alive.json"; alive
  [ "$(stream)" = null ] || fail "alive_refuses_an_odd_feed_file: given '$f', alive.js is $(cat "$OUT/alive.js")"
done
echo "PASS: dashboard-alive"
