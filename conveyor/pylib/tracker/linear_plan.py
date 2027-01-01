# SPDX-License-Identifier: Apache-2.0
"""The Linear calls of a plan's filing: the place its issues go to, the form a body is compared in, one label off."""
from __future__ import annotations

import re
from abc import abstractmethod
from collections.abc import Mapping
from typing import Any

from ..fences import Reader, Unparsed, blank
from .base import PLACE_CHANGED, TrackerBase, TrackerError
from .linear_config import _extract_conn

# The workspace, the team and its project in one read. The filters match as _require_team() and _resolve_project() do.
PLACE_QUERY = """query($team: TeamFilter!, $project: ProjectFilter!) {
  organization { id }
  teams(first: 10, filter: $team) {
    nodes { id key name projects(first: 10, filter: $project) { nodes { id name slugId } } }
  }
}"""
ISSUE_LABELS_QUERY = """query($id: String!) {
  organization { id }
  issue(id: $id) { id labels(first: 250) { nodes { id name } } }
}"""
REMOVE_LABEL_MUTATION = """mutation($id: String!, $labelId: String!) {
  issueRemoveLabel(id: $id, labelId: $labelId) { success }
}"""
_UUID = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", re.IGNORECASE)
_BULLET = re.compile(r"^(\x02?[ \t]*)[*+] ")


def _named(text: str, *fields: str) -> dict[str, Any]:
    """Return the filter of what has text as one of fields, or as its id (Linear refuses an id that is no UUID)."""
    each: list[dict[str, Any]] = [{field: {"eqIgnoreCase": text}} for field in fields]
    if _UUID.fullmatch(text):
        each.append({"id": {"eq": text}})
    return {"or": each}


def compared_body(body: str) -> str:
    """Return the form in which two bodies are compared, as Linear writes a body again in Markdown of its own.

    Linear adds blank lines and writes `*` for `-`, so neither counts, but each line of code does, a blank one too: a
    line of code has \\x01 before it, and an opening fence \\x02 (fences.py, the one reader of code fences). A body with
    a shape that reader refuses is given as it is: where its code is is not known, so each of its lines counts. White
    space at a line's end counts in code alone.
    """
    reader, out = Reader(False, "", True), []
    # The blank lines since the last line kept, as text of indented code, and whether that line is indented code.
    gap: list[str] = []
    code = False
    try:
        for no, line in enumerate(body.replace("\r", "").split("\n"), 1):
            reader.icode = False  # the reader sets it only on a line outside a fence
            read: list[str] = []
            reader.record(no, line, read)
            kept = "".join(read)
            if blank(kept):
                gap.append("\x01" + line.expandtabs(4)[4:])
                continue
            if reader.icode:
                out += [*(gap if code else ()), "\x01" + kept]
            else:
                out.append(kept if kept.startswith("\x01") else _BULLET.sub(r"\1- ", kept.rstrip(" \t")))
            gap, code = [], reader.icode
    except Unparsed:
        return body
    return "\n".join(out)


class LinearPlanCalls(TrackerBase):
    """The part of LinearTracker that a plan's filing uses. LinearTracker sets team and project, and has _graphql()."""

    team: str | None
    project: str | None
    # The ids of the workspace, the team and the project ("" for none, None when any will do) that all calls are bound
    # to (bound_tracker()). Each call compares the ids it reads for its own work, so the check takes no read.
    bound: tuple[str, str, str | None] | None = None

    def _check_bound(self, part: int, found: str) -> None:
        """Raise TrackerError when found is not the id that part of bound names."""
        if self.bound is not None and self.bound[part] not in (None, found):
            raise TrackerError(PLACE_CHANGED)

    @abstractmethod
    def _graphql(self, query: str, variables: Mapping[str, Any] | None = None) -> dict[str, Any]:
        """Return the data of a GraphQL answer, or raise TrackerError."""

    def _workspace(self, query: str, variables: Mapping[str, Any] | None = None) -> tuple[str, Mapping[str, Any]]:
        data = self._graphql(query, variables)
        org = data.get("organization")
        if not isinstance(org, Mapping) or not isinstance(org.get("id"), str) or not org["id"]:
            raise TrackerError("Linear did not name the workspace of the credentials")
        return org["id"], data

    def place(self) -> str:
        """Return `<workspace>/<team>#<project or nothing>` of a new issue, with one read, or raise TrackerError.

        Each is an id: a name can be given to another team or project, and the credentials alone choose the workspace.
        """
        if not self.team:
            raise TrackerError("Linear team is required; set tracker.team in .conveyor/project.json")
        workspace, data = self._workspace(PLACE_QUERY, {
            "team": _named(self.team, "key", "name"),
            "project": _named(self.project or "", "name", "slugId"),
        })
        teams = _extract_conn(data, "teams").get("nodes")
        if not teams:
            raise TrackerError(f"Linear team {self.team!r} not found")
        projects = _extract_conn(teams[0], "projects").get("nodes") if self.project else None
        if self.project and not projects:
            raise TrackerError(f"Linear project {self.project!r} not found in team {teams[0].get('key')!r}")
        return f"{workspace}/{teams[0]['id']}#{projects[0]['id'] if projects else ''}"

    def check_place(self) -> None:
        """Raise TrackerError unless the team and its project answer, with one read."""
        self.place()

    def stored_bodies(self, bodies: list[str]) -> list[str]:
        """Return each body in the form that a body read from Linear is compared in (compared_body())."""
        return [compared_body(body) for body in bodies]

    def remove_label(self, number: int | str, label: str) -> None:
        """Take one label off the issue of a full key (`ENG-12`): one read, for the ids, and one write."""
        workspace, answer = self._workspace(ISSUE_LABELS_QUERY, {"id": str(number)})
        self._check_bound(0, workspace)
        issue = _extract_conn(answer, "issue")
        for entry in _extract_conn(issue, "labels").get("nodes") or ():
            if entry["name"].strip().lower() != label.strip().lower():
                continue
            data = self._graphql(REMOVE_LABEL_MUTATION, {"id": issue["id"], "labelId": entry["id"]})
            if not _extract_conn(data, "issueRemoveLabel").get("success"):
                raise TrackerError("Linear issueRemoveLabel mutation did not succeed")
