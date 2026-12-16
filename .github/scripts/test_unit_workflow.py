# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

from pathlib import Path
import re
import subprocess
import tempfile
import textwrap
import unittest


WORKFLOW = (Path(__file__).resolve().parents[1] / 'workflows/unit-tests.yml').read_text()
JOBS = WORKFLOW.split('\njobs:\n')[1]
STEPS = dict(part.split('\n', 1) for part in JOBS.split('\n      - name: ')[1:])


class UnitWorkflowTests(unittest.TestCase):
    def test_only_pr_runs_supersede_each_other(self):
        self.assertIn('  push:\n    branches:\n      - main\n', WORKFLOW)
        self.assertIn('  workflow_call:\n', WORKFLOW)
        self.assertIn('  pull_request:\n    types: [opened, synchronize, reopened, ready_for_review]', WORKFLOW)
        self.assertIn('group: unit-tests-${{ github.event_name }}-${{ github.event.pull_request.number || github.run_id }}', WORKFLOW)
        self.assertIn("cancel-in-progress: ${{ github.event_name == 'pull_request' }}", WORKFLOW)
        self.assertIn('if: github.event.pull_request.draft != true', JOBS)

    def test_one_setup_per_native_host(self):
        self.assertEqual(re.findall(r'^  ([\w-]+):', JOBS, re.M), ['test'])
        self.assertIn('name: hottest (${{ matrix.name }})', JOBS)
        self.assertIn('fail-fast: false', JOBS)
        self.assertIn('runs-on: ${{ matrix.runner }}', JOBS)
        self.assertCountEqual(re.findall(
            r'- name: (\S+)\n +runner: (\S+)\n +architecture: (\S+)', JOBS), [
            ('linux-x64', 'ubuntu-24.04', 'x64'),
            ('linux-arm64', 'ubuntu-24.04-arm', 'arm64'),
            ('windows-x64', 'windows-2022', 'x64'),
            ('windows-arm64', 'windows-11-arm', 'arm64'),
        ])
        self.assertNotIn('macos', JOBS.lower())
        for command in ('actions/checkout@', 'dart-lang/setup-dart@', 'run: dart pub get', '- name: Set up hottest'):
            self.assertEqual(JOBS.count(command), 1)
        self.assertIn('architecture: ${{ matrix.architecture }}', STEPS['Set up Dart'])
        self.assertIn('uses: ./.github/actions/setup-hottest', STEPS['Set up hottest'])
        self.assertIn('submodules: true', STEPS['Checkout'])

    def test_independent_checks_keep_failures_red(self):
        self.assertEqual(list(STEPS), [
            'Checkout', 'Set up Dart', 'Set up hottest', 'Resolve dependencies', 'Test Windows setup linker selection',
            'Test packages', 'Test repo analyzer plugin', 'Build xcross bundle', 'Smoke-test bundled xcrun',
        ])
        self.assertNotIn('continue-on-error', WORKFLOW)
        self.assertIn('id: deps\n        run: dart pub get', STEPS['Resolve dependencies'])
        linker = STEPS['Test Windows setup linker selection']
        self.assertIn("if: runner.os == 'Windows'", linker)
        self.assertIn('shell: powershell\n        run: .\\setup\\tests\\ios_linker_test.ps1\n', linker)
        for step in ('Test packages', 'Test repo analyzer plugin', 'Build xcross bundle'):
            self.assertIn("if: ${{ !cancelled() && steps.deps.outcome == 'success' }}\n", STEPS[step])
        self.assertIn('working-directory: tool/repo_analyzer\n        run: dart pub global run hottest --isolate-files\n', STEPS['Test repo analyzer plugin'])
        build = STEPS['Build xcross bundle']
        self.assertIn('id: bundle\n', build)
        self.assertIn('working-directory: packages/xcross\n        run: dart run tool/build_xcross.dart\n', build)
        smoke = STEPS['Smoke-test bundled xcrun']
        self.assertIn("if: ${{ !cancelled() && steps.bundle.outcome == 'success' }}\n", smoke)
        self.assertIn('run: bash .github/scripts/smoke_xcrun.sh packages/xcross/build/cli/*/bundle\n', smoke)

    def test_package_loop_runs_every_test_and_propagates_failure(self):
        packages = 'xcross cli_kit apple_developer_kit darwin_sdk_kit dart_mobile_device frontend_server_kit image_codec'.split()
        script = textwrap.dedent(STEPS['Test packages'].split('run: |\n')[1])
        with tempfile.TemporaryDirectory() as root:
            for package in packages:
                (Path(root) / 'packages' / package).mkdir(parents=True)
            for failure in ('none', 'xcross', 'image_codec'):
                result = subprocess.run(['bash', '-eo', 'pipefail', '-c', '''
                    dart() { echo "${PWD##*/} $*" >&2; [[ ${PWD##*/} != "$failure" ]]; }
                    failure=$1
                ''' + script, 'test', failure], cwd=root, capture_output=True, text=True)
                self.assertEqual(result.stderr.splitlines(), [
                    f'{p} pub global run hottest --isolate-files' for p in packages
                ])
                self.assertEqual(result.returncode, int(failure != 'none'))


if __name__ == '__main__':
    unittest.main()
