# SPDX-License-Identifier: Apache-2.0
"""File change detection for the live feed."""
import os


class Poll:
    """The watched files of each folder, looked at on demand: what changed since the last look."""
    def __init__(self):
        self.dirs = []  # (folder, or a function that gives it at each look (None: none), kind, which of its file names count)
        self.seen = {}

    def add(self, path, kind, names):
        self.dirs.append((path, kind, names))

    def look(self):
        now = {}
        listings = {}
        for at, kind, names in self.dirs:
            path = at() if callable(at) else at
            if not path:
                continue
            if names is None:
                path, name = os.path.split(path)
                listed = (name,)
            elif callable(names):
                folder = os.path.realpath(path)
                if folder not in listings:
                    try:
                        listings[folder] = os.listdir(path)
                    except OSError:
                        listings[folder] = []
                listed = filter(names, listings[folder])
            else:
                listed = names
            for name in listed:
                try:
                    st = os.stat(os.path.join(path, name))
                except OSError:
                    continue
                now[(kind, name)] = (st.st_ino, st.st_size, st.st_mtime_ns)
        return now

    def read(self):
        """[(kind of folder, file name)] of every watched file made, changed or removed since the last read."""
        now = self.look()
        out = [k for k in set(now) | set(self.seen) if now.get(k) != self.seen.get(k)]
        self.seen = now
        return out
