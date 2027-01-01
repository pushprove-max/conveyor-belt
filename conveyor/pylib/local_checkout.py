# SPDX-License-Identifier: Apache-2.0
"""Canonical local-checkout resolution for local and remote-SSH host.json setups.

Stdlib-only so both conveyor/pylib/foreman/* and .claude/scripts/* can import it directly,
and conveyor/lib/hostlocal.sh delegates to it. When host_cfg targets a remote SSH build host
(matching .claude/scripts/hostfile.sh semantics), records[].main is never passed to local
os.lstat, os.path.exists, os.path.realpath, cd, or git -C.
"""
import errno
import ipaddress
import json
import os
import platform
import re
import shlex
import stat
import subprocess
import sys
import urllib.parse

from . import nofollow

HOST_NAME_RE = re.compile(r"[A-Za-z0-9._-]+")
SSH_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._@-]*")
GIT_SEG_RE = re.compile(r"[a-z0-9._-]+")
GIT_HOST_RE = re.compile(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*")
GIT_SCHEMES = {"https": 443, "http": 80, "ssh": 22, "git": 9418, "git+ssh": 22}
SCP_RE = re.compile(r"(?:[A-Za-z0-9._-]+@)?([A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\]):(.+)")
LANE_KEYS = ("research", "fast")
GIT_TIMEOUT = 10
REGISTRY_MAX = 65536
PACK_MAX = 1024 * 1024
IDENTITY_RE = re.compile(r"[a-z0-9.:\[\]-]+(?:/[a-z0-9._-]+){2,}")
# Engines of other versions share this folder. Those that saved owner/name alone read remote-checkouts.json.
CACHE_NAME = "remote-identities.json"
CACHE_MAX = 65536


def cache_dir():
    data = os.environ.get("XDG_DATA_HOME") or ""
    if not data:
        home = os.environ.get("HOME", "")
        data = os.path.join(home, ".local", "share") if home else ""
    return os.path.join(data, "conveyor") if data else ""


def cache_key(target, repo, main):
    return json.dumps([target, repo, main], separators=(",", ":"))


def read_identity_cache_at(dir_fd):
    try:
        raw = nofollow.read_regular_file(dir_fd, CACHE_NAME, CACHE_MAX, label=CACHE_NAME)
    except FileNotFoundError:
        return {}
    data = json.loads(raw.decode("utf-8"))
    if not isinstance(data, dict) or not all(
        isinstance(k, str) and isinstance(v, str) and IDENTITY_RE.fullmatch(v) for k, v in data.items()
    ):
        raise ValueError(f"{CACHE_NAME}: expected an object mapping keys to host/owner/name identities")
    return data


def cached_identity(target, repo, main):
    """Read the persisted parse_git_remote() identity for (target, repo, main), or None."""
    cdir = cache_dir()
    if not cdir or not target or not repo or not main:
        return None
    try:
        dir_fd = os.open(cdir, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    except FileNotFoundError:
        return None
    except OSError as e:
        print(f"foreman: could not open {cdir}: {e}", file=sys.stderr)
        return None
    try:
        data = read_identity_cache_at(dir_fd)
    except (OSError, UnicodeDecodeError, ValueError) as e:
        print(f"foreman: could not read {os.path.join(cdir, CACHE_NAME)}: {e}", file=sys.stderr)
        return None
    finally:
        os.close(dir_fd)
    saved = data.get(cache_key(target, repo, main))
    if saved is None:
        return None
    host, _, path = saved.partition("/")
    owner, _, name = path.rpartition("/")
    return host, owner, name


def this_host():
    """Short hostname of this machine, matching .claude/scripts/hostfile.sh."""
    short = platform.node().split(".", 1)[0]
    cleaned = re.sub(r"[^A-Za-z0-9._-]", "-", short)
    return cleaned or "localhost"


def is_remote_host(host_cfg):
    """True when host_cfg targets a remote SSH build host, matching .claude/scripts/hostfile.sh."""
    if not isinstance(host_cfg, dict):
        return False
    local = host_cfg.get("local")
    if isinstance(local, bool):
        return not local
    return host_cfg.get("ssh") is not None and host_cfg.get("host") != this_host()


def ssh_target(host_cfg):
    """Validated ssh target string when host_cfg is remote, else empty string."""
    if not isinstance(host_cfg, dict) or not is_remote_host(host_cfg):
        return ""
    raw = host_cfg["ssh"] if "ssh" in host_cfg else host_cfg.get("target")
    return raw if isinstance(raw, str) and SSH_RE.fullmatch(raw) else ""


def _is_host_path(val):
    return isinstance(val, str) and val.startswith("/") and not _has_control(val)


def _valid_record(rec):
    return (
        isinstance(rec, dict)
        and isinstance(rec.get("repo"), str)
        and HOST_NAME_RE.fullmatch(rec["repo"]) is not None
        and _is_host_path(rec.get("main"))
    )


def records_from_host(host_cfg, checkout=None):
    """Return record dicts from host_cfg, matching .claude/scripts/hostfile.sh validation and defaults."""
    if not isinstance(host_cfg, dict):
        raise TypeError("conveyor/host.json is not a JSON object")
    recs = host_cfg.get("records")
    if recs is not None:
        if not isinstance(recs, list) or not recs or not all(_valid_record(r) for r in recs):
            raise ValueError(
                "conveyor/host.json records are not understood: each needs a repo name and the path of its main checkout"
            )
        return list(recs)
    main = host_cfg.get("main") if _is_host_path(host_cfg.get("main")) else checkout
    if _is_host_path(main):
        return [{"repo": "project", "main": main}]
    return []


def load_host_config(path):
    """Read and validate a host.json file as a dict with valid records (if present)."""
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
    records_from_host(cfg)
    return cfg


def _has_control(path):
    return any(ord(c) < 32 or ord(c) == 127 for c in path)


def _expand_tilde(path):
    if isinstance(path, str) and path.startswith("~/"):
        return os.path.join(os.path.expanduser("~"), path[2:])
    return path


def _clean_abs_dir(path):
    if not isinstance(path, str) or not path or not os.path.isabs(path) or _has_control(path):
        return None
    clean = path.rstrip("/") or "/"
    if ".." in clean.split("/"):
        return None
    return clean


def _norm_git_host(raw_host, port=None, default_port=None):
    if not isinstance(raw_host, str) or not raw_host:
        return None
    low = raw_host.strip("[]").lower()
    try:
        ip = ipaddress.ip_address(low)
        host = f"[{ip.compressed}]" if ip.version == 6 else ip.compressed
    except ValueError:
        if not GIT_HOST_RE.fullmatch(low):
            return None
        host = low
    if port is None or port == default_port:
        return host
    return f"{host}:{port}"


def _parse_git_path(raw_path):
    path = raw_path.strip("/")
    if not path or "\\" in path or "?" in path or "#" in path:
        return None
    parts = [p.lower() for p in path.removesuffix(".git").split("/")]
    if len(parts) < 2:
        return None
    if any(not p or p in (".", "..") or not GIT_SEG_RE.fullmatch(p) for p in parts):
        return None
    return "/".join(parts[:-1]), parts[-1]


def parse_git_remote(url):
    """Strict allowlist parser for a git remote URL into (host[:port], owner_path, name) lowercase, or None."""
    if not isinstance(url, str):
        return None
    raw = url.strip()
    if not raw or any(ord(c) <= 32 or ord(c) >= 127 for c in raw) or raw.startswith(("/", ".", "~")):
        return None
    if "://" in raw:
        parsed = urllib.parse.urlsplit(raw)
        scheme = parsed.scheme.lower()
        if scheme not in GIT_SCHEMES or parsed.query or parsed.fragment or "\\" in raw:
            return None
        try:
            port = parsed.port
        except ValueError:
            return None
        host = _norm_git_host(parsed.hostname, port=port, default_port=GIT_SCHEMES[scheme])
        pair = _parse_git_path(parsed.path)
    else:
        match = SCP_RE.fullmatch(raw)
        if not match:
            return None
        host = _norm_git_host(match.group(1), port=None, default_port=22)
        pair = _parse_git_path(match.group(2))
    return (host, pair[0], pair[1]) if host is not None and pair is not None else None


def is_local_dir_remote(url, base_dir):
    """True when a git remote URL points to an existing local directory (path or file:// URL)."""
    if not url:
        return False
    if url.startswith("file://"):
        path = url[len("file://") :]
        if path.startswith("localhost/"):
            path = path[len("localhost") :]
        if not path:
            return False
    elif "://" in url or (":" in url and "/" not in url.split(":", 1)[0]):
        return False
    else:
        path = url
    if not os.path.isabs(path):
        path = os.path.join(base_dir, path)
    return os.path.isdir(path)


def _run(argv):
    try:
        r = subprocess.run(
            argv,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=GIT_TIMEOUT,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout.decode("utf-8", "surrogateescape").strip() if r.returncode == 0 else None


def exclude(checkout, pattern):
    """Add the line pattern once to git's exclude file of checkout's repository, by excludeadd() (lib/control.sh)."""
    code = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    r = subprocess.run(["bash", "-c", 'HERE=$1; . "$1/lib/control.sh" && excludeadd "$2" "$3"', "_", code, checkout, pattern],
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, check=False)
    if r.returncode:
        said = r.stderr.strip().splitlines()
        raise OSError(errno.EIO, said[-1] if said else "the line could not be added", checkout)


def _read_regular(folder, rel_dir, name, max_bytes):
    try:
        with nofollow.directory(folder, rel_dir) as dir_fd:
            return nofollow.read_regular_file(dir_fd, name, max_bytes, label=name)
    except (OSError, ValueError):
        return None


def _has_regular_pack(real):
    try:
        with nofollow.directory(real, ".conveyor") as dir_fd:
            fd = nofollow.open_regular(dir_fd, "project.json", label="project.json")
            os.close(fd)
        return True
    except (OSError, ValueError):
        return False


def _git_common_dir(path):
    return _run(["git", "-C", path, "rev-parse", "--path-format=absolute", "--git-common-dir"])


def _check_owned_dir(path):
    clean = _clean_abs_dir(path)
    if clean is None:
        return None
    try:
        st = os.lstat(clean)
    except OSError:
        return None
    me = os.getuid()
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != me:
        return None
    real = os.path.realpath(clean)
    try:
        rst = os.lstat(real)
    except OSError:
        return None
    if not stat.S_ISDIR(rst.st_mode) or rst.st_uid != me:
        return None
    return real


def owned_main_checkout(path):
    """Realpath iff path is an existing, non-symlink, uid-owned main git checkout with .conveyor/project.json."""
    real = _check_owned_dir(path)
    if real is None:
        return None
    try:
        gst = os.lstat(os.path.join(real, ".git"))
    except OSError:
        return None
    if not stat.S_ISDIR(gst.st_mode) or not _has_regular_pack(real):
        return None
    cdir = _git_common_dir(real)
    if not cdir or os.path.realpath(cdir) != os.path.realpath(os.path.join(real, ".git")):
        return None
    return real


def owned_worktree_main(path):
    """Verified owned main checkout resolved from a non-symlink, uid-owned local directory or linked worktree."""
    real = _check_owned_dir(path)
    if real is None:
        return None
    cdir = _git_common_dir(real)
    if not cdir or not cdir.endswith("/.git"):
        return None
    return owned_main_checkout(cdir[:-5])


def checkout_remote(path):
    """Canonical (host[:port], owner_path, name) for the remote named by path's .conveyor/project.json, or None."""
    raw = _read_regular(path, ".conveyor", "project.json", PACK_MAX)
    if raw is None:
        return None
    try:
        pack = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        return None
    if not isinstance(pack, dict):
        return None
    remote = pack.get("remote")
    if not (isinstance(remote, str) and remote and not remote.startswith("-") and not _has_control(remote)):
        remote = "origin"
    url = _run(["git", "-C", path, "remote", "get-url", "--", remote])
    return parse_git_remote(url) if url is not None else None


def remote_url_command(main):
    """The shell command that prints, on the build host, the address of the remote that main's pack names.

    A Mac's SSH shell has no Homebrew folder on its PATH. A pack that jq cannot read fails the command: with origin in
    its place, a fork's address would pass for the project's."""
    return (
        f'cd {shlex.quote(main)} || exit 1; PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"; r=; '
        "if [ -e .conveyor/project.json ]; then "
        "r=$(jq -r '.remote // \"origin\" | strings' .conveyor/project.json) || exit 1; fi; "
        'git remote get-url -- "${r:-origin}"'
    )


def remote_urls_command(mains):
    """The shell command that prints a line `<index>\\t<address>` for each (index, main) whose remote_url_command()
    works."""
    reads = [f"u=$({remote_url_command(main)}) && printf '%s\\t%s\\n' {int(index)} \"$u\"" for index, main in mains]
    return f"sh -c {shlex.quote('; '.join([*reads, ':']))}"


def expected_remote(primary_main, target):
    """Read remote checkout's canonical git remote identity over SSH, or None."""
    if not (isinstance(target, str) and SSH_RE.fullmatch(target)):
        return None
    if _clean_abs_dir(primary_main) is None:
        return None
    cmd = remote_url_command(primary_main)
    url = _run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "--", target, cmd])
    return parse_git_remote(url) if url is not None else None


def _find_record(records, repo):
    if not isinstance(repo, str) or not repo or not isinstance(records, (list, tuple)):
        return None
    for rec in records:
        if isinstance(rec, dict) and rec.get("repo") == repo:
            return rec
    return None


def find_record(host_cfg, *, main=None, repo=None):
    """Return the host_cfg record matching repo (when given) else local main (never probing remote records[].main)."""
    recs = host_cfg.get("records") if isinstance(host_cfg, dict) and isinstance(host_cfg.get("records"), list) else []
    if repo:
        return _find_record(recs, repo)
    if not isinstance(main, str) or not main:
        return None
    remote = is_remote_host(host_cfg)
    for rec in recs:
        if not isinstance(rec, dict):
            continue
        m = rec.get("main")
        if not (isinstance(m, str) and m and "\0" not in m + main):
            continue
        if m == main:
            return rec
        if not remote and m.startswith("/") and os.path.exists(m) and os.path.exists(main) and os.path.samefile(m, main):
            return rec
    return None


def find_checkout_record(host_cfg, main):
    """find_record() of the checkout main. In remote-SSH mode also of a clone here at another path, by its git remote as
    local_checkout() matches one: the record whose saved identity it is, else the only one with its repository's name,
    when local_checkout() finds that repository for it (None with clones here of two repositories of that name). None
    for a host file with no records: it names no project."""
    rec = find_record(host_cfg, main=main)
    if rec is not None or not is_remote_host(host_cfg) or not host_cfg.get("records"):
        return rec
    real = owned_main_checkout(main)
    remote = checkout_remote(real) if real else None
    if remote is None:
        return None
    named, recs = [], records_from_host(host_cfg)
    for rec in recs:
        want = cached_identity(ssh_target(host_cfg), rec["repo"], rec["main"])
        if want == remote:
            return rec
        if want is None and remote[2] == rec["repo"].lower():
            named.append(rec)
    if len(named) != 1:
        return None
    found = local_checkout(named[0]["repo"], recs, host_cfg, fallback_main=real)
    return named[0] if found and checkout_remote(found) == remote else None


def lane_worktree_mains(rec):
    """Owned main checkouts resolved from rec's configured lane worktrees (in LANE_KEYS order)."""
    lanes = rec.get("lanes") if isinstance(rec, dict) else None
    if not isinstance(lanes, dict):
        return []
    out = []
    for key in LANE_KEYS:
        cfg = lanes.get(key)
        wt = cfg.get("worktree") if isinstance(cfg, dict) else None
        if isinstance(wt, str) and wt:
            main = owned_worktree_main(_expand_tilde(wt))
            if main is not None:
                out.append(main)
    return out


def _registry_candidates():
    base = os.environ.get("XDG_DATA_HOME") or os.path.join(os.path.expanduser("~"), ".local", "share")
    raw = _read_regular(os.path.join(base, "conveyor"), "", "foremen", REGISTRY_MAX)
    if raw is None:
        return []
    active, other = [], []
    for line in raw.decode("utf-8", "replace").splitlines():
        fd = line.strip()
        if not fd or _clean_abs_dir(fd) is None or not os.path.isdir(fd):
            continue
        sess = os.path.join(fd, "session")
        if os.path.isfile(sess) and os.path.getsize(sess) > 0:
            active.append(fd)
        else:
            other.append(fd)
    out = []
    for fd in (*active, *other):
        main = owned_worktree_main(fd)
        if main is not None:
            out.append(main)
    return out


def _ledger_candidate(rec):
    led = rec.get("ledger")
    if not isinstance(led, str) or not led:
        return None
    expanded = _expand_tilde(led)
    if not os.path.isabs(expanded) or _has_control(expanded):
        return None
    return owned_worktree_main(os.path.dirname(expanded))


def _fallback_candidates(fallback_main):
    clean = _clean_abs_dir(_expand_tilde(fallback_main)) if isinstance(fallback_main, str) else None
    if clean is None:
        return []
    out = [clean]
    parent = os.path.dirname(clean)
    if parent and os.path.isdir(parent):
        try:
            for name in sorted(os.listdir(parent)):
                path = os.path.join(parent, name)
                if os.path.isdir(path):
                    out.append(path)
        except OSError:
            pass
    return out


def _remote_candidates(rec, fallback_main):
    raw = lane_worktree_mains(rec) + _registry_candidates()
    led = _ledger_candidate(rec)
    if led is not None:
        raw.append(led)
    raw.extend(_fallback_candidates(fallback_main))
    seen, out = set(), []
    for path in raw:
        key = os.path.realpath(path) if os.path.exists(path) else path
        if key not in seen:
            seen.add(key)
            out.append(path)
    return out


def candidate_checkouts(rec, fallback_main=None):
    """Deduplicated local candidate checkout paths for rec (lane worktrees, registry, ledger, fallback siblings)."""
    return _remote_candidates(rec, fallback_main)


def _wanted_remote(rec, host_cfg, expected, verify_remote):
    if expected is not None:
        return expected
    if verify_remote:
        return expected_remote(rec.get("main"), ssh_target(host_cfg))
    return None


def _resolve_worktree(rec, host_cfg, worktree, expected, verify_remote):
    main_real = owned_worktree_main(_expand_tilde(worktree)) if isinstance(worktree, str) else None
    if main_real is None:
        return None
    if expected is not None or verify_remote:
        want = _wanted_remote(rec, host_cfg, expected, verify_remote)
        if want is None or checkout_remote(main_real) != want:
            return None
    return main_real


def _find_checkout_match(repo_low, candidates, want):
    matches = []
    for cand in candidates:
        real = owned_main_checkout(cand)
        if real is None:
            continue
        remote = checkout_remote(real)
        if remote is None:
            continue
        if want is not None:
            if remote == want:
                return real
            continue
        if remote[2] == repo_low:
            matches.append((real, remote))
    if want is not None or not matches:
        return None
    return matches[0][0] if len({r for _, r in matches}) == 1 else None


def _resolve_remote(repo, rec, host_cfg, fallback_main, worktree, expected, verify_remote):
    if worktree is not None:
        return _resolve_worktree(rec, host_cfg, worktree, expected, verify_remote)
    want = _wanted_remote(rec, host_cfg, expected, verify_remote)
    if verify_remote and want is None:
        return None
    if want is None:
        # The saved identity was read from the project itself, whose name can differ from its repository's.
        want = cached_identity(ssh_target(host_cfg), repo, rec.get("main"))
    return _find_checkout_match(repo.lower(), _remote_candidates(rec, fallback_main), want)


def local_checkout(repo, records, host_cfg, fallback_main=None, worktree=None, *, expected=None, verify_remote=False):
    """Resolve repo to its verified local main checkout path, or None.

    In local mode, returns owned_main_checkout(records[].main).
    In remote-SSH mode, never touches records[].main locally; resolves an explicit local lane worktree via
    git-common-dir (failing closed if invalid), or matches deduplicated local candidates (record lane worktrees,
    registered Foremen, record ledger dir, fallback_main, and siblings of fallback_main) by canonical git remote.
    """
    rec = _find_record(records, repo)
    if rec is None:
        return None
    if not is_remote_host(host_cfg):
        return owned_main_checkout(rec.get("main"))
    return _resolve_remote(repo, rec, host_cfg, fallback_main, worktree, expected, verify_remote)


def state_dir_for_main(main, host_cfg):
    """Return paths.sh's local state directory for main, or <main>/conveyor/state on remote/non-matching hosts."""
    default = os.path.join(main, "conveyor", "state")
    if is_remote_host(host_cfg):
        return default
    sd = host_cfg.get("stateDir")
    if not isinstance(sd, str) or not sd:
        return default
    owner = host_cfg.get("main")
    if owner is None:
        recs = host_cfg.get("records")
        if isinstance(recs, list) and recs and isinstance(recs[0], dict):
            owner = recs[0].get("main")
    if owner is None or owner == main:
        return sd
    if isinstance(owner, str) and owner and os.path.realpath(owner) == os.path.realpath(main):
        return sd
    return default
