# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Contracts for the release verifier's Full CI run and job names."""

import re
import unittest
from pathlib import Path

WORKFLOWS = Path(__file__).resolve().parents[1] / 'workflows'
HEADER, JOBS = (WORKFLOWS / 'ci-full.yml').read_text().split('\njobs:\n')
PARTS = re.split(r'^  ([\w-]+):$', JOBS, flags=re.M)
BLOCKS = dict(zip(PARTS[1::2], PARTS[2::2]))
MAIN = "github.ref == 'refs/heads/main' && github.ref_protected"
SUITES = ['integration', 'architecture', 'unit', 'nix', 'ci-integrations']


class FullWorkflowTest(unittest.TestCase):
    def test_triggers_and_permissions(self):
        self.assertEqual(re.findall(r'^  ([\w-]+):', HEADER.split('permissions:')[0], re.M),
                         ['schedule', 'workflow_dispatch'])
        self.assertIn("cron: '17 3 * * *'", HEADER)
        self.assertCountEqual(HEADER.split('permissions:')[1].strip().split('\n  '),
                              ['contents: read', 'actions: read', 'pull-requests: read'])
        self.assertNotIn('secrets:', JOBS)

    def test_calls_on_protected_main(self):
        for suite in SUITES:
            with self.subTest(suite=suite):
                file = 'unit-tests' if suite == 'unit' else suite
                self.assertIn(f'uses: ./.github/workflows/{file}.yml\n', BLOCKS[suite])
                self.assertIn(f'if: {MAIN}\n', BLOCKS[suite])
                self.assertIn('\n  workflow_call:\n', (WORKFLOWS / f'{file}.yml').read_text())
        self.assertIn('name: Integration\n', BLOCKS['integration'])
        self.assertIn('with:\n      end_to_end: true\n', BLOCKS['ci-integrations'])

    def test_verdict_fails_closed(self):
        verdict = BLOCKS['verdict']
        self.assertIn('name: Full CI verdict\n', verdict)
        self.assertIn('if: always()\n', verdict)
        self.assertCountEqual(re.search(r'needs: \[(.*?)\]', verdict)[1].split(', '), SUITES)
        condition = re.search(r'PASSED: >-\s+\$\{\{(.*?)\}\}', verdict, re.S)[1]
        required = MAIN.split(' && ') + ["needs.integration.outputs.verified == 'true'"]
        required.extend(f"needs.{suite}.result == 'success'" for suite in SUITES)
        self.assertCountEqual([term.strip() for term in condition.split('&&')], required)
        self.assertIn('run: test "$PASSED" = true\n', verdict)
        self.assertNotIn('continue-on-error', JOBS)


if __name__ == '__main__':
    unittest.main()
