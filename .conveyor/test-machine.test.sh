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
