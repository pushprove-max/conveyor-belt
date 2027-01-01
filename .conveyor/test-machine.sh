#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# What this repository's test suite needs on a bare Linux box: the machine a release's suite runs on when the rule in
# the control record is an ssh box or a Namespace devbox (docs/releases.md, Where the suite runs). Conveyor runs this
# script there as the box's user, which can use sudo, and runs it again only after the script changes. It works on the
# Namespace devbox image and on Ubuntu 24.04, and it is safe to run again: a tool that is there at its version stays.
# `conveyor.sh suite-machine check` reads the `# needs: <tool> [<version>]` lines below, and names each tool the
# box lacks. The tool is the command the suite runs; the version is for people.
#
# needs: node 24
# needs: npm
# needs: python3 3.14
# needs: pip
# needs: ruff 0.17.6
# needs: shellcheck 0.11.0
# needs: gh
# needs: sort (GNU coreutils)
# needs: timeout (GNU coreutils)
# needs: find (findutils)
# needs: grep
# needs: rg (ripgrep)
# needs: sed
# needs: gawk
# needs: diff (diffutils)
# needs: gzip
# needs: file
# needs: sqlite3 (sqlite)
# (tzdata has no command: it is installed with the packages below, and the suite's time zone cases read it.)
set -euo pipefail

SUDO=sudo
[ "$(id -u)" != 0 ] || SUDO=
# The first version number in the output of a command, empty when the command is not there.
ver() { "$@" 2> /dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -n 1 || :; }
apt() { $SUDO env DEBIAN_FRONTEND=noninteractive apt-get "$@"; }

# Only the packages that are not there: apt-get install also upgrades one that is.
packages=()
# On newer Ubuntu, coreutils is a choice of providers. Conveyor sends SIGALRM to GNU timeout.
# The suite also compares GNU stat, sort and dd output and expects tail -f to sleep.
utils_source=$(dpkg-query -W -f='${source:Package}' coreutils)
utils=coreutils
[ "$utils_source" != coreutils-from ] || utils=coreutils-from-gnu
for p in curl ca-certificates xz-utils software-properties-common \
  "$utils" findutils grep ripgrep sed gawk diffutils gzip file sqlite3 tzdata gh; do
  [ "$(dpkg-query -W -f '${db:Status-Status}' "$p" 2> /dev/null)" = installed ] || packages+=("$p")
done
if [ ${#packages[@]} != 0 ]; then
  # The GNU set conflicts with the essential uutils set: one call swaps them, so the machine always has one of the two.
  case " ${packages[*]} " in
    *' coreutils-from-gnu '*) packages+=(coreutils-from-uutils- --allow-remove-essential) ;;
  esac
  apt update -qq
  apt install -y -qq "${packages[@]}"
fi

# node 24 and npm, from NodeSource.
case $(ver node --version) in
  24.*) ;;
  *) curl -fsSL https://deb.nodesource.com/setup_24.x | $SUDO bash - && apt install -y -qq nodejs ;;
esac

# python 3.14 with pip, from the deadsnakes PPA. Its python refuses pip outside a virtual environment, so pip and ruff
# live in one, /opt/conveyor-py, owned by the box's user, and python3, pip and ruff are links to it ahead of the
# system's in PATH: the system's own tools name /usr/bin/python3 and keep it.
if ! command -v python3.14 > /dev/null || ! python3.14 -c 'import ensurepip, venv' 2> /dev/null; then
  $SUDO add-apt-repository -y ppa:deadsnakes/ppa
  apt update -qq
  apt install -y -qq python3.14 python3.14-venv
fi
V=/opt/conveyor-py
if [ ! -x "$V/bin/pip" ]; then
  $SUDO mkdir -p "$V" && $SUDO chown "$(id -u):$(id -g)" "$V"
  python3.14 -m venv --clear "$V"
fi
# ruff 0.17.6, in the environment: the link below points there, so a ruff 0.17.6 elsewhere on the PATH does not do.
[ "$(ver "$V/bin/ruff" --version)" = 0.17.6 ] || "$V/bin/pip" install -q ruff==0.17.6
for t in python3 pip ruff; do
  [ "$(readlink "/usr/local/bin/$t")" = "$V/bin/$t" ] || $SUDO ln -sf "$V/bin/$t" "/usr/local/bin/$t"
done

# The tool shellcheck at 0.11.0, from its GitHub release (the one in the distribution is older).
if [ "$(ver shellcheck --version)" != 0.11.0 ]; then
  arch=$(uname -m)
  case $arch in
    x86_64) sha=8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198 ;;
    aarch64) sha=12b331c1d2db6b9eb13cfca64306b1b157a86eb69db83023e261eaa7e7c14588 ;;
    *) echo "ShellCheck: unsupported Linux architecture: $arch" >&2; exit 1 ;;
  esac
  # The Linux box needs coreutils before checkout, when portable.sh is unavailable.
  checker=$(type -P sha256sum) || { echo 'ShellCheck: install coreutils for sha256sum' >&2; exit 1; }
  d=$(mktemp -d)
  trap 'rm -rf "$d"' EXIT
  archive=$d/shellcheck.tar.xz
  curl -fsSL --proto '=https' --proto-redir '=https' \
    "https://github.com/koalaman/shellcheck/releases/download/v0.11.0/shellcheck-v0.11.0.linux.$arch.tar.xz" > "$archive"
  printf '%s  %s\n' "$sha" "$archive" | "$checker" -c
  tar -xJf "$archive" -C "$d"
  $SUDO install -m 755 "$d/shellcheck-v0.11.0/shellcheck" /usr/local/bin/shellcheck
fi

# git's name and address for the tests that commit, kept when the box has them.
git config --global user.name > /dev/null || git config --global user.name 'Conveyor Test'
git config --global user.email > /dev/null || git config --global user.email 'conveyor-test@example.com'

# The Board's virtualenv, which the Python Board tests use: made in a checkout of the project by the code of
# `conveyor.sh setup` (boardvenv_sync(), conveyor/lib/installboard.sh) from .claude/scripts/requirements.txt, the one
# list of its packages. It installs nothing when the virtualenv fits the list. Its exit is that of its last line: no
# `set -e`, which the engine's files are not written for.
venv='export CONVEYOR_MAIN=$PWD
HERE=$PWD/conveyor
. "$HERE/lib/portable.sh" && . "$HERE/lib/paths.sh" && . "$HERE/lib/installboard.sh" && boardvenv_sync "$BOARD_REQ"'
if [ -f package-lock.json ]; then
  bash -c "$venv"
  # The npm dependencies from the lock file, when node_modules does not hold them.
  bash .conveyor/deps-fresh.sh || npm ci --no-audit --no-fund
else
  # A box, before the checkout is there. Conveyor makes the checkout in the folder wt here (hostcheckout(),
  # conveyor/lib/suitehost.sh), so a Git hook of that checkout alone makes the virtualenv as the commit is checked out.
  # A hook that fails makes `git checkout` fail, and Conveyor then starts no test. The pack's worktree.setup makes the
  # npm dependencies. Not the virtualenv: Conveyor reads that command from the build machine's own pack, which can be
  # older than the commit under test.
  box=$(pwd -P)
  mkdir -p "$box/board-hook"
  printf '#!/usr/bin/env bash\n%s\n' "$venv" > "$box/board-hook/post-checkout"
  chmod +x "$box/board-hook/post-checkout"
  git config --file "$box/board-hook/gitconfig" core.hooksPath "$box/board-hook"
  git config --global "includeIf.gitdir:$box/wt/.git.path" "$box/board-hook/gitconfig"
fi
