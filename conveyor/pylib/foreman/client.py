# SPDX-License-Identifier: Apache-2.0
"""Private Foreman client roots. Only engine drivers can verify a native policy."""
import os
import re
import shlex
import stat
import subprocess
import tempfile
from pathlib import Path

from . import common

API_KEYS = ("GEMINI_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "OPENROUTER_API_KEY")
_SESSION = ("DBUS_SESSION_BUS_ADDRESS", "XDG_RUNTIME_DIR", "SECURITYSESSIONID",
            "__CF_USER_TEXT_ENCODING", "GNOME_KEYRING_CONTROL")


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


def _directories(cli):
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


def _auth(source, folder):
    target = Path(folder, "auth.json")
    saved = target.parent.parent / ".foreman-auth.json"
    if not source.is_absolute():
        raise ValueError(f"expected an absolute credential path at {source}")
    # A regular auth.json belongs to a private CLI login.
    if target.is_symlink():
        if target.readlink() != saved:
            raise ValueError(f"unexpected credential link at {target}")
    elif target.exists():
        return
    try:
        data = source.read_bytes()
    except FileNotFoundError:
        if target.is_symlink():
            target.unlink()
            saved.unlink(missing_ok=True)
        return
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        copy = Path(tmp, "auth.json")
        copy.write_bytes(data)
        copy.chmod(0o400)
        copy.replace(saved)
    if not target.is_symlink():
        target.symlink_to(saved)


def profile(cli):
    env = _directories(cli)
    env.update((key, os.environ[key]) for key in (*API_KEYS, *_SESSION) if key in os.environ)
    if cli == "codex":
        root = common._env("CODEX_HOME", os.path.join(common._home(), ".codex"))
        _auth(Path(root, "auth.json"), env["CODEX_HOME"])
        if env.get("OPENAI_API_KEY") and not Path(env["CODEX_HOME"], "auth.json").exists():
            env["CODEX_API_KEY"] = env["OPENAI_API_KEY"]
    elif cli == "opencode":
        root = common._env("XDG_DATA_HOME", os.path.join(common._home(), ".local/share"))
        _auth(Path(root, "opencode/auth.json"), _private(env["XDG_DATA_HOME"], "opencode"))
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


def _login_spec(cli, binary):
    bindir = _outside_checkout(os.path.dirname(binary))
    binary = _outside_checkout(binary)
    env = _directories(cli)
    env["PATH"] += os.pathsep + bindir
    argv = [binary]
    if cli == "opencode":
        argv.extend(["--standalone", "auth", "login"])
    elif cli != "antigravity":
        argv.append("login")
    return argv, env


def run_login(cli, binary):
    argv, env = _login_spec(cli, binary)
    env.update((key, os.environ[key]) for key in _SESSION if key in os.environ)
    if cli == "antigravity":
        from . import antigravity

        antigravity._isolated(env)
    with tempfile.TemporaryDirectory(dir=scratch_root(), prefix="foreman.") as cwd:
        return subprocess.run(argv, cwd=cwd, env=env, umask=0o077, check=False).returncode


def login(cli, binary):
    argv, env = _login_spec(cli, binary)
    template = shlex.quote(scratch_root() + "/foreman.XXXXXXXX")
    cmd = ["/usr/bin/env", "-i", *(f"{k}={v}" for k, v in env.items()), *argv]
    command = (f'(umask 077 && dir=$(/usr/bin/mktemp -d {template}) && '
               'trap \'/bin/rmdir "$dir"\' EXIT && cd "$dir" && ' + shlex.join(cmd) + ')')
    if cli == "antigravity":
        return (command + "\nSign in interactively in agy. Or set modelProvider to gemini in "
                f"{env['HOME']}/.gemini/antigravity-cli/settings.json and set GEMINI_API_KEY.")
    return command
