# SPDX-License-Identifier: Apache-2.0
"""The control record's account actions in Python (part 2 of the port of lib/control.sh's control()): account and
review-account, the Claude account (the host file's accounts) a card's builder and a Claude reviewer run on, or none,
the host's default login. A name is taken when acctdir() (lib/paths.sh) finds its folder in the host file, the file
the caller names as the key host (HOST, lib/paths.sh; pylib/control/__init__.py).

The routes and accounts a session runs on, as lib/control.sh and lib/paths.sh work them out, each from what its caller
gives (the questions of pylib/control/__init__.py): route() is proxyroute()'s (with proxyrole(), claudeproxy() and
codexproxyset()), role() is proxyrole()'s and cliproxy() that helper's, routekey() is routekey()'s and keyfile()'s,
codexroute() is the route codexargs() gives a Codex session, and folder() is acctdir()'s, which acctenv() names. A key
is read here only from where routekey() reads it first (the env of Claude Code's settings file, then the key file): the
environment Conveyor started in (envof, conveyor.sh) is the shell's alone, so routekey() names the variable for the
shell to read there.
"""
import json
import os
import re
import stat

from .core import Refused, bad, dump, guard, load
from .jq import Fails, alt, dot, same, text

NAME = re.compile("[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
VAR = re.compile("[A-Za-z_][A-Za-z0-9_]*")
KEYCLIS = ("antigravity", "opencode")  # the CLIs whose fallback route can be an API key of their own (cliproxy())
CODEX_RESERVED = frozenset(("default", "review"))


def _expand_dir(d, home):
    """Expand ~/ and relative account folder paths under home."""
    return d if d.startswith("/") else home + d[1:] if d.startswith("~/") else f"{home}/{d}"


def _is_inside(path, root):
    """True when canonical path equals root or lies below root."""
    r = root.rstrip("/") or "/"
    return path == r if r == "/" else path == r or path.startswith(r + "/")


def codex_protected(host="", data="", st=""):
    """Canonical protected directories that no Codex credential home may reside inside."""
    out = []
    for p in (os.path.dirname(host) if host else "", data, st):
        if p:
            out.append(os.path.realpath(p))
    return tuple(out)


def codex_check_path(path, protected=()):
    """Reject a symlinked or protected Codex credential home path; raises Fails."""
    check = path.rstrip("/") or "/"
    if os.path.islink(check):
        raise Fails(f"Codex credential home {path} must not be a symlink")
    real = os.path.realpath(check)
    for root in protected:
        if _is_inside(real, root):
            raise Fails(f"Codex credential home {path} must not be inside {root}")
    return real


def codex_validate(doc, home="", protected=()):
    """Validate host.json codexAccounts[] and return [(name, expanded_home)]. Raises Fails on invalid entries."""
    if not isinstance(doc, dict):
        raise Fails("host file must be a JSON object")
    items = doc.get("codexAccounts")
    if items is None:
        return []
    if not isinstance(items, list):
        raise Fails("codexAccounts must be a JSON array")
    seen = set()
    out = []
    for i, x in enumerate(items):
        if not isinstance(x, dict):
            raise Fails(f"codexAccounts[{i}] must be a JSON object")
        name = x.get("name")
        if not isinstance(name, str) or not NAME.fullmatch(name):
            raise Fails(f"codexAccounts[{i}] has invalid account name {name!r}")
        low = name.lower()
        if low in CODEX_RESERVED:
            raise Fails(f"codexAccounts[{i}] uses reserved name '{name}'")
        if low in seen:
            raise Fails(f"codexAccounts[{i}] duplicates account name '{name}' (case-insensitive)")
        seen.add(low)
        raw = x.get("home")
        if not isinstance(raw, str) or not raw:
            raise Fails(f"codexAccounts[{i}] ({name}) must have a non-empty home string")
        path = _expand_dir(raw, home) if (home or raw.startswith("/")) else raw
        if os.path.isabs(path):
            codex_check_path(path, protected)
            path = path.rstrip("/") or "/"
        out.append((name, path))
    return out


def codex_home(host, name, home, data="", st=""):
    """Validate codexAccounts[] in host and return the expanded home for exact account name, or None if absent.
    Raises Fails when host or codexAccounts[] is invalid."""
    if not isinstance(name, str) or not NAME.fullmatch(name):
        raise Fails(f"invalid Codex account name {name!r}")
    if name.lower() in CODEX_RESERVED:
        raise Fails(f"reserved Codex account name '{name}'")
    doc = readjson(host)
    entries = codex_validate(doc, home, codex_protected(host, data, st))
    for n, p in entries:
        if n == name:
            return p
    return None


def codex_auth_home(host, home, data="", st=""):
    """Return validated opt-in dedicated default Codex credential home (codexAuthHome), or None if unset."""
    try:
        doc = readjson(host)
    except Fails:
        return None
    if not isinstance(doc, dict):
        return None
    raw = doc.get("codexAuthHome")
    if raw is None or raw == "":
        return None
    if not isinstance(raw, str):
        raise Fails("codexAuthHome must be a string path")
    path = _expand_dir(raw, home) if (home or raw.startswith("/")) else raw
    if os.path.isabs(path):
        codex_check_path(path, codex_protected(host, data, st))
        path = path.rstrip("/") or "/"
    return path


def readjson(path):
    """The JSON value of the file at path, read as core.load() reads one (a number kept with its text); Fails when
    it is not there or is not one."""
    try:
        with open(path, encoding="utf-8") as f:
            return load(f.read())
    except (OSError, ValueError, Refused) as e:
        raise Fails(f"{path} does not read: {e}") from e


def folder(host, name, home, key="accounts"):
    """acctdir() (lib/paths.sh): the folder of the account name in the host file at host: the configDir of the first
    object of its accounts with that name whose configDir is a non-empty string (one with an empty
    or no configDir is passed over), under home when it starts with ~/ or is relative. For codexAccounts, validates
    the codexAccounts[] inventory and returns the entry's home field. None when there is none, when
    the file does not read as one JSON value, or when jq's read of it fails first (neither a list, an object nor null)."""
    if key == "codexAccounts":
        try:
            return codex_home(host, name, home)
        except Fails:
            return None
    try:
        a = alt(dot(readjson(host), key), [])
        if not isinstance(a, (list, dict)):
            return None
        for x in a.values() if isinstance(a, dict) else a:
            d = x.get("configDir") if isinstance(x, dict) and same(x.get("name"), name) else None
            if isinstance(d, str) and d:
                return _expand_dir(d, home)
    except Fails:
        return None
    return None


def _claude_pool(c):
    order = c.get("accountOrder")
    pool = order.get("claude") if isinstance(order, dict) else None
    return pool if isinstance(pool, list) else None


def account(c, a, args, o):
    """account [<name>] and review-account [<name>]: the builder's and the Claude reviewer's account, a name the host
    file lists (folder()); with no name, none. When accountOrder.claude is set, review-account must be in it (or
    'default' when null is in it), and account cannot diverge from accountOrder.claude[0]."""
    if len(args) > 1:
        bad(a, args)
    pool = _claude_pool(c)
    if a == "account" and pool is not None:
        raise Refused("conveyor: accountOrder.claude is set; change it with conveyor.sh control account-order claude ... (or --clear); nothing changed", 2)
    if a == "review-account" and pool is not None:
        if not args:
            c["reviewAccount"] = None
            return
        v = args[0]
        if v == "default" and None in pool:
            c["reviewAccount"] = "default"
            return
        if v not in pool:
            raise Refused(f"conveyor: {v} is not in accountOrder.claude; nothing changed", 2)
        c["reviewAccount"] = v
        return
    if args and not (NAME.fullmatch(args[0]) and o.get("host") and folder(o["host"], args[0], "") is not None):
        raise Refused(f"conveyor: {args[0]} is not one of the accounts the host file {o.get('host', '')} lists; nothing changed", 2)
    c["account" if a == "account" else "reviewAccount"] = args[0] if args else None


def account_order(c, a, args, o):
    """account-order <claude|codex> <default|name>... | --clear: set or clear the ordered subscription pool for cli.
    For claude, sync legacy account to pool[0] and reject if an existing reviewAccount is outside the new pool."""
    if len(args) < 2 or args[0] not in ("claude", "codex"):
        bad(a, args)
    cli, rest = args[0], args[1:]
    order = dict(c["accountOrder"]) if isinstance(c.get("accountOrder"), dict) else {}
    if rest == ["--clear"]:
        order.pop(cli, None)
        c["accountOrder"] = order or None
        if cli == "claude" and c.get("reviewAccount") == "default":
            c["reviewAccount"] = None
        return
    if "--clear" in rest:
        bad(a, args)
    pool = []
    seen = set()
    key = "accounts" if cli == "claude" else "codexAccounts"
    for item in rest:
        val = None if item == "default" else item
        if val is not None:
            if cli == "codex":
                if not NAME.fullmatch(val) or val.lower() in CODEX_RESERVED:
                    raise Refused(f"conveyor: {item} is not a valid Codex account name; nothing changed", 2)
                try:
                    found = codex_home(o["host"], val, o.get("home", ""), o.get("data", ""), o.get("st", "")) if o.get("host") else None
                except Fails as exc:
                    raise Refused(f"conveyor: {exc}; nothing changed", 2) from exc
                if found is None:
                    raise Refused(f"conveyor: {item} is not one of the {key} the host file {o.get('host', '')} lists; nothing changed", 2)
            elif not (NAME.fullmatch(val) and o.get("host") and folder(o["host"], val, "", key) is not None):
                raise Refused(f"conveyor: {item} is not one of the {key} the host file {o.get('host', '')} lists; nothing changed", 2)
        if val in seen:
            raise Refused(f"conveyor: duplicate account '{item}' in account-order {cli}; nothing changed", 2)
        seen.add(val)
        pool.append(val)
    if cli == "claude":
        ra = c.get("reviewAccount")
        if ra is not None and not (ra in pool or (ra == "default" and None in pool)):
            raise Refused(f"conveyor: reviewAccount '{ra}' is not in the new accountOrder.claude; change or clear review-account first; nothing changed", 2)
        c["account"] = pool[0]
    order[cli] = pool
    c["accountOrder"] = order


POLICY_KEYS = frozenset(("account", "accountOrder", "reviewAccount", "guard", "guard5h", "codexGuard", "codexGuard5h"))


def _pool_cli_args(cli, pool):
    if pool is None:
        return [cli, "--clear"]
    if not isinstance(pool, list) or not pool:
        raise Refused(f"conveyor: invalid accountOrder.{cli}; nothing changed", 2)
    out = [cli]
    for item in pool:
        if item is None:
            out.append("default")
        elif isinstance(item, str) and NAME.fullmatch(item) and item != "default":
            out.append(item)
        else:
            raise Refused(f"conveyor: invalid accountOrder.{cli} entry; nothing changed", 2)
    return out


def account_policy(c, a, args, o):
    """account-policy <json>: atomic compare-and-swap batch update for Rules account policy.
    Refuses stale expected values with exit 3 and zero partial write."""
    if len(args) != 1:
        bad(a, args)
    try:
        payload = json.loads(args[0])
    except ValueError as exc:
        raise Refused("conveyor: account-policy expects a valid JSON object; nothing changed", 2) from exc
    if not isinstance(payload, dict) or set(payload) != {"expected", "set"}:
        raise Refused("conveyor: account-policy expects only expected and set objects; nothing changed", 2)
    exp, updates = payload["expected"], payload["set"]
    if not isinstance(exp, dict) or not isinstance(updates, dict) or not updates:
        raise Refused("conveyor: account-policy requires object expected and non-empty object set; nothing changed", 2)
    if not (set(exp) <= POLICY_KEYS) or not (set(updates) <= POLICY_KEYS):
        raise Refused("conveyor: account-policy contains unsupported keys; nothing changed", 2)
    for k, want in exp.items():
        if not same(c.get(k), want):
            raise Refused(f"conveyor: account-policy is stale ({k} changed); nothing changed", 3)

    if "accountOrder" in updates:
        if "reviewAccount" in updates:
            c["reviewAccount"] = None
        ao = updates["accountOrder"]
        if ao is None:
            account_order(c, "account-order", ["claude", "--clear"], o)
            account_order(c, "account-order", ["codex", "--clear"], o)
        elif isinstance(ao, dict) and set(ao) <= {"claude", "codex"}:
            for cli in ("claude", "codex"):
                if cli in ao:
                    account_order(c, "account-order", _pool_cli_args(cli, ao[cli]), o)
                else:
                    account_order(c, "account-order", [cli, "--clear"], o)
        else:
            raise Refused("conveyor: invalid accountOrder in account-policy; nothing changed", 2)
    if "reviewAccount" in updates:
        ra = updates["reviewAccount"]
        if ra is not None and (not isinstance(ra, str) or not NAME.fullmatch(ra)):
            raise Refused("conveyor: invalid reviewAccount in account-policy; nothing changed", 2)
        account(c, "review-account", [] if ra is None else [ra], o)
    if "account" in updates:
        ac = updates["account"]
        if ac is not None and (not isinstance(ac, str) or not NAME.fullmatch(ac)):
            raise Refused("conveyor: invalid account in account-policy; nothing changed", 2)
        pool = _claude_pool(c)
        if pool is not None:
            if ac != pool[0]:
                raise Refused("conveyor: account must match accountOrder.claude[0]; nothing changed", 2)
        else:
            account(c, "account", [] if ac is None else [ac], o)
    for gk, ga in (("guard", "guard"), ("guard5h", "guard-5h"), ("codexGuard", "codex-guard"), ("codexGuard5h", "codex-guard-5h")):
        if gk in updates:
            gv = updates[gk]
            if gv is not None and not (type(gv) is int and 1 <= gv <= 100):
                raise Refused(f"conveyor: invalid {gk} in account-policy; nothing changed", 2)
            guard(c, ga, ["off"] if gv is None else [str(gv)], o)


def strfield(text, k):
    """jq -r '.<k> | strings' of the JSON text, as $(...) keeps it (its last newlines cut); "" when it fails."""
    try:
        v = dot(json.loads(text), k)
    except (ValueError, Fails):
        return ""
    return v.rstrip("\n") if isinstance(v, str) else ""


def cliproxy(host, cli):
    """The fallback route of cli (antigravity or opencode), as JSON text; "" with none: the host file's proxy, which
    comes before the CLI's own API key (keys/<cli>.key beside that file). Fails when the host file does not read or
    its proxy, or the proxy's roles, is not an object."""
    h = alt(dot(readjson(host), cli + "Proxy"), None) if os.path.isfile(host) else None
    key = os.path.join(os.path.dirname(host), "keys", cli + ".key")
    if h is None:
        return dump({"kind": "api", "keyFile": key}) if os.path.isfile(key) else ""
    if not isinstance(h, dict):
        raise Fails(f"{cli}Proxy in {host} is not an object")
    if not isinstance(alt(h.get("roles"), {}), dict):
        raise Fails(f"the roles of {cli}Proxy in {host} are not an object")
    if same(h.get("kind"), "subscription"):
        return ""
    return dump({**h, "keyFile": key} if same(h.get("kind"), "api") and h.get("keyFile") is None else h)


def proxy(host, pack, cli):
    """claudeproxy() (cli claude), codexproxyset() (codex) or cliproxy() (antigravity, opencode): the proxy set for
    cli, as JSON text; "" with none. pack is the pack's models.claudeProxy as packget gives it ("": none). Fails where
    cliproxy() does."""
    if cli in KEYCLIS:
        return cliproxy(host, cli)
    try:
        h = dot(readjson(host), "claudeProxy" if cli == "claude" else "codexProxy")
    except Fails:
        h = None
    if cli != "claude":
        return dump(h) if isinstance(h, dict) and not same(h.get("kind"), "subscription") else ""
    p = dump(h) if isinstance(h, dict) else pack
    return "" if p == "null" or '"kind":"subscription"' in p else p


def role(p, r, cli):
    """proxyrole()'s route of cli's proxy p (JSON text) for the role r: subscription, fallback or proxy; "" when its
    roles do not read. A role that p does not name is proxy, but fallback for antigravity and opencode."""
    try:
        v = dot(alt(dot(json.loads(p), "roles"), {}), r)
    except (ValueError, Fails):
        return ""
    if v is None and cli in KEYCLIS:
        return "fallback"
    return v if v in ("subscription", "fallback") else "proxy"


def route(host, pack, cli, r, now):
    """proxyroute() of cli for the role r (PROXY_ROLE), now being PROXY_NOW: proxy, subscription, or "" when no
    proxy is set for cli. Fails where cliproxy() does."""
    p = proxy(host, pack, cli)
    w = role(p, r, cli) if p else ""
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
