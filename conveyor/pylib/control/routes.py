# SPDX-License-Identifier: Apache-2.0
"""The control record's account actions in Python (part 2 of the port of lib/control.sh's control()): account and
review-account, the Claude account (the host file's accounts) a card's builder and a Claude reviewer run on, or none,
the host's default login. A name is taken when acctdir() (lib/paths.sh) finds its folder in the host file, the file
the caller names as the key host (HOST, lib/paths.sh; pylib/control/__init__.py).

The routes and accounts a session runs on, as lib/control.sh and lib/paths.sh work them out, each from what its caller
gives (the questions of pylib/control/__init__.py): route() is proxyroute()'s (with proxyrole(), claudeproxy() and
codexproxyset()), routekey() is routekey()'s and keyfile()'s, codexroute() is the route codexargs() gives a Codex
session, and folder() is acctdir()'s, which acctenv() names. A key is read here only from where routekey() reads it
first (the env of Claude Code's settings file, then the key file): the environment Conveyor started in (envof,
conveyor.sh) is the shell's alone, so routekey() names the variable for the shell to read there.
"""
import json
import os
import re
import stat

from .core import Refused, bad, dump, load
from .jq import Fails, alt, dot, same, text

NAME = re.compile("[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
VAR = re.compile("[A-Za-z_][A-Za-z0-9_]*")


def readjson(path):
    """The JSON value of the file at path, read as core.load() reads one (a number kept with its text); Fails when
    it is not there or is not one."""
    try:
        with open(path, encoding="utf-8") as f:
            return load(f.read())
    except (OSError, ValueError, Refused) as e:
        raise Fails(f"{path} does not read: {e}") from e


def folder(host, name, home):
    """acctdir() (lib/paths.sh): the folder of the account name in the host file at host: the configDir of the first
    object of its accounts with that name whose configDir is a non-empty string (one with an empty or no configDir
    is passed over), under home when it starts with ~/ or is relative. None when there is none, when the file does
    not read as one JSON value, or when jq's read of it fails first (accounts neither a list, an object nor null)."""
    try:
        a = alt(dot(readjson(host), "accounts"), [])
        if not isinstance(a, (list, dict)):
            return None
        for x in a.values() if isinstance(a, dict) else a:
            d = x.get("configDir") if isinstance(x, dict) and same(x.get("name"), name) else None
            if isinstance(d, str) and d:
                return d if d.startswith("/") else home + d[1:] if d.startswith("~/") else f"{home}/{d}"
    except Fails:
        return None
    return None


def account(c, a, args, o):
    """account [<name>] and review-account [<name>]: the builder's and the Claude reviewer's account, a name the host
    file lists (folder()); with no name, none."""
    if len(args) > 1:
        bad(a, args)
    if args and not (NAME.fullmatch(args[0]) and o.get("host") and folder(o["host"], args[0], "") is not None):
        raise Refused(f"conveyor: {args[0]} is not one of the accounts the host file {o.get('host', '')} lists; nothing changed", 2)
    c["account" if a == "account" else "reviewAccount"] = args[0] if args else None


def strfield(text, k):
    """jq -r '.<k> | strings' of the JSON text, as $(...) keeps it (its last newlines cut); "" when it fails."""
    try:
        v = dot(json.loads(text), k)
    except (ValueError, Fails):
        return ""
    return v.rstrip("\n") if isinstance(v, str) else ""


def proxy(host, pack, cli):
    """claudeproxy() (cli claude) or codexproxyset() (codex): the proxy set for cli, as JSON text; "" with none.
    pack is the pack's models.claudeProxy as packget gives it ("": none)."""
    try:
        h = dot(readjson(host), "claudeProxy" if cli == "claude" else "codexProxy")
    except Fails:
        h = None
    if cli != "claude":
        return dump(h) if isinstance(h, dict) and not same(h.get("kind"), "subscription") else ""
    p = dump(h) if isinstance(h, dict) else pack
    return "" if p == "null" or '"kind":"subscription"' in p else p


def role(p, r):
    """proxyrole()'s jq of the proxy p (JSON text) for the role r: subscription, fallback or proxy; "" when it fails."""
    try:
        v = dot(alt(dot(json.loads(p), "roles"), {}), r)
    except (ValueError, Fails):
        return ""
    return v if v in ("subscription", "fallback") else "proxy"


def route(host, pack, cli, r, now):
    """proxyroute() of cli for the role r (PROXY_ROLE), now being PROXY_NOW: proxy, subscription, or "" when no
    proxy is set for cli."""
    p = proxy(host, pack, cli)
    w = role(p, r) if p else ""
    if not w:
        return ""
    return "proxy" if w == "proxy" or (w == "fallback" and now) else "subscription"


def keyfile(path, f):
    """keyfile(): (the key, where it was found) from the key file f (at path: f under the caller's folder), its first
    line when it is a file of this user's that no one else may read or write; else ("", why not)."""
    try:
        st = os.stat(path)
    except OSError:
        st = None
    if st is None or not stat.S_ISREG(st.st_mode):
        return "", f"the key file {f} is not there"
    if st.st_uid != os.getuid():
        return "", f"the key file {f} is not yours"
    if st.st_mode & 0o077:
        return "", f"the key file {f} has mode {st.st_mode & 0o7777:o}, which lets others read or write it: run chmod 600 on it"
    try:
        with open(path, "rb") as fh:
            v = fh.readline().split(b"\n")[0].replace(b"\0", b"").decode("utf-8", "surrogateescape")
    except OSError:
        v = ""
    v = v.removesuffix("\r")
    return (v, f"the key file {f}") if v else ("", f"the key file {f} is empty")


def settingskey(path, k):
    """The non-empty string under k in the env of Claude Code's settings file at path, its last newlines cut, as
    routekey()'s jq -e gives it; None when it has none."""
    try:
        v = dot(dot(readjson(path), "env"), k)
    except Fails:
        return None
    return v.rstrip("\n") if isinstance(v, str) and v else None


def routekey(r, settings, service, cwd, mine=lambda p: p):
    """routekey() of the route r (JSON text): (the key, where it was found, the variable for the shell to read in the
    environment Conveyor started in). settings is CLAUDE_SETTINGS, service set when that environment is not read,
    cwd the caller's folder (a relative path is under it); mine checks each path read (daemon.mine()). With no key,
    KEY_FROM says why, as when that variable is not set there either."""
    k, f = strfield(r, "keyEnv"), strfield(r, "keyFile")
    k = k if VAR.fullmatch(k) else ""
    if k:
        v = settingskey(mine(os.path.join(cwd, settings)), k)
        if v is not None:
            return v, f"{k} in the env of {settings}", ""
    why = ""
    if f:
        v, why = keyfile(mine(os.path.join(cwd, f)), f)
        if v:
            return v, why, ""
    no = why or f"no {k or 'key variable'} in the env of {settings}" + ("" if f else ", and no key file named (keyFile)")
    return "", no, k if not service else ""


def codexroute(host, r, now):
    """codexargs()'s route of a Codex session for the role r: [its base URL, the variable its key goes in ("" for
    none of that shape), its kind as jq -r prints it, codexproxyset()'s JSON]; None when it runs on Codex's own login
    (not through the proxy, or with no base URL)."""
    if route(host, "", "codex", r, now) != "proxy":
        return None
    p = proxy(host, "", "codex")
    b, k = strfield(p, "baseUrl"), strfield(p, "keyEnv")
    if not b:
        return None
    return [b, k if VAR.fullmatch(k) else "", text(load(p).get("kind"), dump).rstrip("\n"), p]
