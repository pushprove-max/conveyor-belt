#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# The pack's model price overrides, added models and aliases (prices) on the Board's request costs (dashboard_limit.py build, the top strip's cost
# today and the limit card): an override wins over a model's built-in row, its fast mode and its long-prompt rate.
# Bug caught: overrides that priced card steps but never the requests, so "today" stayed at the built-in price.
set -euo pipefail
. "$(dirname "$0")/../../../conveyor/lib/portable.sh"; p_tools
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$(dirname "$0")/../../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
SOURCE=$(git rev-parse --show-toplevel)
LIM=$SOURCE/.claude/scripts/dashboard_limit.py
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/dashboard-limit-prices-test.XXXXXX)" && pwd -P)
trap 'rm -rf "$T"' EXIT
unset XDG_CONFIG_HOME
fail() { echo "FAIL: $*" >&2; exit 1; }

# One request's price with the overrides put over the table: [model, input, 5-min write, 1-hour write, read, output].
# Sonnet 5.5 overridden at $1 in: its fast mode is twice that ($2 for 1M in, not the built-in $4). Opus 5.5 overridden
# at $1 in: its fast mode is $2, not the built-in fast row's $8. Haiku 5.5 overridden at $1 in: a 1M-token prompt is
# $1, not its built-in long-prompt rate. gpt-6-astra:fast overridden itself keeps that rate on a long prompt.
got=$(python3 -c "import sys, json; sys.path.insert(0, '${LIM%/*}'); import dashboard_limit as d
d.use_prices({m: {'input': 1, 'output': 5, 'cacheRead': 0.1} for m in ('claude-sonnet-5-5', 'claude-opus-5-5', 'claude-haiku-5-5', 'gpt-6-astra:fast')})
print(json.dumps([d.price([0, m, 1000000, 0, 0, 0, 0]) for m in ('claude-sonnet-5-5:fast', 'claude-opus-5-5:fast', 'claude-haiku-5-5', 'claude-haiku-5-5:fast', 'gpt-6-astra:fast', 'gpt-6-astra')]))")
[ "$got" = '[2.0, 2.0, 1.0, 2.0, 1.0, 20.0]' ] || fail "the overridden request prices: $got"

# Aliases and an added model on a request, 1M tokens each: proxy/sonnet is Sonnet 5.5 ($2 input), and its fast mode
# Sonnet 5.5's fast row ($4); claude-opus-5-5 named as an alias is a model of its own and keeps its price ($4);
# my-model, added with a cache write price of $3, prices a 5-minute cache write at that and a 1-hour one at twice its
# $1 input; an ID that is no model and no alias stays unpriced. Bug caught: a session through a proxy whose model ID
# differs priced at nothing, or an alias that re-prices a real model.
got=$(python3 -c "import sys, json; sys.path.insert(0, '${LIM%/*}'); import dashboard_limit as d
d.use_prices({'claude-sonnet-5-5': {'aliases': ['proxy/sonnet', 'claude-opus-5-5']}, 'my-model': {'input': 1, 'output': 2, 'cacheRead': 0.1, 'cacheWrite': 3}})
print(json.dumps([d.price(r) for r in ([0, 'proxy/sonnet', 1000000, 0, 0, 0, 0], [0, 'proxy/sonnet:fast', 1000000, 0, 0, 0, 0], [0, 'claude-opus-5-5', 1000000, 0, 0, 0, 0],
  [0, 'my-model', 0, 1000000, 0, 0, 0], [0, 'my-model', 0, 0, 1000000, 0, 0], [0, 'proxy/other', 1000000, 0, 0, 0, 0])]))")
[ "$got" = '[2.0, 4.0, 4.0, 3.0, 2.0, null]' ] || fail "the aliased and added request prices: $got"

# A pack alias with the ID of a built-in alias: gpt-daybreak-blue-latest named by the pack for gpt-6.1-sol prices a
# 100K-input request at gpt-6.1-sol's $2 a million ($0.20), not the built-in alias's gpt-5.6-sol at $4 ($0.40). Bug
# caught (R112): the built-in alias silently won, though prices.sh saved the pack's alias with no error.
got=$(python3 -c "import sys, json; sys.path.insert(0, '${LIM%/*}'); import dashboard_limit as d
d.use_prices({'gpt-6.1-sol': {'aliases': ['gpt-daybreak-blue-latest']}})
print(json.dumps([d.canon('gpt-daybreak-blue-latest'), d.price([0, 'gpt-daybreak-blue-latest', 100000, 0, 0, 0, 0])]))")
[ "$got" = '["gpt-6.1-sol", 0.2]' ] || fail "the pack alias gpt-daybreak-blue-latest for gpt-6.1-sol: $got"

# The gpt-6.2 rows, short and over 272K input, standard and fast, each a published price (not an estimate).
# Sol: $2 in, $0.10 cached, $10 out; long $4 in, $0.20 cached. Astra: $8 in, $0.40 cached, $40 out; long $16 in,
# $0.80 cached (twice the short rate, as OpenAI publishes), $60 out; fast twice each. Bugs caught: a review on 6.2
# that showed its tokens with no cost on the Board; a long Astra request whose cached tokens cost twice the published rate.
got=$(python3 -c "import sys, json; sys.path.insert(0, '${LIM%/*}'); import dashboard_limit as d
print(json.dumps([[round(d.price(r), 9), d.estimated(r)] for r in ([0, 'gpt-6.2-sol', 100000, 0, 0, 100000, 100000], [0, 'gpt-6.2-sol', 172001, 0, 0, 100000, 0],
  [0, 'gpt-6.2-sol:fast', 1000000, 0, 0, 0, 0], [0, 'gpt-6.2-astra', 100000, 0, 0, 100000, 100000], [0, 'gpt-6.2-astra', 200000, 0, 0, 100000, 100000],
  [0, 'gpt-6.2-astra:fast', 0, 0, 0, 0, 1000000], [0, 'gpt-6.2-astra:fast', 200000, 0, 0, 100000, 100000])]))")
[ "$got" = '[[1.21, false], [0.708004, false], [8.0, false], [4.84, false], [9.28, false], [80.0, false], [18.56, false]]' ] \
  || fail "the gpt-6.2 request prices: $got"

# gpt-6-sol and the daybreak alias. A step of 1M input, 1M cached and 1M output on gpt-6-sol is $2 + $0.20 + $10; a
# request of 300K input and 1M output is over 272K, so it is at the long rates ($4 in, $15 out), one of 272K input
# is not ($2 in, $10 out). A gpt-daybreak-blue-latest step costs what the same gpt-5.6-sol step costs ($4 + $0.40 +
# $20), priced as gpt-5.6-sol. Bugs caught: Codex models the Board offers whose steps have no cost, a daybreak step unpriced.
got=$(python3 -c "import sys, json; sys.path.insert(0, '${LIM%/*}'); import dashboard_limit as d
u = {'input': 1000000, 'read': 1000000, 'output': 1000000}
c = d.card_costs({'cards': [{'steps': [{'step': 'review', 'time': '2026-11-19T00:00:00Z', 'model': m, 'usage': u} for m in ('gpt-6-sol', 'gpt-daybreak-blue-latest', 'gpt-5.6-sol')]}]})
print(json.dumps([[s['usd'], s['pricedAs']] for s in c['cards'][0]['steps']] + [round(d.price(r), 9) for r in ([0, 'gpt-6-sol', 300000, 0, 0, 0, 1000000], [0, 'gpt-6-sol', 272000, 0, 0, 0, 1000000])]))")
[ "$got" = '[[12.2, "gpt-6-sol"], [24.4, "gpt-5.6-sol"], [24.4, "gpt-5.6-sol"], 16.2, 10.544]' ] \
  || fail "the gpt-6-sol and daybreak prices: $got"

# antigravity (agy) steps: an agy slug names its effort at its end, so gemini-4-neon-high is priced as gemini-4-neon
# (1M input, 1M cached and 1M output: $3 + $0.15 + $15), and gemini-3.1-pro-low as gemini-3.1-pro ($2 + $0.20 + $12).
# Gemini 3.7 Flash has no published price, so its step stays unpriced, never $0; a word at the end that is no effort
# (gemini-4-neon-fast) is no model either. Bug caught: every agy step showed its tokens with no cost on the Board.
got=$(python3 -c "import sys, json; sys.path.insert(0, '${LIM%/*}'); import dashboard_limit as d
u = {'input': 1000000, 'read': 1000000, 'output': 1000000}
c = d.card_costs({'cards': [{'steps': [{'step': 'build', 'time': '2026-11-29T00:00:00Z', 'model': m, 'usage': u}
  for m in ('gemini-4-neon-high', 'gemini-4-neon', 'gemini-3.1-pro-low', 'gemini-3.7-flash-high', 'gemini-4-neon-fast')]}]})
print(json.dumps([[s['usd'], s.get('pricedAs')] for s in c['cards'][0]['steps']]))")
[ "$got" = '[[18.15, "gemini-4-neon"], [18.15, "gemini-4-neon"], [14.2, "gemini-3.1-pro"], [null, null], [null, null]]' ] \
  || fail "the agy step prices: $got"

# agy's other slugs and Google's dated prices (1M input, 1M cached and 1M output each). gemini-4-argon-high and
# gemini-3.8-flash-medium are priced as their models ($2 + $0.10 + $10; $0.75 + $0.075 + $3.75), and agy's Claude
# slugs claude-opus-5-5-high and claude-sonnet-5-5-medium as claude-opus-5-5 and claude-sonnet-5-5. Gemini 4 Carbon
# doubles on 2026-12-01 and Gemini 3.6 Flash on 2027-01-01: a step has the rate of the UTC day it ran, on each side of
# the change, and its trial basis too. A time that is no date is today, as the table's row is. Bugs caught: agy's
# Argon, 3.8 Flash and Claude steps unpriced; a step before or after a price change at the other day's rate.
got=$(python3 -c "import sys, json, time; sys.path.insert(0, '${LIM%/*}'); import dashboard_limit as d
u = {'input': 1000000, 'read': 1000000, 'output': 1000000}
st = lambda m, t: {'step': 'build', 'time': t, 'model': m, 'usage': u}
c = d.card_costs({'cards': [{'steps': [st(m, '2026-11-29T00:00:00Z') for m in ('gemini-4-argon-high', 'gemini-3.8-flash-medium',
  'claude-opus-5-5-high', 'claude-sonnet-5-5-medium')] + [st('gemini-4-carbon', '2026-11-30T23:59:59Z'), st('gemini-4-carbon', '2026-12-01T00:00:00Z'),
  st('gemini-3.6-flash', '2026-12-31T23:59:59Z'), st('gemini-3.6-flash-low', '2027-01-01T00:00:00Z'), st('gemini-4-argon', 'soon')]}]})
today = list(d.rate_at('gemini-4-argon', time.strftime('%Y-%m-%dT00:00:00Z', time.gmtime())))
s = c['cards'][0]['steps']
print(json.dumps([[x['usd'], x.get('pricedAs')] for x in s[:-1]] + [s[-1]['usd'] == round(sum(today), 4), c['table']['gemini-4-argon'] == today,
  d.work_cost({'steps': [st('gemini-4-carbon', '2026-12-02T00:00:00Z')]})['basis']['gemini-4-carbon']['input']]))")
[ "$got" = '[[12.1, "gemini-4-argon"], [4.575, "gemini-3.8-flash"], [24.2, "claude-opus-5-5"], [12.1, "claude-sonnet-5-5"], [12.1, "gemini-4-carbon"], [24.2, "gemini-4-carbon"], [4.575, "gemini-3.6-flash"], [9.15, "gemini-3.6-flash"], true, true, 4.0]' ] \
  || fail "the agy slugs and dated prices: $got"

# A Claude ID with a dot in its version (claude-opus-5.5, claude-haiku-4.5, also with [1m] or an agy effort) is priced
# as the dashed ID; a dot not between two digits stays. Another vendor's ID keeps its dot: gpt-4.1 is not priced as
# gpt-4-1, a model the pack adds here. Bug caught: Claude IDs with a dot in the version left unpriced.
got=$(python3 -c "import sys, json; sys.path.insert(0, '${LIM%/*}'); import dashboard_limit as d
d.use_prices({'gpt-4-1': {'input': 1, 'output': 2, 'cacheRead': 0.1}})
print(json.dumps([d.known(m) for m in ('claude-opus-5.5', 'claude-haiku-4.5', 'claude-opus-5.5[1m]', 'claude-opus-5.5-high', 'claude-opus.5-5', 'gpt-4.1', '')]))")
[ "$got" = '["claude-opus-5-5", "claude-haiku-4-5", "claude-opus-5-5", "claude-opus-5-5", null, null, null]' ] \
  || fail "known() of claude-opus-5.5, claude-haiku-4.5, claude-opus-5.5[1m], claude-opus-5.5-high, claude-opus.5-5, gpt-4.1 and '': $got"

# The same through a card's steps and the missing-price check (1M input, 1M cached and 1M output each): a
# claude-opus-5.5 step costs what a claude-opus-5-5 one does ($4 + $0.20 + $20) and Needs you does not list it;
# claude-opus-9.9, a dotted ID whose dashed ID has no row, stays unpriced and listed. Bugs caught: a dotted Claude
# step with no cost and listed as a model with no price; a dotted ID priced though no row prices its dashed ID.
got=$(python3 -c "import sys, json; sys.path.insert(0, '${LIM%/*}'); import dashboard_limit as d
u = {'input': 1000000, 'read': 1000000, 'output': 1000000}
s = d.card_costs({'cards': [{'steps': [{'step': 'build', 'time': '2026-11-30T00:00:00Z', 'model': m, 'usage': u}
  for m in ('claude-opus-5.5', 'claude-opus-5-5', 'claude-opus-9.9')]}]})['cards'][0]['steps']
print(json.dumps([[x.get('usd'), x.get('pricedAs')] for x in s] + [d.unpriced({'models': ['claude-opus-5.5', 'claude-opus-9.9', 'claude-haiku-4.5']})]))")
[ "$got" = '[[24.2, "claude-opus-5-5"], [24.2, "claude-opus-5-5"], [null, null], ["claude-opus-9.9"]]' ] \
  || fail "card_costs() of claude-opus-5.5, claude-opus-5-5 and claude-opus-9.9 steps, and unpriced() of claude-opus-5.5, claude-opus-9.9 and claude-haiku-4.5: $got"

# A price the pack sets for a model with a dated change is one rate on every day: an override wins over both of
# Google's rates. Its own process, as an override stays put in the one it ran in. Bug caught: a step after the
# change day priced at the built-in new rate over the pack's.
got=$(python3 -c "import sys, json; sys.path.insert(0, '${LIM%/*}'); import dashboard_limit as d
c = d.card_costs({'prices': {'gemini-4-carbon': {'input': 1, 'output': 1, 'cacheRead': 1}}, 'cards': [{'steps': [{'step': 'build',
  'time': '2026-12-02T00:00:00Z', 'model': 'gemini-4-carbon', 'usage': {'input': 1000000, 'read': 1000000, 'output': 1000000}}]}]})
print(json.dumps(c['cards'][0]['steps'][0]['usd']))")
[ "$got" = '3.0' ] || fail "the override over a dated price: $got"

# A step whose byModel holds <synthetic> (what Claude Code names on a message no model answered, as the note a cut-off
# session ends with) beside a priced model, and one whose byModel is <synthetic> alone with a models list of one: no
# <synthetic> in seen, no model with no price, and each step priced at its real model (1M input at Opus 5.5's $4).
# Bug caught (#1356): <synthetic> counted as a model that ran, so the Board asked for its price and left the step unpriced.
got=$(python3 -c "import sys, json; sys.path.insert(0, '${LIM%/*}'); import dashboard_limit as d
u = {'input': 1000000, 'write': 0, 'write1h': 0, 'read': 0, 'output': 0}
z = {'input': 0, 'write': 0, 'read': 0, 'output': 0}
t = {'input': 1000000, 'write': 0, 'read': 0, 'output': 0}
c = d.card_costs({'since': '2026-11-01T00:00:00Z', 'cards': [{'steps': [
  {'step': 'build', 'time': '2026-11-19T00:00:00Z', 'model': 'claude-opus-5-5', 'usage': u, 'stats': {'models': ['<synthetic>', 'claude-opus-5-5'], 'byModel': {'<synthetic>': z, 'claude-opus-5-5': t}}},
  {'step': 'fix', 'time': '2026-11-19T00:01:00Z', 'model': 'claude-opus-5-5', 'usage': u, 'stats': {'models': ['<synthetic>', 'claude-opus-5-5'], 'byModel': {'<synthetic>': t}}}]}]})
print(json.dumps([[s['usd'], s['pricedAs'], s.get('unpriced')] for s in c['cards'][0]['steps']] + [[x['model'] for x in c['seen']]]))")
[ "$got" = '[[4.0, "claude-opus-5-5", null], [4.0, "claude-opus-5-5", null], ["claude-opus-5-5"]]' ] || fail "a step with <synthetic> among its models: $got"

# Through the Board's collect: the pack's override reaches the cost today. One request today, 1M input tokens of
# Sonnet 5.5 in fast mode: $4 at the built-in price, $2 at the pack's $1 override.
MAIN=$T/main BIN=$T/bin OUT=$T/out H=$T/home
mkdir -p "$MAIN/.conveyor" "$MAIN/.claude/metrics" "$BIN" "$H/.claude/projects/p" "$T/empty"
git -C "$MAIN" init -q -b main
git -C "$MAIN" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "feat: base commit"
echo '{"prices": {"claude-sonnet-5-5": {"input": 1, "output": 5, "cacheRead": 0.1}}}' > "$MAIN/.conveyor/project.json"
printf '{"type":"assistant","requestId":"r1","timestamp":"%s","cwd":"%s","message":{"model":"claude-sonnet-5-5","usage":{"input_tokens":1000000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"speed":"fast"}}}\n' \
  "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" "$MAIN" > "$H/.claude/projects/p/s1.jsonl"
rc=0
env -u CONVEYOR_HOOK_FIRE_LOG -u CODEX_HOME TZ=UTC HOME="$H" PATH="$BIN:$PATH" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" \
  CONVEYOR_CODEX_REVIEW_HOME="$T/empty" CONVEYOR_WORKSPACES="$T/empty" CONVEYOR_SCRATCH="$T/empty" CONVEYOR_DASHBOARD_DIR="$OUT" \
  timeout "$(loadlimit 120)" bash "$SOURCE/.claude/scripts/dashboard.sh" || rc=$?
[ "$rc" -eq 0 ] || fail "dashboard.sh exited $rc"
got=$(sed -e '1s/^window\.DASH = //' -e '$s/;$//' "$OUT/data.js" | jq -c '.panels.health.data.limit.today | [.claudeUsd, .requests]')
[ "$got" = '[2.0,1]' ] || fail "the cost today at the pack's override: $got"
echo "PASS: dashboard-limit-prices"
