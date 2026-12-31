#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""A `claude` that answers `plugin list --json` as Claude Code 2.1.358 does, for the tests of claudeplugin.py: a test
copies this file into a folder on PATH as `claude`. records.json has the install records ({"id", "projectPath",
"errors"}, with no projectPath for one of the user): the one in CLAUDE_CONFIG_DIR, that account's own, else the one
beside this file. Also beside it: calls, a line for each call with its folder and arguments. Any other command, such as
one that starts a session, is refused. A plugin of --plugin-dir is on for that call, as <its name>@inline.

`enabled` is what the settings of the folder and of the flags say of the id, on the record of another project too. The
settings of a main checkout hold for its worktrees."""
import argparse
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(sys.argv[0]))


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f).get("enabledPlugins", {})
    except (FileNotFoundError, json.JSONDecodeError):
        return {}  # Claude Code passes over a settings file that does not read


def settings(flags):
    git = subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], capture_output=True, text=True,
                         check=True).stdout.strip()
    on = {}
    if "local" in flags.setting_sources.split(","):
        for folder in (os.path.dirname(git), os.getcwd()):
            on.update(load(os.path.join(folder, ".claude", "settings.local.json")))
    if flags.settings:
        on.update(json.loads(flags.settings).get("enabledPlugins", {}) if flags.settings.startswith("{") else load(flags.settings))
    return on


def main(args):
    with open(os.path.join(HERE, "calls"), "a", encoding="utf-8") as f:
        f.write(json.dumps([os.getcwd(), args]) + "\n")
    parser = argparse.ArgumentParser()
    parser.add_argument("--setting-sources", default="user,project,local")
    parser.add_argument("--settings", default="")  # the last one is used
    parser.add_argument("--plugin-dir", action="append", default=[])
    flags, rest = parser.parse_known_args(args)
    if rest != ["plugin", "list", "--json"]:
        print(f"fake claude: unexpected {args}", file=sys.stderr)
        return 9
    own = os.path.join(os.environ.get("CLAUDE_CONFIG_DIR", ""), "records.json")
    with open(own if os.path.exists(own) else os.path.join(HERE, "records.json"), encoding="utf-8") as f:
        records = json.load(f)
    for folder in flags.plugin_dir:
        with open(os.path.join(folder, ".claude-plugin", "plugin.json"), encoding="utf-8") as f:
            records.append({"id": json.load(f)["name"] + "@inline"})
    on = settings(flags)
    print(json.dumps([{**r, "enabled": on.get(r["id"], "projectPath" not in r)} for r in records]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
