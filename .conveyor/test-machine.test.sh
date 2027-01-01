#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
step=$(sed -n '/^if .*ver shellcheck --version/,/^fi$/p' "$(dirname "$0")/test-machine.sh")
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir "$T/tmp" "$T/shellcheck-v0.11.0"
export T TMPDIR="$T/tmp" SUDO='' arch

ver() { echo 0.10.0; }
uname() { echo "$arch"; }
curl() {
  echo curl >> "$T/log"
  [[ $* == "-fsSL --proto =https --proto-redir =https https://github.com/koalaman/shellcheck/releases/download/v0.11.0/shellcheck-v0.11.0.linux.$arch.tar.xz" ]] || return 1
  cat "$T/archive"
}
tar() {
  echo tar >> "$T/log"
  command tar "$@"
}
install() {
  echo install >> "$T/log"
  [[ $1 == -m && $2 == 755 && $(cat "$3") == "$arch" && $4 == /usr/local/bin/shellcheck ]]
}
export -f ver uname curl tar install

# Run the step as hostsetup does, with errexit active even when the test expects failure.
run_step() {
  : > "$T/log"
  # Replace only this architecture's official pin with the offline archive's digest.
  bash -euo pipefail -s <<< "${step/$pin/$fixture}"
}

# A swapped pin or a missing check must not let either binary through.
for arch in x86_64 aarch64; do
  case $arch in
    x86_64) pin=8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198 ;;
    aarch64) pin=12b331c1d2db6b9eb13cfca64306b1b157a86eb69db83023e261eaa7e7c14588 ;;
  esac
  echo "$arch" > "$T/shellcheck-v0.11.0/shellcheck"
  command tar -cJf "$T/archive" -C "$T" shellcheck-v0.11.0
  fixture=$(sha256sum "$T/archive")
  fixture=${fixture%% *}
  run_step
  [[ $(< "$T/log") == $'curl\ntar\ninstall' ]]
  echo "ok - $arch verified before install"
done

echo tampered >> "$T/archive"
if run_step > "$T/error" 2>&1; then exit 1; fi
[[ $(< "$T/log") == curl && $(< "$T/error") == *FAILED* ]]
[[ -z $(ls -A "$TMPDIR") ]]
echo 'ok - tampered archive never reaches tar or install'

arch=unsupported_cpu
if run_step 2> "$T/error"; then exit 1; fi
[[ ! -s $T/log && $(< "$T/error") == *"$arch"* ]]
echo 'ok - unsupported architecture rejected before curl'

unset -f ver uname curl tar install
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)

# Bug: each run made the links of python3, pip and ruff again, when they already pointed to the right files.
links=$(sed -n '/^for t in python3 pip ruff/,/^done$/p' "$ROOT/.conveyor/test-machine.sh")
run_links() { # <the folder the links point to>
  : > "$T/log"
  at=$1 bash -euo pipefail -c 'readlink() { echo "$at/${1##*/}"; }; note() { echo "$*" >> "$T/log"; }; V=/v SUDO=note; '"$links"
}
run_links /v/bin
[[ ! -s $T/log ]] || { cat "$T/log"; exit 1; }
run_links /old/bin
[[ $(< "$T/log") == "ln -sf /v/bin/python3 /usr/local/bin/python3
ln -sf /v/bin/pip /usr/local/bin/pip
ln -sf /v/bin/ruff /usr/local/bin/ruff" ]] || { cat "$T/log"; exit 1; }
echo 'ok - the tool links are made only when they point elsewhere'

# Bug: each run upgraded the packages that were already there.
packages=$(sed -n '/^packages=()/,/^fi$/p' "$ROOT/.conveyor/test-machine.sh")
run_packages() { # <the package that is not there> [coreutils source]
  : > "$T/log"
  missing=$1 utils_source_stub=${2-coreutils} bash -euo pipefail -c '
    dpkg-query() {
      if [[ $2 == *source:Package* ]]; then echo "$utils_source_stub"
      elif [[ ${!#} != "$missing" ]]; then echo installed
      fi
    }
    apt() { echo "$*" >> "$T/log"; }
  '"$packages"
}
run_packages none
[[ ! -s $T/log ]] || { cat "$T/log"; exit 1; }
run_packages gawk
[[ $(< "$T/log") == $'update -qq\ninstall -y -qq gawk' ]] || { cat "$T/log"; exit 1; }
echo 'ok - only the packages that are not there are installed'

# Ubuntu 26.04 refuses the GNU provider unless apt removes the essential uutils provider with it.
run_packages coreutils-from-gnu coreutils-from
[[ $(< "$T/log") == $'update -qq\ninstall -y -qq --allow-remove-essential coreutils-from-uutils- coreutils-from-gnu' ]] || { cat "$T/log"; exit 1; }

# The checkout step, run in a small checkout that links the real engine, with python3's venv, its pip and npm stubbed.
step=$(sed -n "/^venv='/,/^fi\$/p" "$ROOT/.conveyor/test-machine.sh")
REAL_PYTHON=$(type -P python3)
export REAL_PYTHON HOME="$T/home" XDG_DATA_HOME="$T/home/data" XDG_CONFIG_HOME="$T/home/config" PATH="$T/bin:$PATH"
VENV=$XDG_DATA_HOME/conveyor/board-venv
mkdir -p "$T/bin" "$T/repo/.conveyor" "$HOME"
ln -s "$ROOT/conveyor" "$T/repo/"
cp "$ROOT/.conveyor/deps-fresh.sh" "$T/repo/.conveyor/"
echo '{"worktree":{"setup":"npm ci"}}' > "$T/repo/.conveyor/project.json"
printf '%s\n' 'set -euo pipefail' "$step" > "$T/repo/.conveyor/test-machine.sh"
echo '{"packages":{"node_modules/a":{"version":"1.0.0"}}}' > "$T/repo/package-lock.json"
cat > "$T/bin/venv-python" << 'EOF'
#!/usr/bin/env bash
case "$*" in
  "-m pip install "*)
    echo "pip $*" >> "$T/log"
    [ ! -e "$T/pip-fails" ] || { echo 'ERROR: No matching distribution found for pyotp==0' >&2; exit 1; } ;;
  "-c import "*) ;;
  *) exit 9 ;;
esac
EOF
cat > "$T/bin/python3" << 'EOF'
#!/usr/bin/env bash
[ "$*" != "-m venv --clear $XDG_DATA_HOME/conveyor/board-venv" ] || {
  echo venv >> "$T/log"
  mkdir -p "$4/bin" && cp "$T/bin/venv-python" "$4/bin/python3"
  exit
}
exec "$REAL_PYTHON" "$@"
EOF
cat > "$T/bin/npm" << 'EOF'
#!/usr/bin/env bash
echo npm >> "$T/log"
mkdir -p node_modules/a && echo '{"version":"1.0.0"}' > node_modules/a/package.json
EOF
chmod +x "$T/bin/"*
checkout_step() {
  : > "$T/log"
  (cd "$T/repo" && bash .conveyor/test-machine.sh) > "$T/out" 2>&1
}

# Bug (#4825): no virtualenv was made, so every Python Board test failed at once; a list of its own could also drift.
checkout_step || { cat "$T/out"; exit 1; }
[[ $(< "$T/log") == "venv
pip -m pip install -q --require-hashes -r $T/repo/conveyor/../.claude/scripts/requirements.txt
npm" ]] || { cat "$T/log" "$T/out"; exit 1; }
echo "ok - the Board's virtualenv is filled from the list setup reads"

# Bug: a second run that installed again, the virtualenv or the npm packages.
checkout_step || { cat "$T/out"; exit 1; }
[[ ! -s $T/log ]] || { cat "$T/log" "$T/out"; exit 1; }
echo 'ok - a second run installs nothing'

# Bug: a virtualenv that could not be filled let the script go on, and the tests start without it.
rm -rf "$VENV"
touch "$T/pip-fails"
if checkout_step; then echo 'the script went on after pip failed'; exit 1; fi
[[ $(< "$T/out") == *pyotp* && $(< "$T/out") == *"$VENV could not be filled"* ]] || { cat "$T/out"; exit 1; }
echo 'ok - a package that cannot be installed stops the script and is named'

# A box over ssh: the engine's own setup and checkout steps, in its order, with ssh running the command in this machine.
. "$ROOT/conveyor/lib/testgit.sh"
testgit "$T/gitconfig"
git -C "$T/repo" init -q -b main
git -C "$T/repo" add .conveyor conveyor package-lock.json
git -C "$T/repo" commit -qm fixture
git -C "$T/repo" update-ref refs/remotes/origin/main HEAD
cat > "$T/bin/ssh" << 'EOF'
#!/usr/bin/env bash
exec bash -c "${!#}"
EOF
chmod +x "$T/bin/ssh"
box_run() (
  : > "$T/log"
  cd "$T/repo" || exit 1
  HERE=$ROOT/conveyor CODE=$ROOT/conveyor
  . "$HERE/lib/suitehost.sh" || exit 1
  relrec() { :; }; hostneeds() { :; }; deps() { :; }
  packget() { printf -v "$2" %s "$(jq -r ".$1" .conveyor/project.json)"; }
  REMOTE=origin BRANCH=main SH_KIND=ssh SH_TARGET=box SH_D="D='$T/box'"
  c=$(git rev-parse HEAD) && hostsetup release-prep "$c" && [ ! -s "$T/log" ] && hostcheckout release-prep "$T/wt" "$c"
) > "$T/out" 2>&1

# Bug: a list that cannot be installed on a box was not seen before the tests started.
if box_run; then echo 'the box went on to the tests after pip failed'; exit 1; fi
[[ $(< "$T/out") == *"nothing run"* && $(< "$T/out") == *pyotp* ]] || { cat "$T/log" "$T/out"; exit 1; }
echo 'ok - on a box, a package that cannot be installed stops the run and is named'

# Bug (#4825): a box runs the script before its checkout is there, and no later step made the virtualenv. The local
# pack installs npm packages alone, as one older than the commit under test does: the script must not rely on it.
rm -rf "$VENV" "$T/pip-fails"
box_run || { cat "$T/log" "$T/out"; exit 1; }
[[ $(< "$T/log") == "venv
pip -m pip install -q --require-hashes -r $T/box/wt/conveyor/../.claude/scripts/requirements.txt
npm" ]] || { cat "$T/log" "$T/out"; exit 1; }
echo "ok - on a box, the Board's virtualenv is made as the commit is checked out"
