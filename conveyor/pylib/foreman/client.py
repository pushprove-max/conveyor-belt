# SPDX-License-Identifier: Apache-2.0
"""Private Foreman client roots. Only engine drivers can verify a native policy."""
import os
import re
import shlex
import stat
import subprocess
from pathlib import Path

from . import common


def _outside_checkout(path):
    path = Path(path).resolve()
    for directory in (path, *path.parents):
        git = directory / ".git"
        if git.is_file() or (git / "HEAD").is_file():
            raise ValueError("keep the CLI and its working directory outside a checkout")
    return str(path)


def scratch_root():
    # The default profile and even an inherited TMPDIR can be inside the checkout.
    return _outside_checkout("/tmp")


def _private(parent, name):
    path = os.path.join(parent, name)
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    folder = os.open(parent, flags)
    try:
        try:
            os.mkdir(name, 0o700, dir_fd=folder)
        except FileExistsError:
            pass
        child = os.open(name, flags, dir_fd=folder)
        try:
            info = os.fstat(child)
        finally:
            os.close(child)
    except OSError as exc:
        raise ValueError(f"cannot open private directory {path}: {exc}") from exc
    finally:
        os.close(folder)
    if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) != 0o700:
        raise ValueError(f"expected a private directory (0700) at {path}")
    return path


def profile(cli):
    if cli not in common.CLIENTS or not common.FD:
        raise ValueError("unknown Foreman client or missing state folder")
    root = os.path.realpath(common.FD)
    home = _private(_private(root, "clients"), cli)
    env = {"HOME": home, "PATH": os.defpath}
    if cli == "codex":
        env["CODEX_HOME"] = _private(home, ".codex")
    elif cli == "opencode":
        for key in ("CONFIG", "DATA", "CACHE", "STATE"):
            env[f"XDG_{key}_HOME"] = _private(home, key.lower())
    return env


def command(path):
    bindir = _outside_checkout(os.path.dirname(path))
    _outside_checkout(path)
    return ["/usr/bin/env", f"PATH={os.defpath}{os.pathsep}{bindir}", path]


def probe(driver, cwd, env, *args):
    from .step import Pause

    try:
        return subprocess.run([*driver.command, *args], cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                              capture_output=True, timeout=10, check=True).stdout
    except (OSError, subprocess.SubprocessError) as exc:
        raise Pause(f"{driver.cli} cannot start. Sign in to the private profile with\n"
                    + login(driver.cli, driver.path)) from exc


def version_allowed(cli, output, min_version):
    version = output.removesuffix(b"\n")
    if not version or b"\n" in version or b"\r" in version:
        return False
    target = os.environ.get("CONVEYOR_FOREMAN_LIVE_CHECK")
    if target == f"{cli}:{os.fsdecode(version)}":
        return True
    match = re.search(rb"(\d+)\.(\d+)\.(\d+)", version)
    return match is not None and tuple(map(int, match.groups())) >= min_version


def login(cli, binary):
    bindir = _outside_checkout(os.path.dirname(binary))
    binary = _outside_checkout(binary)
    env = profile(cli)
    env["PATH"] += os.pathsep + bindir
    template = shlex.quote(scratch_root() + "/foreman.XXXXXXXX")
    cmd = ["/usr/bin/env", "-i", *(f"{k}={v}" for k, v in env.items()), binary]
    if cli == "opencode":
        cmd.extend(["--standalone", "auth", "login"])
    elif cli != "antigravity":
        cmd.append("login")
    command = (f'(umask 077 && dir=$(/usr/bin/mktemp -d {template}) && '
               'trap \'/bin/rmdir "$dir"\' EXIT && cd "$dir" && ' + shlex.join(cmd) + ')')
    if cli == "antigravity":
        return (command + "\nSign in interactively in agy. Or set modelProvider to gemini in "
                f"{env['HOME']}/.gemini/antigravity-cli/settings.json and set GEMINI_API_KEY.")
    return command
