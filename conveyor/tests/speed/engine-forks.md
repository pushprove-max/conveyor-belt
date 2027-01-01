# The programs the engine starts in its tests (#532)

#473's trace found that most of the engine suite's CPU is the engine starting programs (`batchfails` alone started
6,475, 1,820 of them `jq`). This card counted, for the whole engine suite, the programs each engine function starts,
and cut the top ones.

## How it was counted

- Every bash the suite starts traced its commands (`BASH_ENV` naming a file that runs `set -x`, with
  `BASH_XTRACEFD` on a file of its own and `PS4='+@${BASH_SOURCE[0]##*/}|${FUNCNAME[0]:-main}|${FUNCNAME[1]:-}|${BASH_SOURCE[1]:-}@ '`).
- A traced simple command whose first word is not an assignment, a builtin, a keyword or a shell function is one
  program started, counted to the function and file that ran it. `command <program>` counts as `<program>`. The
  engine's `git()` (conveyor.sh) only runs `command git`: its programs count to the function that called it.
- Checked against `strace -f -e trace=execve` on `batchfails`: 5,283 programs started (each `execve` that worked), and
  5,193 counted from the trace of that case, within 2%.
- The whole suite (`conveyor/conveyor.test.sh`, its 585 cases), in four runs of chosen cases, each under
  `timeout 600`. Before: main at 66d94fb. After: this card's change. In both runs every case passed but `pack` and
  `snapshot`, which also fail on main at 66d94fb without the trace.
- A count that depends on waits (a card's claim, asked each turn while it waits; a loop's turns) changes a little from
  run to run with the machine's load: a change of 1% or less is that, not a cut.
- Engine functions only: a function of `conveyor/conveyor.sh` or `conveyor/lib/*.sh`. The tests' own harness and stubs
  are left out. `new` is a function inside `check` (views.sh); together they went from 39,187 to 34,088.

## Top 20 engine functions by programs started

| # | Function (file) | Before | After | Change | Programs before (top) |
|---|---|---:|---:|---:|---|
| 1 | `check` (views.sh) | 25,735 | 24,014 | -7% | wc 7739, head 7657, cksum 4286, flock 2699 |
| 2 | `claim` (claim.sh) | 22,007 | 13,777 | -37% | jq 17450, mv 1934, git 1920, basename 703 |
| 3 | `card` (card.sh) | 20,216 | 20,188 | +0% | jq 8513, git 6214, rm 1819, sed 1236 |
| 4 | `installed` (install.sh) | 19,523 | 905 | -95% | git 19272, grep 114, readlink 108, find 29 |
| 5 | `run` (run.sh) | 15,778 | 15,613 | -1% | jq 7888, grep 2905, sort 2493, rm 919 |
| 6 | `slot_used` (slots.sh) | 15,133 | 14,209 | -6% | flock 14224, seq 909 |
| 7 | `cardpatch` (claim.sh) | 14,181 | 7,412 | -48% | git 9454, cut 4727 |
| 8 | `new` (views.sh) | 13,452 | 10,074 | -25% | tail 6726, head 6726 |
| 9 | `locked` (records.sh) | 12,019 | 12,003 | +0% | flock 12019 |
| 10 | `owed` (push.sh) | 11,745 | 8,378 | -29% | jq 6632, tail 3306, git 1807 |
| 11 | `rerunlist` (testrun.sh) | 10,017 | 10,016 | +0% | sed 4059, jq 2531, sort 1266, grep 633 |
| 12 | `testlogs` (session.sh) | 8,998 | 8,948 | -1% | find 4499, sort 4499 |
| 13 | `deps` (push.sh) | 8,940 | 3,405 | -62% | grep 4418, dirname 1141, mkdir 1139, git 1101 |
| 14 | `watch` (session.sh) | 8,721 | 6,977 | -20% | jq 3990, rm 3866, awk 318, mv 146 |
| 15 | `verdict` (followups.sh) | 8,718 | 8,705 | +0% | grep 3151, sort 2063, wc 2063, tail 1441 |
| 16 | `slot_try` (slots.sh) | 8,605 | 7,936 | -8% | flock 7852, seq 753 |
| 17 | `line` (records.sh) | 8,525 | 8,506 | +0% | jq 8525 |
| 18 | `donewhen` (testrun.sh) | 8,232 | 8,220 | +0% | git 3689, jq 2273, awk 1544, rm 726 |
| 19 | `tests` (testrun.sh) | 8,166 | 8,168 | +0% | git 2292, rm 2069, cat 1419, grep 823 |
| 20 | `land` (claim.sh) | 7,933 | 7,925 | +0% | git 6482, jq 1427, mv 24 |

All programs the suite started: 628,125 before, 562,064 after (10% fewer). Those of engine functions: 549,770 before,
486,281 after (11% fewer).

## What changed

- `installed`: the files of the tree are hashed in one `git hash-object` run (`xargs -0`: a few, for a tree too long for
  one command line), not one run each.
- `claim`: the card's name from its claim file's name by bash, not `basename`; a claim's pid read in the same `jq` run
  as the claim; no `jq` run for the cards a card gave way to when it is not away, for the cards it went past when there
  are none, or for the cards whose change applies together when there are none; with no other card's live claim, none
  of the steps whose answer matters only when there is one (`together`, `ready` of the card, the filters of the
  claims).
- `cardpatch` and `fits`: the patch id is cut from `git patch-id`'s line by bash, not `cut`.
- `check` (views.sh): the new lines are counted once, not twice (`new` runs three times, not four).
- `owed`: the last landed line taken by bash, not `tail`.
- `deps`: the exclude file read once, not one `grep` per linked path; its folder by bash, not `dirname`.
- `watch`: `rm` of the card's stalled mark only when there is one.
- `slot_used`, `slot_try`, `slot_pool`, `slot_cpuset`: the slots and cores counted by bash loops, not `seq`, `tr` and `wc`.

## Left as they are

- `card`, `run`, `land`, `tests`, `donewhen`: their programs are spread over many steps, no one of them large.
- `rerunlist`: its `sort -u` sorts as the locale does; one `jq` run in its place would sort by code point.
- `line`: one `jq` run per record line, which it writes.

## Recount and Bash builtins

The suite was recounted with the same `BASH_ENV` / `BASH_XTRACEFD` `set -x` trace on `nobypasses`, `review` and
`startrule` (note that `set -x` still prints simple commands executed as builtins, so these counts show command
invocations; in the original run `bwrap` could not create user namespaces in the sandbox, and the Zygote state daemon
did not start because the temp socket path exceeded `sun_path`):

- `nobypasses` (32/32 cases, `rc=0`, 600 trace files): 58,573 engine invocations (63,761 all). Top engine programs:
  `jq` 14,238, `git` 7,510, `flock` 7,244, `stat` 3,735, `rm` 3,223, `sleep` 2,762, `grep` 2,562, `python3` 2,481,
  `awk` 1,945, `sed` 1,837, `cat` 1,828, `sort` 1,196, `find` 972, `mv` 842, `wc` 645, `head` 616, `mkdir` 577,
  `ps` 471, `tail` 414, `tr` 366.
- `review` (13/13 cases, `rc=0`, 502 trace files; recounted with a short `TMPDIR` so `privmask`'s `AF_UNIX` socket starts,
  a pass-through `bwrap` shim matching `sandboxstubs()` in `conveyor/tests/helpers/engine.sh` so `chain`, `nogo` and
  `filefail` run their full review sequences, per-PID `BASH_XTRACEFD` files so `set -x` stays out of `2>&1` captures and
  `gh` stderr, and Zygote off so every trace line attributes to its `lib/*.sh` file; `nogo` loaded only the `jq` builtin
  so its 300 KB issue body stays in-process): 36,618 engine invocations (40,116 all). Top engine programs: `jq` 11,498,
  `stat` 2,866, `flock` 2,335, `ps` 2,026, `python3` 1,911, `grep` 1,861, `rm` 1,721, `awk` 1,518, `git` 1,323,
  `head` 1,176, `cat` 1,145, `sleep` 968, `sed` 966, `mv` 795, `cksum` 718, `wc` 556, `tail` 431, `sort` 397,
  `mkdir` 312, `gh` 250.
- `startrule` (26/26 cases, `rc=0`, 569 trace files): 30,692 engine invocations (35,731 all). Top engine programs:
  `flock` 10,179, `jq` 6,663, `sleep` 4,677, `sed` 1,206, `grep` 814, `stat` 772, `python3` 630, `awk` 574, `mv` 497,
  `rm` 449, `dirname` 400, `git` 379, `mkdir` 374, `head` 371, `cat` 346, `uname` 257, `gh` 205, `env` 201, `cksum` 191,
  `ps` 176.

### Programs that are now Bash builtins

In Linux test runs (`conveyor/tools/sh-accel/conveyor_builtins.c`, enabled for tests only by
`conveyor/tools/sh-accel/load.sh --test-cmds` from `conveyor/tests/zygcall.sh`; `--startup` in live loops and machine
services disables them), these programs run in-process when `PATH` finds the system binary (same device and inode as
`/usr/bin/<name>` or `/bin/<name>`), delegating any stub, unsupported flag, special operand or rare error to `PATH`:

- `jq` (existing): `-r`, `-c`, `-n`, `-e`, `-s`, `-R`, `-j`, `-S`, `-f`, `--arg`, `--argjson`, `--slurpfile`,
  `--rawfile`, `--args`, `--`.
- `flock` (new): single numeric descriptor with `-x`, `-s`, `-u`, `-n`, `-w <seconds>`, `--`. Blocking waits keep
  `SIGTERM`/`SIGINT`/`SIGHUP` interruptible (both `SIG_DFL` and bash traps) and return `1` silently on contention or
  timeout.
- `rm` (new): `-f`, `-r`, `-R`, `--`.
- `cat` (new): no options, `-`, `--`. Uses libc `open()` so the `LD_PRELOAD` read-manifest tracer
  (`conveyor/tools/libconveyor_deps.c`) still records opened and missing files.
- `mkdir` (new): `-p`, `-m <octal>` (up to `0777`), `--`.
- `stat` (new): `-L`, `-c <format>` (with `%s`, `%Y`, `%.9Y`, `%Z`, `%.9Z`, `%i`, `%d`, `%u`, `%g`, `%a`, `%n`), `--`,
  `-` operand. Delegates non-C locales for fractional times.
- `mv` (new): `-f`, `-T`, `-n` (delegates when `-f` and `-n` are combined), `--`.
- `head` (new): `-n <N>`, `-c <N>`, `-<digits>`, `--`, stdin or one file.
- `tail` (new): `-n [+]<N>`, `-c [+]<N>`, `-<digits>`, `--`, stdin or one file.
- `wc` (new): `-l`, `-c` (alone or combined), `--`, stdin or one file.
- `cksum` (new): no flags, `--`, stdin or file operands (POSIX CRC-32).

Together, these ten test-command builtins account for 19,124 of 58,573 engine invocations in `nobypasses` (32.6%, or
43.1% of non-`jq`), 12,055 of 36,618 in `review` (32.9%, or 48.0% of non-`jq`), and 13,179 of 30,692 in `startrule`
(42.9%, or 54.8% of non-`jq`) across the top-20 lists above (`cksum` in `nobypasses`, and `wc` and `tail` in
`startrule`, are outside those top-20 lists). Next candidates for a follow-up: `grep`, `sed`, `awk`, `sort`, `ps`.
