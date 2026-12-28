#
# This source file is part of the Grove open-source project
#
# SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
#
# SPDX-License-Identifier: MIT
#

import pathlib
import unittest


ROOT = pathlib.Path(__file__).parents[2]
ARTICLE = ROOT / "Sources/GroveFirebaseFHIRScheduler/GroveFirebaseFHIRScheduler.docc/Security-Rules.md"
RULES = ROOT / "Tests/GroveFirebaseTests/UITests/firestore.rules"


def lines(text):
    return "\n".join(line.strip() for line in text.splitlines() if line.strip())


class SchedulerSecurityRulesTests(unittest.TestCase):
    def test_documentation_shows_the_tested_rules(self):
        """Apps copy the security rules from the documentation, so they have to be the ones that are tested."""
        rules = lines(RULES.read_text())
        blocks = ARTICLE.read_text().split("```")[1::2]
        self.assertEqual(len(blocks), 3)
        for block in blocks:
            self.assertIn(lines(block), rules)


if __name__ == "__main__":
    unittest.main()
