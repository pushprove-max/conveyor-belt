#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Focused tests for `conveyor.sh tracker auth set|list|remove` (pre-init, checkout-free):
# verifies $XDG_CONFIG_HOME and $HOME/.config resolution, mode 0600, masked last-4 output,
# symlink and argv-token refusals, and cwd import isolation.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/linear.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

tr_setup_iso() {
  TR_NOGIT=$T/$CASE/nogit
  TR_HOME=$T/$CASE/home
  TR_XDG=$T/$CASE/xdg
  mkdir -p "$TR_NOGIT" "$TR_HOME" "$TR_XDG"
}

# Bug caught: tracker auth required a git checkout or host.json, ignored XDG_CONFIG_HOME or $HOME/.config fallback,
# stored tracker-auth.json with permissions wider than 0600, leaked raw tokens in list/set, or left temp files.
t_trackerauthroundtrip() {
  local TR_NOGIT TR_HOME TR_XDG authfile fallback out rc mode secret stray
  tr_setup_iso
  authfile=$TR_XDG/conveyor/tracker-auth.json
  secret='glpat-very-secret-9012'

  # list on absent store succeeds without creating any folder or file.
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth list --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(jq -c '.' <<<"$out")" = '[]' ] \
    || fail "auth list --json on absent store failed: rc=$rc out=$out"
  [ ! -e "$TR_XDG/conveyor" ] || fail "auth list created $TR_XDG/conveyor"

  # Set cli, env, and token entries outside any git checkout.
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set gh-cli --type github --method cli --host github.example.com 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth set cli failed: rc=$rc out=$out"
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set ado-env --type azure-devops --method env --host dev.azure.com --org acme --env-var ADO_PAT 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth set env failed: rc=$rc out=$out"
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set gl-tok --type gitlab --method token --host gitlab.example.com --org grp --token-stdin <<<"$secret" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$secret"* ]] \
    || fail "auth set token failed or leaked secret: rc=$rc out=$out"

  mode=$(p_owner "$authfile" | cut -d ' ' -f 3)
  [ "$mode" = 600 ] || fail "expected tracker-auth.json mode 600, got ${mode:-missing}"
  stray=$(find "$TR_XDG/conveyor" -maxdepth 1 ! -name 'conveyor' ! -name 'tracker-auth.json' ! -name 'tracker-auth.lock')
  [ -z "$stray" ] || fail "stray files left in config dir: $stray"

  # list (text and --json) shows masked last-4 token and never echoes the raw secret.
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth list 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'token=****9012'* ]] && [[ $out != *"$secret"* ]] \
    || fail "auth list text wrong or leaked secret: rc=$rc out=$out"
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth list --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$secret"* ]] \
    && jq -e 'length == 3 and (map(select(.ref == "gl-tok"))[0].token == "****9012")' <<<"$out" >/dev/null \
    || fail "auth list --json wrong or leaked secret: rc=$rc out=$out"

  # remove drops only the named ref.
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth remove gl-tok 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "auth remove failed: rc=$rc out=$out"
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth list --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '[.[].ref] == ["ado-env", "gh-cli"]' <<<"$out" >/dev/null \
    || fail "auth list after remove wrong: rc=$rc out=$out"

  # Fallback to $HOME/.config/conveyor/tracker-auth.json when XDG_CONFIG_HOME is unset.
  fallback=$TR_HOME/.config/conveyor/tracker-auth.json
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN -u XDG_CONFIG_HOME HOME="$TR_HOME" \
    bash "$SRC/conveyor.sh" tracker auth set loc1 --type local --method cli 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -f "$fallback" ] \
    || fail "fallback HOME/.config store not written: rc=$rc out=$out"
  mode=$(p_owner "$fallback" | cut -d ' ' -f 3)
  [ "$mode" = 600 ] || fail "expected fallback tracker-auth.json mode 600, got ${mode:-missing}"
  [ -z "$(ls -A "$TR_NOGIT")" ] || fail "tracker auth wrote into cwd: $(ls -A "$TR_NOGIT")"
}

# Bug caught: tracker auth followed symlinked auth file/directory, accepted --token on argv,
# ignored missing refs on remove, failed --help, or imported planted Python modules from cwd.
t_trackerauthrefusals() {
  local TR_NOGIT TR_HOME TR_XDG real authfile link_xdg planted marker mjson out rc
  tr_setup_iso
  mkdir -p "$TR_XDG/conveyor"
  real=$T/$CASE/real.json
  authfile=$TR_XDG/conveyor/tracker-auth.json
  printf '{"version": 1, "refs": {}}\n' > "$real"

  # --help exits 0 with usage.
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker --help 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *'tracker auth set'* ]] || fail "tracker --help failed: rc=$rc out=$out"

  # --token on argv is refused (exit 2) without leaking the secret or creating the file.
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set r1 --type linear --method token --token s3cr3t-argv 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *'--token-stdin'* ]] && [[ $out != *'s3cr3t-argv'* ]] \
    || fail "--token on argv not refused cleanly: rc=$rc out=$out"
  [ ! -e "$authfile" ] || fail "refused --token created $authfile"

  # Symlinked auth file is refused for list and set.
  ln -s "$real" "$authfile"
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth list 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'symlink'* ]] || fail "symlinked auth file not refused on list: rc=$rc out=$out"
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set r1 --type github --method cli 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'symlink'* ]] || fail "symlinked auth file not refused on set: rc=$rc out=$out"
  rm -f "$authfile"

  # Symlinked conveyor/ dir is refused.
  link_xdg=$T/$CASE/link-xdg
  mkdir -p "$link_xdg"
  ln -s "$TR_XDG/conveyor" "$link_xdg/conveyor"
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$link_xdg" \
    bash "$SRC/conveyor.sh" tracker auth list 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'symlink'* ]] || fail "symlinked conveyor dir not refused: rc=$rc out=$out"

  # remove on missing ref exits 1.
  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth remove nonexistent 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'not found'* ]] || fail "remove missing ref not refused: rc=$rc out=$out"

  # Planted modules in cwd must never run (sys.path[0] stripped before importing pylib.tracker.auth).
  planted=$T/$CASE/planted; marker=$T/$CASE/pwned
  mjson=$(jq -Rn --arg m "$marker" '$m')
  mkdir -p "$planted/pylib"
  printf 'open(%s, "w").write("os")\nraise SystemExit(99)\n' "$mjson" > "$planted/os.py"
  printf 'open(%s, "w").write("pylib")\nraise SystemExit(99)\n' "$mjson" > "$planted/pylib/__init__.py"
  out=$(cd "$planted" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth list 2>&1); rc=$?
  [ "$rc" = 0 ] && [ ! -e "$marker" ] \
    || fail "tracker auth imported planted module from cwd: rc=$rc marker=$([ -e "$marker" ] && cat "$marker" || echo none) out=$out"
}

# Bug caught: `conveyor.sh tracker detect --json` mis-parsed GitHub, GHES, GitLab nested subgroups, Azure Repos,
# or bare SSH remotes, or created a state folder / required host.json.
t_trackerdetect() {
  local TR_NOGIT TR_HOME TR_XDG repo out rc
  tr_setup_iso
  repo=$T/$CASE/repo
  mkdir -p "$repo"
  git init -q "$repo"
  git -C "$repo" remote add origin https://github.com/Acme/Alpha.git

  check_detect() { # <url> <jq-expr> <label>
    git -C "$repo" remote set-url origin "$1"
    out=$(cd "$repo" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
      bash "$SRC/conveyor.sh" tracker detect --json 2>&1); rc=$?
    [ "$rc" = 0 ] && jq -e "$2" <<<"$out" >/dev/null \
      || fail "tracker detect ($3) failed: rc=$rc out=$out"
  }

  check_detect 'https://github.com/Acme/Alpha.git' \
    '.provider == "github" and .host == "github.com" and .repo == "acme/alpha" and .tracker.type == "github" and .forge.mode == "same"' \
    'github-https'
  check_detect 'git@ghe.example.com:Acme/Beta.git' \
    '.provider == "github" and .host == "ghe.example.com" and .repo == "acme/beta" and .tracker.host == "ghe.example.com"' \
    'ghes-ssh'
  check_detect 'https://gitlab.example.com/group/sub/repo.git' \
    '.provider == "gitlab" and .host == "gitlab.example.com" and .repo == "group/sub/repo"' \
    'gitlab-nested'
  check_detect 'https://dev.azure.com/Acme/MyProj/_git/App' \
    '.provider == "azure-devops" and .host == "dev.azure.com" and .org == "acme" and .project == "myproj" and .repo == "app"' \
    'azure-https'
  check_detect 'git@ssh.dev.azure.com:v3/Acme/MyProj/App' \
    '.provider == "azure-devops" and .host == "dev.azure.com" and .org == "acme" and .project == "myproj" and .repo == "app"' \
    'azure-ssh'
  check_detect 'git@box.example.com:project.git' \
    '.provider == "ssh" and .host == "box.example.com" and .repo == "project" and .tracker.type == "local" and .forge.mode == "none"' \
    'bare-ssh'

  # Missing remote fails cleanly without creating any state directory.
  out=$(cd "$repo" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker detect --remote nonexistent --json 2>&1); rc=$?
  [ "$rc" = 1 ] && [[ $out == *'not found'* ]] || fail "missing remote not refused: rc=$rc out=$out"
  [ ! -e "$repo/.conveyor" ] || fail "tracker detect created $repo/.conveyor"
}

# Bug caught: `conveyor.sh tracker capabilities` or `tracker test` failed pre-init, ignored pack tracker config,
# or leaked raw secrets.
t_trackercapabilitiesandtest() {
  local TR_NOGIT TR_HOME TR_XDG repo out rc secret
  tr_setup_iso
  repo=$T/$CASE/repo
  mkdir -p "$repo/.conveyor"
  git init -q "$repo"
  secret='glpat-cli-secret-2468'

  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker capabilities --type gitlab --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.type == "gitlab" and .capabilities.close_on_push == true and .capabilities.forge == true' <<<"$out" >/dev/null \
    || fail "capabilities gitlab --json failed: rc=$rc out=$out"

  printf '{"tracker":{"type":"local","storage":"state"}}\n' > "$repo/.conveyor/project.json"
  out=$(cd "$repo" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && jq -e '.ok == true and .type == "local"' <<<"$out" >/dev/null \
    || fail "tracker test local failed: rc=$rc out=$out"

  # shellcheck disable=SC2034 # set by lin_mock_start and read by lin_mock_stop
  local LIN_PORT_FILE LIN_LOG LIN_PID='' LIN_PORT LIN_URL
  lin_mock_start "$T/$CASE/linmock"
  trap 'lin_mock_stop' RETURN

  out=$(cd "$TR_NOGIT" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker auth set lin-ref --type linear --method token --host "$LIN_URL" --token-stdin <<<"$secret" 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "setup auth set failed: rc=$rc out=$out"

  printf '{"tracker":{"type":"linear","host":"%s","team":"ENG","forge":"none","authRef":"lin-ref"}}\n' "$LIN_URL" > "$repo/.conveyor/project.json"
  out=$(cd "$repo" && env -u CONVEYOR_MAIN HOME="$TR_HOME" XDG_CONFIG_HOME="$TR_XDG" \
    bash "$SRC/conveyor.sh" tracker test --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"$secret"* ]] && [[ $out == *'****2468'* ]] \
    && jq -e '.ok == true and .type == "linear" and .authRef == "lin-ref"' <<<"$out" >/dev/null \
    || fail "tracker test linear token failed or leaked secret: rc=$rc out=$out"
}
