# SPDX-License-Identifier: Apache-2.0
import unittest

import server


class PulseTest(unittest.TestCase):
    def test_chat_titles_and_exact_fit_host_use_pulse(self):
        for kind in ("tools", "resources"):
            item = server.answer({"method": f"{kind}/list"}, None)[kind][0]
            self.assertEqual(item["title" if kind == "tools" else "name"], "Conveyor /pulse")

        # The old CONVEYOR heading pushed the host out even when /pulse fit exactly.
        line = "/pulse  today $0.00  ● box"
        self.assertEqual(server.head_lines("box", [], False, w=len(line))[0], line)


if __name__ == "__main__":
    unittest.main()
