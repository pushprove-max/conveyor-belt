# SPDX-License-Identifier: Apache-2.0
"""Tracked images reach the native client only through a private copy."""
import json
import os
import subprocess
import sys
import unittest
from pathlib import Path
from unittest import mock

from pylib.foreman import antigravity, codex, common, files, step
from pylib.tests.foreman.common_fixture import Base


class Images(Base):
    def test_driver_images(self):
        """A full-size image must reach both CLIs intact, never as a truncated text read."""
        root = Path(common.CONVEYOR_MAIN)
        Path(common.FD).mkdir()
        os.environ["CODEX_HOME"] = self.t
        limit = 10485760
        images = {"a.png": b"\x89PNG\r\n\x1a\n", "b.jpg": b"\xff\xd8\xff", "c.jpeg": b"\xff\xd8\xff",
                  "d.webp": b"RIFF\x04\0\0\0WEBP".ljust(limit, b"x")}
        for name, body in images.items():
            (root / name).write_bytes(body)
        subprocess.run(["git", "-C", root, "add", *images], check=True)
        request = {"root": "alpha", "offset": 0, "length": limit}
        sid = "12345678-1234-1234-1234-123456789abc"
        for name, body in images.items():
            image = files.read(mock.Mock(), dict(request, path=name))
            (root / name).write_bytes(b"changed")
            for driver in (codex.Codex(sys.executable), antigravity.Antigravity(sys.executable)):
                def child(argv, prompt, cwd, env, cli=driver.cli, expected=body):
                    if cli == "codex":
                        path = Path(argv[argv.index("--image") + 1])
                    else:
                        mention = json.loads(prompt)["message"]["content"].splitlines()[-1]
                        self.assertTrue(mention.startswith("@"))
                        path = Path(cwd, mention[1:])
                    self.assertEqual(path.parent, Path(cwd))
                    self.assertEqual(path.read_bytes(), expected)
                    return path

                with mock.patch.object(driver, "_check"), mock.patch.object(driver, "exists", return_value=True), \
                        mock.patch.object(step, "_child", side_effect=child):
                    path = step._next(driver, sid, "", image)
                self.assertFalse(path.exists())
        (root / "d.webp").write_bytes(images["d.webp"] + b"x")
        self.assertIn("not inspected", files.read(mock.Mock(), dict(request, path="d.webp")))
        (root / "d.webp").write_bytes(b"RIFF\x04\0\0\0WAVE")
        self.assertIn("not inspected", files.read(mock.Mock(), dict(request, path="d.webp")))


if __name__ == "__main__":
    unittest.main()
