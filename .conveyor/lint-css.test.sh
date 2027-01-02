#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Catch paint and layout transitions even after a safe item in a list.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
cat > buttons.css <<'CSS'
.btn { transition: transform 140ms,
  border-color 120ms; }
.bar { transition: width 1s; } /* lint-css: */
.all { transition: all 150ms; }
.mixed { transition: opacity 120ms, all 200ms; }
CSS
rc=0
out=$(bash "$here/lint-css.sh" buttons.css) || rc=$?
rule="non-composited-transition"
# Catch transition: all standalone and in mixed lists, while rejecting empty excuses.
if [[ $rc == 1 && $out == "buttons.css:1: $rule: "?*$'\n'"buttons.css:3: $rule: "?*$'\n'"buttons.css:4: $rule: all "?*$'\n'"buttons.css:5: $rule: all "?* ]]; then
  echo "ok 1 - lint catches mixed transitions and empty excuses"
else
  echo "not ok 1 - lint catches mixed transitions and empty excuses"
  echo "# buttons.css returned $rc: $out"
  exit 1
fi
cat > safe.css <<'CSS'
.btn { transition: transform 140ms; }
/* transition: color 120ms; */
/* lint-css: match the preview */
.preview { transition: height 1s; }
.sample { transition: background 1s; } /* lint-css: show paint cost */
/* lint-css: match the preview */
.all-above { transition: all 150ms; }
.all-same { transition: all 150ms; } /* lint-css: show paint cost */
.safe-all { transition: opacity var(--all-fast); }
.safe-sub { transition: opacity 120ms small, transform 120ms var(--all-ease); }
CSS
bash "$here/lint-css.sh" safe.css
echo "ok 2 - lint allows transform, documented exceptions, and safe all substrings"
