# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Contracts for the release verifier's Full CI run and job names."""

import re
import subprocess
import textwrap
import unittest
from pathlib import Path

WORKFLOWS = Path(__file__).resolve().parents[1] / 'workflows'
HEADER, JOBS = (WORKFLOWS / 'ci-full.yml').read_text().split('\njobs:\n')
PARTS = re.split(r'^  ([\w-]+):$', JOBS, flags=re.M)
BLOCKS = dict(zip(PARTS[1::2], PARTS[2::2]))
COMPOSE = (WORKFLOWS.parent / 'actions/compose-build-case/action.yml').read_text()
MAIN = "github.ref == 'refs/heads/main' && github.ref_protected"
EXPECTED = '(!inputs.expected_sha || github.sha == inputs.expected_sha)'
SUITES = ['integration', 'architecture', 'unit', 'nix', 'ci-integrations']


class FullWorkflowTest(unittest.TestCase):
    def test_triggers_and_permissions(self):
        self.assertEqual(re.findall(r'^  ([\w-]+):', HEADER.split('permissions:')[0], re.M),
                         ['schedule', 'workflow_dispatch', 'push'])
        self.assertIn("cron: '17 3 * * *'", HEADER)
        self.assertIn("  push:\n    tags:\n      - 'v[0-9]+.[0-9]+.[0-9]+'\n", HEADER)
        self.assertRegex(HEADER, r'workflow_dispatch:\n    inputs:\n      expected_sha:')
        self.assertCountEqual(HEADER.split('permissions:')[1].strip().split('\n  '),
                              ['contents: read', 'actions: read', 'pull-requests: read'])
        self.assertNotIn('secrets:', JOBS)

    def test_only_tag_dispatcher_can_write_actions(self):
        dispatch = BLOCKS['dispatch-release']
        self.assertIn("if: github.event_name == 'push' && startsWith(github.ref, 'refs/tags/')", dispatch)
        self.assertIn('ref: refs/heads/main\n', dispatch)
        self.assertIn('persist-credentials: false\n', dispatch)
        self.assertIn('actions: write\n', dispatch)
        self.assertEqual(JOBS.count('actions: write'), 1)
        self.assertIn('verify_release_ci.py --dispatch\n', dispatch)

    def test_calls_on_protected_main(self):
        for suite in SUITES:
            with self.subTest(suite=suite):
                file = 'unit-tests' if suite == 'unit' else suite
                self.assertIn(f'uses: ./.github/workflows/{file}.yml\n', BLOCKS[suite])
                self.assertIn(f'if: {MAIN} && {EXPECTED}\n', BLOCKS[suite])
                self.assertIn('\n  workflow_call:\n', (WORKFLOWS / f'{file}.yml').read_text())
        self.assertIn('name: Integration\n', BLOCKS['integration'])
        self.assertIn('with:\n      end_to_end: true\n', BLOCKS['ci-integrations'])

    def test_only_full_requests_a_second_compose_build(self):
        self.assertIn('with:\n      check_compose_rebuild: true\n', BLOCKS['integration'])
        integration = (WORKFLOWS / 'integration.yml').read_text()
        self.assertRegex(integration, r'workflow_call:\n    inputs:\n      check_compose_rebuild:\n'
                                      r'        description: .*\n        type: boolean\n        default: false\n')
        for example in ('compose_app', 'kmp_swiftui_xcodeproj_example'):
            self.assertIn(f'example: {example}\n'
                          "          check-rebuild: ${{ inputs.check_compose_rebuild && 'true' || 'false' }}",
                          integration)
        first, second = COMPOSE.split('    - name: Verify unchanged Compose build skips konanc\n')
        self.assertIn('    - name: Build Compose example\n      shell: bash', first)
        self.assertIn('run: xcross compose build --verbose\n', first)
        self.assertTrue(second.startswith("      if: inputs.check-rebuild == 'true'\n"))
        self.assertEqual(COMPOSE.count('xcross compose build --verbose'), 2)

    def test_rebuild_requires_both_success_and_a_konanc_skip(self):
        step = COMPOSE.split('    - name: Verify unchanged Compose build skips konanc\n')[1].split('\n    - name:')[0]
        self.assertNotIn('continue-on-error', step)
        script = textwrap.dedent(step.split('      run: |\n')[1])
        marker = 'framework is up to date; skipping konanc'
        for message, code, passed in [(marker, 0, True), ('Gradle UP-TO-DATE', 0, False), (marker, 1, False)]:
            with self.subTest(message=message, code=code):
                stub = 'xcross() { echo "$message" >&2; return "$code"; }\n'
                result = subprocess.run(['bash', '-c', 'message=$1; code=$2\n' + stub + script,
                                         'test', message, str(code)], capture_output=True)
                self.assertEqual(result.returncode == 0, passed, result.stderr)

    def test_verdict_fails_closed(self):
        verdict = BLOCKS['verdict']
        self.assertIn('name: Full CI verdict\n', verdict)
        self.assertIn("if: always() && github.event_name != 'push'\n", verdict)
        self.assertCountEqual(re.search(r'needs: \[(.*?)\]', verdict)[1].split(', '), SUITES)
        condition = re.search(r'PASSED: >-\s+\$\{\{(.*?)\}\}', verdict, re.S)[1]
        required = MAIN.split(' && ') + [EXPECTED, "needs.integration.outputs.verified == 'true'"]
        required.extend(f"needs.{suite}.result == 'success'" for suite in SUITES)
        self.assertCountEqual([term.strip() for term in condition.split('&&')], required)
        self.assertIn('run: test "$PASSED" = true\n', verdict)
        self.assertNotIn('continue-on-error', JOBS)


if __name__ == '__main__':
    unittest.main()
