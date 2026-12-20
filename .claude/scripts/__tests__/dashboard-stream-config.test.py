# SPDX-License-Identifier: Apache-2.0
"""dashboard_stream.config() stat-cache and ticker reload tests.

Moved from dashboard-stream-units.test.py to keep each test file under the 1000-line limit."""
import importlib.util
import json
import os
import tempfile
import threading
import time
import types
import unittest
from concurrent.futures import ThreadPoolExecutor
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("dashboard_stream", os.path.join(HERE, "..", "dashboard_stream.py"))
ds = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ds)


class ConfigStatCache(unittest.TestCase):
    @staticmethod
    def _write_json(path, data, atomic=False):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        text = json.dumps(data)
        if atomic:
            tmp = f"{path}.tmp"
            with open(tmp, "w", encoding="utf-8") as fp:
                fp.write(text)
            os.replace(tmp, path)
        else:
            with open(path, "w", encoding="utf-8") as fp:
                fp.write(text)

    @staticmethod
    def _cfg(host, main_path):
        return {"host": host, "ssh": f"u@{host}", "main": main_path, "records": [{"repo": "r1", "main": main_path}]}

    def test_config_stat_cache_hot_reload_and_list_isolation(self):
        # Bug it catches (#3649): dashboard_stream.config() spawned hostfile.sh on unchanged files, shared mutable
        # record lists across callers, or missed in-place edits, atomic replacement, or file deletion.
        with tempfile.TemporaryDirectory() as base:
            main = os.path.join(base, "main")
            xdg = os.path.join(base, "xdg")
            repo_cfg = os.path.join(main, "conveyor", "host.json")
            self._write_json(repo_cfg, self._cfg("s1", "/srv/s1"))
            real_run, spawns = ds.subprocess.run, [0]

            def spy_run(argv, *args, **kwargs):
                if len(argv) >= 2 and argv[1].endswith("/hostfile.sh"):
                    spawns[0] += 1
                return real_run(argv, *args, **kwargs)

            ds._CONFIG_CACHE.clear()
            with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": xdg, "HOME": base}), \
                    mock.patch.object(ds.subprocess, "run", side_effect=spy_run):
                cfg1, err1 = ds.config(main)
                self.assertIsNone(err1)
                self.assertEqual((cfg1[0], cfg1[2]), ("s1", [("r1", "/srv/s1")]))
                self.assertEqual(spawns[0], 1)

                cfg1[2].append(("mutated", "/bad"))
                cfg2, err2 = ds.config(main)
                self.assertIsNone(err2)
                self.assertEqual(spawns[0], 1, "unchanged host file re-spawned hostfile.sh")
                self.assertEqual(cfg2[2], [("r1", "/srv/s1")])

                self._write_json(repo_cfg, self._cfg("s2", "/srv/s2"))
                self.assertEqual(ds.config(main)[0][0], "s2")
                self._write_json(repo_cfg, self._cfg("s3", "/srv/s3"), atomic=True)
                self.assertEqual(ds.config(main)[0][0], "s3")
                self.assertEqual(spawns[0], 3)

                os.unlink(repo_cfg)
                self.assertIsNotNone(ds.config(main)[1])
                self.assertIsNotNone(ds.config(main)[1])
                self.assertEqual(spawns[0], 5, "missing-file error was cached")
                self._write_json(repo_cfg, self._cfg("s4", "/srv/s4"))
                self.assertEqual(ds.config(main)[0][0], "s4")
                self.assertEqual(spawns[0], 6)

    def test_config_xdg_override_and_env_changes(self):
        # Bug it catches (#3649): cached dashboard_stream.config() ignored newly created/removed XDG overrides or
        # XDG_CONFIG_HOME and HOME environment changes.
        with tempfile.TemporaryDirectory() as base:
            main = os.path.join(base, "main")
            xdg1, xdg2, home2 = os.path.join(base, "xdg1"), os.path.join(base, "xdg2"), os.path.join(base, "home2")
            repo_cfg = os.path.join(main, "conveyor", "host.json")
            xdg1_cfg = os.path.join(xdg1, "conveyor", "host.json")
            xdg2_cfg = os.path.join(xdg2, "conveyor", "host.json")
            home2_cfg = os.path.join(home2, ".config", "conveyor", "host.json")
            self._write_json(repo_cfg, self._cfg("repo-s", "/srv/r"))
            real_run, spawns = ds.subprocess.run, [0]

            def spy_run(argv, *args, **kwargs):
                if len(argv) >= 2 and argv[1].endswith("/hostfile.sh"):
                    spawns[0] += 1
                return real_run(argv, *args, **kwargs)

            ds._CONFIG_CACHE.clear()
            with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": xdg1, "HOME": base}), \
                    mock.patch.object(ds.subprocess, "run", side_effect=spy_run):
                self.assertEqual(ds.config(main)[0][0], "repo-s")
                self.assertEqual(spawns[0], 1)

                self._write_json(xdg1_cfg, self._cfg("sx1", "/srv/x1"))
                self.assertEqual(ds.config(main)[0][0], "sx1")
                self.assertEqual(ds.config(main)[0][0], "sx1")
                self.assertEqual(spawns[0], 2)

                os.unlink(xdg1_cfg)
                self.assertEqual(ds.config(main)[0][0], "repo-s")
                self.assertEqual(spawns[0], 3)

                self._write_json(xdg2_cfg, self._cfg("sx2", "/srv/x2"))
                with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": xdg2}):
                    self.assertEqual(ds.config(main)[0][0], "sx2")
                    self.assertEqual(spawns[0], 4)

                self._write_json(home2_cfg, self._cfg("sh2", "/srv/h2"))
                with mock.patch.dict(os.environ, {"HOME": home2}):
                    os.environ.pop("XDG_CONFIG_HOME", None)
                    self.assertEqual(ds.config(main)[0][0], "sh2")
                    self.assertEqual(spawns[0], 5)

    def test_config_concurrent_lookups_and_failed_read_recovery(self):
        # Bug it catches (#3649): concurrent config() lookups raced or stampeded hostfile.sh, or cached transient
        # subprocess timeouts and invalid host configs instead of retrying and recovering.
        with tempfile.TemporaryDirectory() as base:
            main, xdg = os.path.join(base, "main"), os.path.join(base, "xdg")
            repo_cfg = os.path.join(main, "conveyor", "host.json")
            self._write_json(repo_cfg, self._cfg("t1", "/srv/t1"))
            real_run, spawns = ds.subprocess.run, [0]

            def spy_run(argv, *args, **kwargs):
                if len(argv) >= 2 and argv[1].endswith("/hostfile.sh"):
                    spawns[0] += 1
                return real_run(argv, *args, **kwargs)

            ds._CONFIG_CACHE.clear()
            with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": xdg, "HOME": base}):
                with mock.patch.object(ds.subprocess, "run", side_effect=ds.subprocess.TimeoutExpired(["bash"], 30)):
                    c_err, why = ds.config(main)
                    self.assertIsNone(c_err)
                    self.assertIsNotNone(why)

                barrier = threading.Barrier(8)

                def worker(idx):
                    barrier.wait(5)
                    cfg, err = ds.config(main)
                    snap = (err, cfg[0], list(cfg[2]))
                    cfg[2].append((f"bad-{idx}", "/x"))
                    return snap

                with mock.patch.object(ds.subprocess, "run", side_effect=spy_run):
                    with ThreadPoolExecutor(max_workers=8) as pool:
                        seen = [f.result(timeout=5) for f in [pool.submit(worker, i) for i in range(8)]]
                    self.assertEqual(seen, [(None, "t1", [("r1", "/srv/t1")])] * 8)
                    self.assertEqual(spawns[0], 1, "concurrent cold config() spawned hostfile.sh more than once")

                    self._write_json(repo_cfg, {"host": "t-bad", "ssh": "u@t-bad"})
                    self.assertEqual(ds.config(main)[0], "t-bad")
                    self.assertIsNotNone(ds.config(main)[1])
                    self.assertEqual(spawns[0], 3, "invalid config error was cached")

                    self._write_json(repo_cfg, self._cfg("t1", "/srv/t1"))
                    self.assertEqual(ds.config(main)[0][0], "t1")
                    self.assertEqual(spawns[0], 4)

    def test_ticker_skips_hostfile_on_idle_ticks_and_shuts_down_on_host_change(self):
        # Bug it catches (#3649): Feed.ticker() spawned hostfile.sh on every 10s idle tick, or failed to call
        # changed() immediately when an XDG override was created or the host file was deleted.
        class _StopTicker(Exception):
            pass

        with tempfile.TemporaryDirectory() as base:
            main, out, xdg = os.path.join(base, "main"), os.path.join(base, "out"), os.path.join(base, "xdg")
            os.mkdir(out)
            repo_cfg = os.path.join(main, "conveyor", "host.json")
            xdg_cfg = os.path.join(xdg, "conveyor", "host.json")
            self._write_json(repo_cfg, self._cfg("t1", "/srv/t1"))
            real_run, spawns = ds.subprocess.run, [0]

            def spy_run(argv, *args, **kwargs):
                if len(argv) >= 2 and argv[1].endswith("/hostfile.sh"):
                    spawns[0] += 1
                return real_run(argv, *args, **kwargs)

            ds._CONFIG_CACHE.clear()
            with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": xdg, "HOME": base}), \
                    mock.patch.object(ds.subprocess, "run", side_effect=spy_run):
                cfg, err = ds.config(main)
                self.assertIsNone(err)
                f = ds.Feed(out, "/nonexistent/dashboard.sh", main, *cfg)
                ticks, changed_hosts = [0], []

                def fake_sleep(_sec):
                    ticks[0] += 1
                    if ticks[0] == 3:
                        self._write_json(xdg_cfg, self._cfg("t-next", "/srv/t2"))
                    elif ticks[0] > 3:
                        raise _StopTicker()

                def fake_changed(host):
                    changed_hosts.append(host)
                    raise _StopTicker()

                # Patch ds.time (not global time.sleep) so subprocess.Popen._wait's internal sleep is unaffected.
                fake_time = types.SimpleNamespace(sleep=fake_sleep, time=time.time, monotonic=time.monotonic)
                noop_time = types.SimpleNamespace(sleep=lambda _sec: None, time=time.time, monotonic=time.monotonic)

                with mock.patch.object(ds, "time", fake_time), \
                        mock.patch.object(f, "changed", side_effect=fake_changed), \
                        mock.patch.object(f, "write"), \
                        self.assertRaises(_StopTicker):
                    f.ticker()

                self.assertEqual(ticks[0], 3)
                self.assertEqual(spawns[0], 2, "two idle ticks should hit cache and only the changed tick should spawn hostfile.sh")
                self.assertEqual(changed_hosts, ["t-next"])

                # Deletion of all host files must also trigger changed(None) on the next tick.
                os.unlink(xdg_cfg)
                os.unlink(repo_cfg)
                changed_hosts.clear()
                with mock.patch.object(ds, "time", noop_time), \
                        mock.patch.object(f, "changed", side_effect=fake_changed), \
                        mock.patch.object(f, "write"), \
                        self.assertRaises(_StopTicker):
                    f.ticker()
                self.assertEqual(changed_hosts, [None])


if __name__ == "__main__":
    unittest.main()
