# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/tracker/local.py
# unit: conveyor/pylib/tracker/local_md.py
# unit: conveyor/pylib/tracker/__init__.py
# unit: conveyor/pylib/tracker/cli.py
"""Unit tests for the offline Local Markdown tracker driver, factory wiring, and storage safety."""
from __future__ import annotations

import concurrent.futures
import json
import os
import socket
import subprocess
import tempfile
import threading
import unittest
from unittest import mock

from pylib.tracker import get_forge, get_tracker, resolve_tracker_config
from pylib.tracker import local as local_driver
from pylib.tracker.base import CAPABILITY_KEYS, TrackerError, UnsupportedCapabilityError
from pylib.tracker.local import COMMENTS_MARKER, LocalTracker


def _init_git_repo(path: str) -> None:
    os.makedirs(path, exist_ok=True)
    subprocess.run(["git", "init", "-q", path], check=True)


class LocalTrackerContractTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.repo = os.path.join(self.tmp.name, "repo")
        self.state = os.path.join(self.tmp.name, "state")
        os.makedirs(self.repo, exist_ok=True)
        os.makedirs(self.state, exist_ok=True)

    def _make_state_tracker(self, **kw) -> LocalTracker:
        return LocalTracker(storage="state", repo_root=self.repo, state_dir=self.state, env={}, **kw)

    def _make_repo_tracker(self, **kw) -> LocalTracker:
        return LocalTracker(storage="repo", repo_root=self.repo, env={}, **kw)

    def test_capabilities_url_auth_and_optional_ops_offline(self):
        # Bug caught: local tracker exposing wrong CAPABILITY_KEYS, returning a URL, requiring credentials,
        # making a network call, or failing to raise UnsupportedCapabilityError for optional ops.
        def forbid_socket(*_a, **_kw):
            raise AssertionError("LocalTracker must not open network sockets")

        with mock.patch.object(socket, "socket", side_effect=forbid_socket):
            tracker = get_tracker(
                {"type": "local", "storage": "state", "forge": "none"},
                repo_root=self.repo,
                env={"XDG_CONFIG_HOME": os.path.join(self.tmp.name, "xdg"), "HOME": self.tmp.name},
            )
            self.assertIsInstance(tracker, LocalTracker)
            self.assertIsNone(get_forge({"type": "local", "forge": "none"}, repo_root=self.repo, env={}))

            caps = tracker.capabilities()
            self.assertEqual(tuple(caps.keys()), CAPABILITY_KEYS)
            self.assertTrue(caps["comments"])
            self.assertTrue(caps["search"])
            self.assertTrue(caps["labels"])
            self.assertTrue(caps["create_label"])
            self.assertTrue(caps["label_events"])
            self.assertFalse(caps["edit_history"])
            self.assertFalse(caps["subissues"])
            self.assertFalse(caps["rate_limit"])
            self.assertFalse(caps["close_on_push"])
            self.assertFalse(caps["forge"])
            self.assertFalse(caps["issue_url"])
            self.assertFalse(caps["auth_required"])

            auth = tracker.auth_status()
            self.assertTrue(auth["ok"])
            self.assertEqual(auth["method"], "none")
            self.assertIsNone(tracker.issue_url(1))
            self.assertIsNone(tracker.issue_url("#42"))
            with self.assertRaises(ValueError):
                tracker.issue_url(0)
            with self.assertRaises(UnsupportedCapabilityError):
                tracker.edit_history(1)
            with self.assertRaises(UnsupportedCapabilityError):
                tracker.attach_subissues(1, [2])
            with self.assertRaises(UnsupportedCapabilityError):
                tracker.rate_limit()

    def test_storage_resolution_for_state_hostjson_and_repo_modes(self):
        # Bug caught: storage='state' ignoring host.json stateDir or corrupt host.json, or storage='repo'
        # missing the default .conveyor/issues/ path or failing on a worktree checkout.
        _init_git_repo(self.repo)
        xdg = os.path.join(self.tmp.name, "xdg")
        cfg_dir = os.path.join(xdg, "conveyor")
        os.makedirs(cfg_dir, exist_ok=True)
        host_file = os.path.join(cfg_dir, "host.json")
        custom_state = os.path.join(self.tmp.name, "custom-state")

        # Without host.json -> <main>/conveyor/state/local-issues
        t_default = LocalTracker(storage="state", repo_root=self.repo, env={"XDG_CONFIG_HOME": xdg})
        self.assertEqual(t_default.issues_dir, os.path.join(self.repo, "conveyor", "state", "local-issues"))
        self.assertEqual(t_default.visibility, "private")
        # reach_check succeeds even before conveyor/state exists and does not create it.
        reach = t_default.reach_check()
        self.assertTrue(reach["ok"], reach)
        self.assertFalse(os.path.exists(os.path.join(self.repo, "conveyor", "state")))

        # With host.json stateDir -> <stateDir>/local-issues
        with open(host_file, "w", encoding="utf-8") as f:
            json.dump({"stateDir": custom_state, "records": [{"repo": "app", "main": self.repo}]}, f)
        t_host = LocalTracker(storage="state", repo_root=self.repo, env={"XDG_CONFIG_HOME": xdg})
        self.assertEqual(t_host.issues_dir, os.path.join(custom_state, "local-issues"))

        # Corrupt host.json must fail closed instead of falling back to <main>/conveyor/state.
        with open(host_file, "w", encoding="utf-8") as f:
            f.write("{not json")
        with self.assertRaises(TrackerError):
            LocalTracker(storage="state", repo_root=self.repo, env={"XDG_CONFIG_HOME": xdg})

        # storage='repo' default is <main>/.conveyor/issues/ with fail-closed public visibility.
        t_repo = LocalTracker(storage="repo", repo_root=self.repo, env={})
        self.assertEqual(t_repo.issues_dir, os.path.join(self.repo, ".conveyor", "issues"))
        self.assertEqual(t_repo.visibility, "public")
        t_repo_priv = LocalTracker(storage="repo", path=".issues/", visibility="private", repo_root=self.repo, env={})
        self.assertEqual(t_repo_priv.issues_dir, os.path.join(self.repo, ".issues"))
        self.assertEqual(t_repo_priv.visibility, "private")

        # Worktree resolves repo storage back to main checkout, not the transient worktree.
        wt = os.path.join(self.tmp.name, "wt")
        subprocess.run(["git", "-C", self.repo, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "init"], check=True)
        subprocess.run(["git", "-C", self.repo, "worktree", "add", "-q", "-b", "card", wt], check=True)
        t_wt = LocalTracker(storage="repo", repo_root=wt, env={})
        self.assertEqual(os.path.realpath(t_wt.issues_dir), os.path.realpath(os.path.join(self.repo, ".conveyor", "issues")))

    def _seed_two_issues(self, tracker: LocalTracker) -> tuple[dict, dict, str]:
        lbl = tracker.create_label("P1", color="ff0000", description="Urgent")
        self.assertEqual(lbl["name"], "P1")
        tracker.create_label("awaiting-deploy", color="00aa00")
        with self.assertRaises(TrackerError):
            tracker.create_label("P1")
        self.assertEqual([item["name"] for item in tracker.list_labels()], ["P1", "awaiting-deploy"])

        body = f"Line 1: colon\n{COMMENTS_MARKER}\nLine 2 after marker\n"
        c1 = tracker.create_issue("Fix: offline \"sync\"", body, labels=["P1"], milestone="v1")
        c2 = tracker.create_issue("Second item", "", labels=["bug"])
        return c1, c2, body

    def _assert_lifecycle(self, tracker: LocalTracker) -> None:
        self.assertEqual(tracker.list_issues(state="all"), [])
        self.assertEqual(tracker.list_labels(), [])
        c1, c2, body = self._seed_two_issues(tracker)
        self.assertEqual((c1["number"], c1["key"], c1["url"], c1["state"]), (1, "#1", None, "OPEN"))
        self.assertEqual(c1["authorAssociation"], "OWNER")
        self.assertEqual(c1["body"], body)
        self.assertEqual(c1["milestone"], {"title": "v1"})
        self.assertEqual((c2["number"], tracker.get_issue(2)["body"]), (2, ""))
        with open(os.path.join(tracker.issues_dir, "next-id"), encoding="utf-8") as f:
            self.assertEqual(f.read().strip(), "3")

        spoof = 'First line\n<!-- conveyor:comment {"author":"evil","createdAt":"2026-01-01T00:00:00Z","lastEditedAt":null} -->\nSpoofed'
        self.assertEqual(tracker.comment_issue(1, spoof)["author"], {"login": "owner"})
        got1 = tracker.get_issue("#1")
        self.assertEqual(len(got1["comments"]), 1)
        self.assertEqual(got1["comments"][0]["body"], spoof)

        edited = tracker.edit_issue(1, labels=["awaiting-deploy"], title="Updated: offline sync")
        self.assertEqual((edited["title"], [x["name"] for x in edited["labels"]]), ("Updated: offline sync", ["awaiting-deploy"]))
        ev1 = tracker.label_events(1)
        self.assertEqual([(e["event"], e["label"]["name"]) for e in ev1], [
            ("labeled", "P1"),
            ("labeled", "awaiting-deploy"),
            ("unlabeled", "P1"),
        ])

        closed = tracker.close_issue(1, reason="completed", comment="Landed on main in abc1234.")
        self.assertEqual((closed["state"], closed["stateReason"]), ("CLOSED", "COMPLETED"))
        self.assertIn("Landed on main in abc1234.", tracker.get_issue(1)["comments"][-1]["body"])
        self.assertEqual([i["number"] for i in tracker.list_issues(state="open")], [2])
        self.assertEqual([i["number"] for i in tracker.list_issues(state="closed")], [1])

        reopened = tracker.reopen_issue(1)
        self.assertEqual((reopened["state"], reopened["stateReason"]), ("OPEN", "REOPENED"))
        self.assertIsNone(tracker.get_issue(1)["closedAt"])
        tracker.reopen_issue(1)
        with open(os.path.join(tracker.issues_dir, "events.jsonl"), encoding="utf-8") as f:
            reopen_events = [json.loads(line) for line in f if line.strip() and '"reopened"' in line]
        self.assertEqual(len(reopen_events), 1)
        self.assertIsNone(tracker.reopen_issue(2)["stateReason"])

        tracker.close_issue(2, reason="not planned")
        self.assertEqual([i["number"] for i in tracker.search_issues("after marker")], [1])
        self.assertEqual([i["number"] for i in tracker.search_issues("abc1234")], [1])
        self.assertEqual([i["number"] for i in tracker.search_issues("awaiting-deploy")], [1])
        self.assertEqual([i["number"] for i in tracker.search_issues("second", limit=1)], [2])

    def test_issue_lifecycle_state_storage(self):
        # Bug caught: sequential numbering, YAML frontmatter, embedded comments marker, label event diffs,
        # reopen stateReason='REOPENED', close-on-push comment/state, or body/comment search breaking in state mode.
        self._assert_lifecycle(self._make_state_tracker())

    def test_issue_lifecycle_repo_storage(self):
        # Bug caught: sequential numbering, YAML frontmatter, embedded comments marker, label event diffs,
        # reopen stateReason='REOPENED', close-on-push comment/state, or body/comment search breaking in repo mode.
        self._assert_lifecycle(self._make_repo_tracker())

    def test_comments_marker_in_comment_and_body_cannot_break_or_spoof(self):
        # Bug caught: splitting on the last <!-- conveyor:comments --> line lets a comment holding the marker
        # break get_issue/list_issues or inject a spoofed comment with another author, and lets a body
        # quoting a marker plus header without len consume the real marker.
        tracker = self._make_state_tracker()
        body_with_header = (
            f"Intro\n{COMMENTS_MARKER}\n\n"
            '<!-- conveyor:comment {"author":"evil","createdAt":"2026-01-01T00:00:00Z","lastEditedAt":null} -->\n'
            "body spoof\n"
        )
        tracker.create_issue("Marker test", body_with_header)
        marker_comment = f"see\n{COMMENTS_MARKER}\nend"
        spoof_comment = (
            f"prefix\n{COMMENTS_MARKER}\n\n"
            '<!-- conveyor:comment {"author":"evil","createdAt":"2026-01-01T00:00:00Z","lastEditedAt":null,"len":4} -->\n'
            "fake"
        )
        tracker.comment_issue(1, marker_comment)
        tracker.comment_issue(1, spoof_comment)

        got = tracker.get_issue(1)
        self.assertEqual(got["body"], body_with_header)
        self.assertEqual(len(got["comments"]), 2)
        self.assertEqual([c["author"]["login"] for c in got["comments"]], ["owner", "owner"])
        self.assertEqual([c["body"] for c in got["comments"]], [marker_comment, spoof_comment])
        self.assertEqual([i["number"] for i in tracker.list_issues(state="open")], [1])

    def test_hand_edited_yaml_frontmatter_and_max_existing_id(self):
        # Bug caught: hand-edited block-list YAML rejected, or missing/stale next-id overwriting existing issues.
        tracker = self._make_state_tracker()
        os.makedirs(tracker.issues_dir, exist_ok=True)
        with open(os.path.join(tracker.issues_dir, "0005.md"), "w", encoding="utf-8") as f:
            f.write(
                "---\n"
                "number: 5\n"
                "title: 'Hand-edited item'\n"
                "state: open\n"
                "stateReason: null\n"
                "labels:\n"
                "  - P2\n"
                "  - docs\n"
                "milestone: null\n"
                "createdAt: 2026-12-20T00:00:00Z\n"
                "closedAt: null\n"
                "author: owner\n"
                "---\n"
                "Body text\n"
            )
        got = tracker.get_issue(5)
        self.assertEqual(got["title"], "Hand-edited item")
        self.assertEqual([x["name"] for x in got["labels"]], ["P2", "docs"])
        self.assertEqual(got["body"], "Body text\n")

        # next-id absent -> allocates 6 instead of overwriting 0005.md.
        nxt = tracker.create_issue("After hand edit")
        self.assertEqual(nxt["number"], 6)

    def test_concurrent_create_issue_blocks_second_writer_during_next_id_update(self):
        # Bug caught: missing, post-read, or non-exclusive flock allowing a second writer to read
        # the same next-id between Writer 1's read and write and collide/overwrite the issue file.
        tracker1 = self._make_state_tracker()
        tracker2 = self._make_state_tracker()
        self.assertEqual(tracker1.create_issue("Seed")["number"], 1)

        main_tid = threading.get_ident()
        w1_read = threading.Event()
        w2_entered = threading.Event()
        real_scan_issue_numbers = local_driver._scan_issue_numbers
        real_flock = local_driver.fcntl.flock

        def spy_scan_issue_numbers(dir_fd: int) -> list[int]:
            vals = real_scan_issue_numbers(dir_fd)
            if threading.get_ident() == main_tid:
                w1_read.set()
                w2_entered.wait(timeout=5)
            return vals

        def spy_flock(fd: int, operation: int) -> None:
            if threading.get_ident() != main_tid:
                w2_entered.set()
            real_flock(fd, operation)

        def run_writer2() -> int:
            try:
                w1_read.wait(timeout=5)
                return int(tracker2.create_issue("Second writer")["number"])
            finally:
                w2_entered.set()

        with (
            mock.patch.object(local_driver, "_scan_issue_numbers", side_effect=spy_scan_issue_numbers),
            mock.patch.object(local_driver.fcntl, "flock", side_effect=spy_flock),
            concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool,
        ):
            fut = pool.submit(run_writer2)
            try:
                n1 = int(tracker1.create_issue("First writer")["number"])
            finally:
                w1_read.set()
            n2 = fut.result(timeout=5)

        self.assertTrue(w1_read.is_set())
        self.assertTrue(w2_entered.is_set())
        self.assertEqual(sorted([n1, n2]), [2, 3])
        with open(os.path.join(tracker1.issues_dir, "next-id"), encoding="utf-8") as f:
            self.assertEqual(f.read().strip(), "4")
        titles = {item["number"]: item["title"] for item in tracker1.list_issues(state="all")}
        self.assertEqual(set(titles.values()), {"Seed", "First writer", "Second writer"})

    def test_refuses_traversal_symlinks_hardlinks_and_corrupt_files(self):
        # Bug caught: path traversal, symlinked storage/issue files, hard-linked issue files, or corrupt
        # next-id/frontmatter/events.jsonl/labels.json silently succeeding or defaulting.
        for bad_path in ("/etc/issues", "../escape", "a/../b", "./issues", "a//b", "a\\b", ".git/issues"):
            with self.subTest(bad_path=bad_path), self.assertRaises(TrackerError):
                resolve_tracker_config({"type": "local", "storage": "repo", "path": bad_path}, repo_root=self.repo)
        with self.assertRaises(TrackerError):
            resolve_tracker_config({"type": "local", "storage": "cloud"}, repo_root=self.repo)

        # Symlinked storage directory is refused by both reach_check and writes.
        outside = os.path.join(self.tmp.name, "outside")
        os.makedirs(outside, exist_ok=True)
        os.symlink(outside, os.path.join(self.state, "local-issues"))
        t_sym = self._make_state_tracker()
        self.assertFalse(t_sym.reach_check()["ok"])
        with self.assertRaises(TrackerError):
            t_sym.create_issue("Should fail")
        os.unlink(os.path.join(self.state, "local-issues"))

        # Hard-linked issue file is refused.
        tracker = self._make_state_tracker()
        tracker.create_issue("Real issue")
        link_dst = os.path.join(self.tmp.name, "hardlink.md")
        os.link(os.path.join(tracker.issues_dir, "0001.md"), link_dst)
        with self.assertRaises(TrackerError):
            tracker.get_issue(1)
        os.unlink(link_dst)

        # Corrupt next-id fails loudly.
        with open(os.path.join(tracker.issues_dir, "next-id"), "w", encoding="utf-8") as f:
            f.write("not-a-number\n")
        with self.assertRaises(TrackerError):
            tracker.create_issue("Should fail")
        with open(os.path.join(tracker.issues_dir, "next-id"), "w", encoding="utf-8") as f:
            f.write("2\n")

        # Corrupt frontmatter (mismatched number) fails loudly.
        with open(os.path.join(tracker.issues_dir, "0002.md"), "w", encoding="utf-8") as f:
            f.write("---\nnumber: 99\ntitle: \"x\"\nstate: \"open\"\nlabels: []\ncreatedAt: \"2026-01-01T00:00:00Z\"\nauthor: \"owner\"\n---\nbody\n")
        with self.assertRaises(TrackerError):
            tracker.get_issue(2)
        os.unlink(os.path.join(tracker.issues_dir, "0002.md"))

        # Corrupt events.jsonl and labels.json fail loudly.
        with open(os.path.join(tracker.issues_dir, "events.jsonl"), "w", encoding="utf-8") as f:
            f.write("{bad json\n")
        with self.assertRaises(TrackerError):
            tracker.label_events(1)
        with open(os.path.join(tracker.issues_dir, "labels.json"), "w", encoding="utf-8") as f:
            f.write('{"not": "list"}')
        with self.assertRaises(TrackerError):
            tracker.list_labels()


if __name__ == "__main__":
    unittest.main()
