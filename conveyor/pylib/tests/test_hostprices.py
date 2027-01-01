# SPDX-License-Identifier: Apache-2.0
"""The machine's model prices and a pack's over them (hostprices.py)."""
import json
import os
import tempfile
import unittest

from pylib import hostprices

RATE = {"input": 1, "output": 2, "cacheRead": 3}


class HostPrices(unittest.TestCase):
    def test_pack_price_replaces_rates_as_one(self):
        """Bug caught: a pack's price with no cacheWrite was charged at the machine's cacheWrite, a mix of two prices."""
        mine = {"m": {**RATE, "cacheWrite": 9, "name": "Mine", "aliases": ["a"]}}
        pack = {"m": {"input": 5, "output": 5, "cacheRead": 5, "aliases": ["b"]}}
        self.assertEqual(hostprices.merge(mine, pack),
                         {"m": {"input": 5, "output": 5, "cacheRead": 5, "name": "Mine", "aliases": ["a", "b"]}})

    def test_pack_alias_wins_over_machine(self):
        """Bug caught: an ID the pack names as an alias of one model stayed the machine's model or another's alias, so
        which price it got hung on the order of the two lists."""
        mine = {"x": dict(RATE), "m": {**RATE, "aliases": ["y"]}}
        self.assertEqual(hostprices.merge(mine, {"n": {"aliases": ["x", "y"]}}),
                         {"m": RATE, "n": {"aliases": ["x", "y"]}})

    def test_shared_keeps_back_an_id_of_two_models(self):
        """Bug caught: two packs that give one alias to two models both went to the list, which can hold one of them."""
        out, kept = hostprices.shared([{"m": {"aliases": ["x"]}, "one": RATE}, {"n": {"aliases": ["x"]}}])
        self.assertEqual((out, kept), ({"one": RATE}, ["m", "n"]))

    def test_history_gives_what_each_change_replaced(self):
        """Bug caught: the change of another checkout's pack priced this project's earlier steps, or an entry the pack
        overrides was said to have changed here."""
        with tempfile.TemporaryDirectory() as d:
            host = os.path.join(d, "host.json")
            old, new = {"input": 1, "output": 1, "cacheRead": 1}, {"input": 2, "output": 2, "cacheRead": 2}
            with open(host, "w", encoding="utf-8") as fh:
                json.dump({"prices": {"m": new, "n": new}, "pricesWas": [
                    {"until": "t1", "model": "m", "was": None}, {"until": "t2", "model": "n", "was": old},
                    {"until": "t3", "model": "m", "was": old, "main": f"{d}/two"}]}, fh)
            one = hostprices.inforce(host, {"n": RATE}, f"{d}/one")
            two = hostprices.inforce(host, {}, f"{d}/two")
        self.assertEqual(hostprices.parted(one), ({"m": new, "n": RATE}, [{"until": "t1", "prices": {"m": None}}]))
        self.assertEqual(hostprices.parted(two)[1], [
            {"until": "t2", "prices": {"n": old}}, {"until": "t3", "prices": {"m": old}}])

    def test_projects_of_another_machine_are_said_unread(self):
        """Bug caught: the folder of a project on the build machine was looked for here, and its absence read as a pack
        with no prices, so the machine's list was made without it."""
        with tempfile.TemporaryDirectory() as d:
            host = os.path.join(d, "host.json")
            with open(host, "w", encoding="utf-8") as fh:
                json.dump({"local": False, "host": "builder", "ssh": "builder", "records": [
                    {"repo": "one", "main": f"{d}/one"}, {"repo": "two", "main": f"{d}/two"}]}, fh)
            out, unread = hostprices.packs(host, f"{d}/one")
        self.assertEqual((out, [r for r, _ in unread]), ({}, ["two"]))


if __name__ == "__main__":
    unittest.main()
