# SPDX-License-Identifier: Apache-2.0
import unittest

from app import greet


class TestGreet(unittest.TestCase):
    def test_greet(self):
        self.assertEqual(greet("world"), "hello, world")
        self.assertEqual(greet("friend"), "hello, friend")


if __name__ == "__main__":
    unittest.main()
