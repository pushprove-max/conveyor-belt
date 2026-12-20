# conveyor-guard benchmark

Repeatable benchmark results comparing `CONVEYOR_GUARD_BIN=rust` (`conveyor/guard-rs`) against warmed Bash with `sh-accel` (`sh+accel`) and Bash without `sh-accel` (`sh-no-accel`) across real hooks, wrapper scripts, and fresh Node startup via `conveyor/opencode/screen.mjs`.

## How to run

```sh
python3 conveyor/guard-rs/bench.py --iters 50 --warmup 5 --breakdown --json /tmp/cg-bench.json
```

Notes on the harness (`conveyor/guard-rs/bench.py`):
- Uses only the Python 3 standard library (`time.perf_counter_ns()` for wall-clock latency, `os.wait4()` for child plus waited-descendant `ru_utime` + `ru_stime` CPU time on Linux and macOS).
- Builds `conveyor-guard` in release mode (`--locked`) if not already built (or accepts `--bin <path>` / `--build`).
- Copies the binary into a temporary `XDG_DATA_HOME/conveyor/bin/conveyor-guard`; never modifies `installed()` trees, `$VERSIONS/<sha>`, or user data directories.
- Generates `settings.json` using the real `cardsettings()` helper (`conveyor/lib/prompts.sh`) over `conveyor/card-settings.json` with an empty pack `.conveyor/hooks.json`.
- On Linux, reuses an already-warmed `sh-accel` cache (or compiles once into a temporary `XDG_CACHE_HOME` via `conveyor/tools/sh-accel/load.sh`). Both `sh+accel` and `rust` share that warmed cache so child bash hooks receive `sh-accel` propagation; `sh-no-accel` clears `BASH_ENV` / `CONVEYOR_SH_ACCEL_*` and points `XDG_CACHE_HOME` at an empty temp directory.
- Runs a sanity check (exit code and key stderr markers) for every `(scenario, arm)` pair before timing, then interleaves arms round-robin per iteration to cancel thermal/load drift.
- Percentiles use linear interpolation between sorted samples.

## Recorded results (Linux build host)

Environment:
- Date: 2026-12-20
- OS / arch: Linux 7.0.0-44-generic (`x86_64`)
- CPU: Intel(R) Core(TM) i9-9900K CPU @ 3.60GHz (16 logical CPUs; host load average during run: `2.76, 4.71, 6.59`)
- Tools: GNU bash 5.3.9(1)-release, `jq-1.8.1`, Node `v24.22.1`, `rustc 1.99.1 (58cf8f9c3 2026-10-13)`, Python `3.14.4`
- `sh-accel`: active (`builtins-x86_64-bash5.3-41b17fd65af1261b.so`, `jq` builtin: yes)
- Binary size: `487.7 KiB` (`499368` bytes, release + LTO + stripped)
- Runs: `5` warmup + `50` timed iterations per `(scenario, arm)` (round-robin interleaved)

### End-to-end through real wrappers

| Scenario | Arm | p50 (ms) | p95 (ms) | mean (ms) | user CPU (ms) | sys CPU (ms) | total CPU (ms) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `dispatch_fast_only` | `sh+accel` | 9.57 | 10.32 | 9.70 | 6.33 | 3.48 | 9.81 |
| `dispatch_fast_only` | `sh-no-accel` | 9.67 | 10.54 | 9.80 | 5.42 | 4.46 | 9.88 |
| `dispatch_fast_only` | `rust` | 7.63 | 8.43 | 7.74 | 4.65 | 2.97 | 7.62 |
| `dispatch_bash_fast` | `sh+accel` | 43.62 | 44.90 | 43.72 | 29.03 | 16.19 | 45.23 |
| `dispatch_bash_fast` | `sh-no-accel` | 41.60 | 43.47 | 41.85 | 27.42 | 15.77 | 43.20 |
| `dispatch_bash_fast` | `rust` | 44.98 | 47.06 | 45.28 | 28.89 | 17.84 | 46.73 |
| `dispatch_bash_git` | `sh+accel` | 52.33 | 54.38 | 52.63 | 35.53 | 19.03 | 54.55 |
| `dispatch_bash_git` | `sh-no-accel` | 49.56 | 51.72 | 49.89 | 33.02 | 18.56 | 51.58 |
| `dispatch_bash_git` | `rust` | 55.97 | 58.65 | 56.36 | 36.25 | 21.95 | 58.20 |
| `dispatch_bash_refuse` | `sh+accel` | 33.95 | 35.59 | 34.06 | 22.81 | 14.64 | 37.46 |
| `dispatch_bash_refuse` | `sh-no-accel` | 32.02 | 33.24 | 32.07 | 21.22 | 13.93 | 35.14 |
| `dispatch_bash_refuse` | `rust` | 31.95 | 32.74 | 31.94 | 20.38 | 14.06 | 34.44 |
| `dispatch_edit_group` | `sh+accel` | 73.28 | 76.50 | 73.76 | 51.68 | 23.99 | 75.67 |
| `dispatch_edit_group` | `sh-no-accel` | 68.97 | 72.91 | 69.32 | 47.58 | 23.41 | 70.98 |
| `dispatch_edit_group` | `rust` | 76.65 | 79.22 | 77.08 | 51.42 | 27.43 | 78.85 |
| `guardrun_stop` | `sh+accel` | 13.11 | 13.75 | 13.21 | 6.00 | 7.01 | 13.02 |
| `guardrun_stop` | `sh-no-accel` | 13.11 | 13.64 | 13.18 | 6.00 | 6.99 | 13.00 |
| `guardrun_stop` | `rust` | 13.12 | 13.61 | 13.15 | 7.06 | 6.27 | 13.33 |
| `guard_eval_deny` | `sh+accel` | 10.51 | 10.88 | 10.54 | 5.15 | 3.48 | 8.63 |
| `guard_eval_deny` | `sh-no-accel` | 10.49 | 10.83 | 10.53 | 4.65 | 3.99 | 8.64 |
| `guard_eval_deny` | `rust` | 7.76 | 8.11 | 7.82 | 4.49 | 3.18 | 7.67 |
| `guard_eval_bash` | `sh+accel` | 60.64 | 64.87 | 61.34 | 39.09 | 24.73 | 63.82 |
| `guard_eval_bash` | `sh-no-accel` | 58.97 | 65.23 | 59.51 | 37.08 | 24.68 | 61.77 |
| `guard_eval_bash` | `rust` | 54.25 | 59.06 | 54.91 | 34.29 | 22.49 | 56.79 |
| `screen_mjs_bash` | `sh+accel` | 89.23 | 95.59 | 89.51 | 60.33 | 32.98 | 93.31 |
| `screen_mjs_bash` | `sh-no-accel` | 88.00 | 91.89 | 88.09 | 58.54 | 33.12 | 91.66 |
| `screen_mjs_bash` | `rust` | 81.73 | 88.08 | 82.58 | 56.39 | 29.25 | 85.64 |
| `screen_mjs_edit` | `sh+accel` | 127.94 | 136.61 | 128.40 | 85.07 | 48.36 | 133.43 |
| `screen_mjs_edit` | `sh-no-accel` | 121.52 | 131.17 | 122.76 | 81.62 | 45.91 | 127.53 |
| `screen_mjs_edit` | `rust` | 119.63 | 130.43 | 120.52 | 79.51 | 45.14 | 124.64 |

### Relative speedup (`rust` vs baselines)

Positive delta means `rust` is faster; negative means `rust` is slower.

| Scenario | vs `sh+accel` p50 | vs `sh+accel` CPU | vs `sh-no-accel` p50 | vs `sh-no-accel` CPU |
| --- | ---: | ---: | ---: | ---: |
| `dispatch_fast_only` | 1.25x (+1.94 ms) | 1.29x (+2.19 ms) | 1.27x (+2.04 ms) | 1.30x (+2.26 ms) |
| `dispatch_bash_fast` | 0.97x (-1.36 ms) | 0.97x (-1.50 ms) | 0.92x (-3.38 ms) | 0.92x (-3.53 ms) |
| `dispatch_bash_git` | 0.93x (-3.65 ms) | 0.94x (-3.65 ms) | 0.89x (-6.41 ms) | 0.89x (-6.62 ms) |
| `dispatch_bash_refuse` | 1.06x (+2.00 ms) | 1.09x (+3.02 ms) | 1.00x (+0.07 ms) | 1.02x (+0.70 ms) |
| `dispatch_edit_group` | 0.96x (-3.37 ms) | 0.96x (-3.19 ms) | 0.90x (-7.68 ms) | 0.90x (-7.87 ms) |
| `guardrun_stop` | 1.00x (-0.01 ms) | 0.98x (-0.31 ms) | 1.00x (-0.01 ms) | 0.97x (-0.33 ms) |
| `guard_eval_deny` | 1.35x (+2.75 ms) | 1.13x (+0.96 ms) | 1.35x (+2.73 ms) | 1.13x (+0.97 ms) |
| `guard_eval_bash` | 1.12x (+6.39 ms) | 1.12x (+7.03 ms) | 1.09x (+4.72 ms) | 1.09x (+4.98 ms) |
| `screen_mjs_bash` | 1.09x (+7.50 ms) | 1.09x (+7.67 ms) | 1.08x (+6.27 ms) | 1.07x (+6.03 ms) |
| `screen_mjs_edit` | 1.07x (+8.31 ms) | 1.07x (+8.78 ms) | 1.02x (+1.89 ms) | 1.02x (+2.88 ms) |

### Overhead breakdown (direct binary & `sh-accel` tax)

| Probe | p50 (ms) | p95 (ms) | mean (ms) | user CPU (ms) | sys CPU (ms) | total CPU (ms) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `fast_only_direct_rust` | 0.87 | 0.89 | 0.87 | 0.40 | 0.34 | 0.74 |
| `bash_fast_direct_rust_no_accel` | 29.96 | 30.91 | 30.08 | 19.94 | 11.41 | 31.35 |
| `bash_fast_direct_rust_with_accel` | 38.72 | 41.95 | 39.31 | 25.96 | 14.79 | 40.75 |
| `bash_fast_wrapper_rust_no_accel` | 37.98 | 42.69 | 38.41 | 25.15 | 14.88 | 40.03 |
| `eval_deny_direct_rust` | 0.61 | 0.63 | 0.61 | 0.29 | 0.18 | 0.48 |
| `guardrun_stop_direct_rust` | 6.21 | 6.59 | 6.25 | 3.25 | 3.20 | 6.45 |
| `bash_true_no_accel` | 0.91 | 1.05 | 0.92 | 0.37 | 0.41 | 0.77 |
| `bash_true_with_accel` | 1.62 | 1.92 | 1.66 | 0.79 | 0.72 | 1.50 |
| `bash_true_with_accel_no_so` | 5.46 | 6.30 | 5.60 | 2.90 | 2.51 | 5.41 |

Scenario summary:
- `dispatch_fast_only`: `guard-dispatch.sh` + stock `git-safety.sh` on `echo hello` (fast-path skip, 0 hook spawns).
- `dispatch_bash_fast`: `guard-dispatch.sh` + all 5 real Bash hooks on `echo hello` (3 skipped, 2 executed).
- `dispatch_bash_git`: `guard-dispatch.sh` + all 5 real Bash hooks on `git status` (2 skipped, 3 executed).
- `dispatch_bash_refuse`: `guard-dispatch.sh` + all 5 real Bash hooks on `git push --force origin main` (exit 2 refusal).
- `dispatch_edit_group`: `guard-dispatch.sh` + all 5 real `Edit|Write|MultiEdit` hooks on benign `src/app.js`.
- `guardrun_stop`: `guardrun.sh` + real `lintstop.sh` (no `lint.cmd`).
- `guard_eval_deny`: `opencode/guard.sh` `permissions.deny` refusal on `Read(package-lock.json)` (0 hook spawns).
- `guard_eval_bash`: `opencode/guard.sh` -> `guard-dispatch.sh` + 5 real Bash hooks on `echo hello`.
- `screen_mjs_bash` / `screen_mjs_edit`: fresh `node` process importing `conveyor/opencode/screen.mjs` -> `opencode/guard.sh` -> `guard-dispatch.sh`.
- `bash_true_with_accel`: `bash -c true` with `CONVEYOR_SH_ACCEL_SO`, `CONVEYOR_SH_ACCEL_LOADER`, `BASH_ENV`, and `CONVEYOR_SH_ACCEL_CACHED_ONLY=1` (matching `shaccel_export` at `conveyor/tools/sh-accel/load.sh:73-77`, taking the no-hash branch at `load.sh:33`).
- `bash_true_with_accel_no_so`: `bash -c true` with `CONVEYOR_SH_ACCEL_SO` unset (matching the earlier `conveyor/guard-rs/src/shaccel.rs` behavior before it exported `CONVEYOR_SH_ACCEL_SO`, falling through to `portable.sh` + `p_sha256` at `load.sh:42`).

## Key findings

1. **End-to-end `CONVEYOR_GUARD_BIN=rust` behind the shell wrappers does not justify 4-target release distribution yet on Linux.**
   - Across all 10 scenarios, `rust` ranges from `0.93x` to `1.35x` vs `sh+accel` p50 (`0.89x` to `1.35x` vs `sh-no-accel` p50).
   - The 3 passing multi-hook `dispatch` calls (`dispatch_bash_fast`, `dispatch_bash_git`, `dispatch_edit_group`) are *slower* than `sh+accel` (`0.93x` to `0.97x`, `-1.36` to `-3.65 ms`) and `sh-no-accel` (`0.89x` to `0.92x`, `-3.38` to `-7.68 ms`).
   - Early-exit refusal on the 5-hook Bash group (`dispatch_bash_refuse`) is faster than `sh+accel` (`1.06x`, `+2.00 ms`) and even with `sh-no-accel` (`1.00x`, `+0.07 ms`).
   - Zero-spawn fast-path and deny scenarios see larger relative gains (`dispatch_fast_only`: `1.25x`, `+1.94 ms` vs `sh+accel`; `guard_eval_deny`: `1.35x`, `+2.75 ms` vs `sh+accel`).
   - `opencode/guard.sh` and `screen.mjs` with real hooks show modest gains (`1.07x` to `1.12x`, `+6.39` to `+8.31 ms` faster p50 vs `sh+accel`), mainly because `guard.sh` spawns external `jq` multiple times per call while `eval` parses JSON in Rust.
   - Fresh Node startup adds roughly `27` to `29 ms` on top of `guard_eval_bash` (`screen_mjs_bash` `81.73 ms` vs `guard_eval_bash` `54.25 ms` on `rust`, `+27.48 ms`; `89.23` vs `60.64 ms` on `sh+accel`, `+28.59 ms`), compressing the relative win from `1.12x` to `1.09x`.

2. **The bash wrapper (`guardbin_exec()` in `conveyor/lib/guardfail.sh`) adds ~6.8 to 8.0 ms to every `CONVEYOR_GUARD_BIN=rust` call before `exec`.**
   - `fast_only`: `0.87 ms` direct vs `7.63 ms` wrapped (`+6.76 ms`; `11.00x` vs `sh+accel` when invoked directly).
   - `eval_deny`: `0.61 ms` direct vs `7.76 ms` wrapped (`+7.15 ms`; `17.23x` vs `sh+accel` when invoked directly).
   - `guardrun_stop`: `6.21 ms` direct vs `13.12 ms` wrapped (`+6.91 ms`; `2.11x` vs `sh+accel` when invoked directly).
   - `bash_fast` (no accel): `29.96 ms` direct vs `37.98 ms` wrapped (`+8.02 ms`).

3. **`sh-accel` `BASH_ENV` loading costs ~0.71 ms per child `bash` on the `guard-dispatch.sh` no-hash path, and ~4.55 ms on the no-`CONVEYOR_SH_ACCEL_SO` hash path that `conveyor-guard` triggered when these results were recorded.**
   - `bash -c true`: `0.91 ms` without `sh-accel`, `1.62 ms` with `CONVEYOR_SH_ACCEL_SO` set (`+0.71 ms`, matching `shaccel_export` / `load.sh:33`), and `5.46 ms` with `CONVEYOR_SH_ACCEL_SO` unset (`+4.55 ms`, hitting `portable.sh` + `p_sha256` at `load.sh:42`).
   - When this run was recorded, `conveyor/guard-rs/src/shaccel.rs` left `CONVEYOR_SH_ACCEL_SO` unset, so `rust` paid the hash branch on every child bash hook: `bash_fast_direct_rust` went from `29.96 ms` (no accel) to `38.72 ms` (`+8.76 ms` across the 2 un-skipped hooks, matching `2 × 4.55 ms`). `shaccel.rs` now exports `CONVEYOR_SH_ACCEL_SO`.
   - Even with `CONVEYOR_SH_ACCEL_SO` set, `sh-no-accel` beats `sh+accel` on all 4 multi-hook `dispatch` scenarios (`dispatch_bash_fast`: `41.60` vs `43.62 ms`; `dispatch_bash_git`: `49.56` vs `52.33 ms`; `dispatch_bash_refuse`: `32.02` vs `33.95 ms`; `dispatch_edit_group`: `68.97` vs `73.28 ms`).

4. **Un-skipped bash hooks dominate the remaining floor.**
   - Even with both the wrapper and `sh-accel` tax removed, `bash_fast_direct_rust_no_accel` is `29.96 ms` (`1.46x`, `-13.66 ms` vs `sh+accel` `43.62 ms`), because `bash-guardrails.sh` and `adversarial-review-gate.sh` still execute as bash scripts.

## Platform notes (Linux vs macOS)

- **Linux (`x86_64`)**: Measured directly above. `sh-accel` is supported and active (with the `jq` builtin enabled). The host had light-to-moderate background load during the run (`2.76, 4.71, 6.59`), and round-robin interleaving kept the relative ratios stable across runs (an earlier run under heavier load `8.73, 9.44, 8.54` showed `dispatch_fast_only` `1.25x`, `guard_eval_deny` `1.37x`, `guard_eval_bash` `1.13x`, `screen_mjs_bash` `1.08x`, and `dispatch_bash_git` `0.94x`).
- **macOS (`arm64`, `x86_64`)**: **Not measured** on this Linux-only build host. `sh-accel` does not run on macOS, so `sh-no-accel` above is a *Linux proxy* only, not a macOS measurement. macOS typically has higher `fork`/`exec` and dyld startup costs than Linux and lacks `sh-accel`, so absolute savings from bypassing bash/jq forks may be larger there. Run `python3 conveyor/guard-rs/bench.py --iters 50 --warmup 5 --breakdown` on macOS hardware before finalizing any macOS distribution claim.
- **Linux `aarch64`**: Not measured on this `x86_64` host.

## Recommendation

**Defer 4-target release distribution** of `conveyor-guard` for now. Shipping and maintaining 4 prebuilt binaries (`x86_64`/`aarch64` on Linux and macOS) is not yet justified by the measured wrapper-path speedup on Linux (`0.93x` to `1.35x` overall vs `sh+accel` p50; `0.93x` to `0.97x` on passing multi-hook `dispatch`, `1.06x` on `dispatch_bash_refuse`, `1.07x` to `1.12x` on `opencode/guard.sh` and `screen.mjs` with hooks, and `1.25x` to `1.35x` on zero-spawn fast-path/deny calls).

If this work resumes, target the three larger wins in order:
1. Invoke `conveyor-guard` directly from `cardsettings()` and `conveyor/opencode/screen.mjs` (instead of routing through `guardbin_exec()` in bash), removing the `~6.8` to `8.0 ms` per-call wrapper overhead.
2. Re-evaluate `sh-accel` `BASH_ENV` propagation for short-lived guard hooks (saving the remaining `~0.71 ms` per child bash on Linux for both Bash and Rust dispatchers). `conveyor/guard-rs/src/shaccel.rs` now exports `CONVEYOR_SH_ACCEL_SO`, removing the `~4.55 ms` per-hook `p_sha256` tax measured above (re-run `bench.py` to refresh the recorded numbers).
3. Collect real macOS measurements with `conveyor/guard-rs/bench.py --breakdown` to decide whether macOS-only or 4-target distribution earns its release complexity.
