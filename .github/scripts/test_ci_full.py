# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Contracts for the native release and Full CI dependency graph."""

import json
import os
import re
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

WORKFLOWS = Path(__file__).resolve().parents[1] / 'workflows'
HEADER, JOBS = (WORKFLOWS / 'ci-full.yml').read_text().split('\njobs:\n')
PARTS = re.split(r'^  ([\w-]+):$', JOBS, flags=re.M)
BLOCKS = dict(zip(PARTS[1::2], PARTS[2::2]))
COMPOSE = (WORKFLOWS.parent / 'actions/compose-build-case/action.yml').read_text()
MAIN = "github.ref == 'refs/heads/main' && github.ref_protected"
SUITES = ['integration', 'architecture', 'unit', 'nix', 'ci-integrations']


class FullWorkflowTest(unittest.TestCase):
    def test_triggers_and_permissions(self):
        self.assertEqual(re.findall(r'^  ([\w-]+):', HEADER.split('permissions:')[0], re.M),
                         ['schedule', 'workflow_dispatch', 'workflow_call'])
        self.assertIn("cron: '17 3 * * *'", HEADER)
        self.assertIn('value: ${{ jobs.verdict.outputs.verified }}', HEADER)
        self.assertCountEqual(HEADER.split('permissions:')[1].strip().split('\n  '),
                              ['contents: read', 'actions: read', 'checks: read', 'pull-requests: read'])
        self.assertNotIn('secrets:', JOBS)

    def test_calls_only_on_protected_main_or_release_push(self):
        self.assertIn('if: &trusted', BLOCKS['integration'])
        self.assertIn(MAIN, BLOCKS['integration'])
        self.assertIn("github.event_name == 'push' && startsWith(github.ref, 'refs/tags/v')", BLOCKS['integration'])
        self.assertIn("github.workflow_ref == format('{0}/.github/workflows/release.yml@{1}'", BLOCKS['integration'])
        for suite in SUITES:
            with self.subTest(suite=suite):
                file = 'unit-tests' if suite == 'unit' else suite
                self.assertIn(f'uses: ./.github/workflows/{file}.yml\n', BLOCKS[suite])
                if suite != 'integration':
                    self.assertIn('if: *trusted\n', BLOCKS[suite])
                self.assertNotIn('needs:', BLOCKS[suite])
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
        self.assertIn('if: always()\n', verdict)
        self.assertCountEqual(re.search(r'needs: \[(.*?)\]', verdict)[1].split(', '), SUITES)
        condition = re.search(r'PASSED: >-\s+\$\{\{(.*?)\}\}', verdict, re.S)[1]
        required = ["needs.integration.outputs.verified == 'true'"]
        required.extend(f"needs.{suite}.result == 'success'" for suite in SUITES)
        self.assertCountEqual([term.strip() for term in condition.split('&&')], required)
        self.assertIn('verified: ${{ steps.verdict.outputs.verified }}', verdict)
        self.assertNotIn('continue-on-error', JOBS)

    def test_only_passing_verdict_emits_verified_sha(self):
        script = textwrap.dedent(BLOCKS['verdict'].split('        run: |\n')[1])
        for passed, code, verified in [('true', 0, 'verified=example\n'), ('false', 1, '')]:
            with self.subTest(passed=passed), tempfile.TemporaryDirectory() as tmp:
                output = Path(tmp) / 'output'
                output.touch()
                result = subprocess.run(['bash', '-e', '-c', script], capture_output=True, text=True,
                                        env={**os.environ, 'PASSED': passed, 'GITHUB_SHA': 'example',
                                             'GITHUB_OUTPUT': str(output)})
                self.assertEqual(result.returncode, code, result.stderr)
                self.assertEqual(output.read_text(), verified)


class ReleaseGraphTest(unittest.TestCase):
    release = (WORKFLOWS / 'release.yml').read_text()
    parts = re.split(r'^  ([\w-]+):$', release.split('\njobs:\n')[1], flags=re.M)
    jobs = dict(zip(parts[1::2], parts[2::2]))

    def test_only_release_owns_the_tag_trigger(self):
        self.assertIn('v[0-9]+.[0-9]+.[0-9]+', self.release)
        for name in ('ci-full', 'ci-release-preflight', 'ci-integrations', 'publish', 'release'):
            workflow = (WORKFLOWS / f'{name}.yml').read_text()
            if name != 'release':
                self.assertNotIn('tags:', workflow.split('\njobs:\n')[0])
            for forbidden in ('actions: write', '--dispatch', '--wait', 'gh workflow run'):
                self.assertNotIn(forbidden, workflow)
        guard = (WORKFLOWS / 'ci-release-preflight.yml').read_text()
        self.assertIn('ref: refs/heads/main\n', guard)
        self.assertIn('timeout-minutes: 5\n', guard)
        self.assertIn('run: python3 -I .github/scripts/verify_release_ci.py\n', guard)

    def test_parallel_builds_share_a_single_ci_run(self):
        jobs = self.jobs
        self.assertIn('!github.event.deleted', jobs['preflight'])
        self.assertIn(MAIN, jobs['preflight'])
        self.assertIn('name: Full CI\n', jobs['full-ci'])
        self.assertIn('checks: read', jobs['full-ci'])
        self.assertEqual(self.release.count('uses: ./.github/workflows/ci-full.yml'), 1)
        for name in ('full-ci', 'build', 'build-windows'):
            self.assertIn('needs: preflight\n', jobs[name])
        self.assertEqual(self.release.count('name: release-${{ matrix.asset }}'), 2)
        self.assertIn('pattern: release-xcross-*\n', jobs['release'])
        self.assertIn('--signer-workflow "$GITHUB_REPOSITORY/.github/workflows/release.yml"', jobs['release'])

    def test_all_publishers_require_verified_commit_and_live_tag(self):
        jobs = self.jobs
        for name in ('preflight', 'verify-release'):
            self.assertIn('uses: ./.github/workflows/ci-release-preflight.yml', jobs[name])
        gate = jobs['verify-release']
        self.assertIn('needs: [full-ci, build, build-windows]', gate)
        self.assertIn("github.event_name == 'push' && startsWith(github.ref, 'refs/tags/v')", gate)
        self.assertIn("needs.full-ci.result == 'success' && needs.full-ci.outputs.verified == github.sha", gate)
        for name in ('release', 'packages'):
            self.assertIn('needs: verify-release\n', jobs[name])
            self.assertNotIn('SIGNPATH', jobs[name])
            self.assertNotIn('signed-xcross-windows', jobs[name])
            self.assertNotIn('always()', jobs[name])
        self.assertIn('uses: ./.github/workflows/publish.yml', jobs['packages'])
        self.assertIn('Move the major tag', jobs['release'])
        self.assertIn('needs: release\n', jobs['website'])
        self.assertIn('ref: ${{ github.sha }}', jobs['website'])

    def test_signing_waits_for_tests_and_verifies_both_archives(self):
        sign = self.jobs['sign-windows']
        submit = self.jobs['submit-windows']
        self.assertIn('needs: [build-windows, verify-release]\n', submit)
        self.assertIn("needs.verify-release.result == 'success'", submit)
        self.assertIn('wait-for-completion: false', submit)
        self.assertIn('request: ${{ steps.signpath.outputs.signing-request-id }}', submit)
        self.assertIn('name: signpath-request-${{ steps.signpath.outputs.signing-request-id }}', submit)
        self.assertIn("needs.signature-status.outputs.ready == 'true'", sign)
        self.assertIn('REQUEST_ID: ${{ needs.submit-windows.outputs.request }}', sign)
        self.assertIn('artifact-ids: ${{ needs.submit-windows.outputs.artifact }}', sign)
        self.assertLess(sign.index('download_signpath.py'), sign.index('verify_windows_signing.ps1'))
        self.assertLess(sign.index('verify_windows_signing.ps1'), sign.index('attest-build-provenance'))
        self.assertNotIn('continue-on-error', sign)
        self.assertRegex(submit, r'signpath/github-action-submit-signing-request@[0-9a-f]{40}\n')
        self.assertIn("github.event_name == 'push' && 'release-signing' || 'test-signing'", submit)
        self.assertIn('name: signed-xcross-windows\n', sign)
        self.assertIn('artifact: ${{ steps.signed.outputs.artifact-id }}', sign)
        config = (WORKFLOWS.parents[1] / '.signpath/artifact-configuration.xml').read_text()
        for asset in ('xcross-windows-x64', 'xcross-windows-arm64'):
            self.assertIn(f'<include path="{asset}.zip" />', config)

    def test_replace_only_verified_files_of_the_original_release(self):
        release = self.jobs['release']
        self.assertIn('release-id: ${{ steps.publish.outputs.id }}', release)
        self.assertLess(release.index('gh release create'), release.index('release_id=$(gh api'))
        replace = self.jobs['replace-windows']
        self.assertIn('needs: [release, sign-windows]', replace)
        self.assertIn("github.event_name == 'push'", replace)
        self.assertIn("needs.release.result == 'success' && needs.sign-windows.result == 'success'", replace)
        self.assertIn('RELEASE_ID: ${{ needs.release.outputs.release-id }}', replace)
        self.assertIn('ref: refs/heads/main', replace)
        self.assertNotIn('continue-on-error', replace)
        self.assertNotIn('SIGNPATH_API_TOKEN', replace)
        self.assertNotIn('gh release create', replace)
        stages = ['*originals', '*verify-originals', 'artifact-ids: ${{ needs.sign-windows.outputs.artifact }}',
                  'gh attestation verify "signed/$asset"', '--source-digest "$GITHUB_SHA"',
                  '--source-ref "$GITHUB_REF"', 'verify_release_ci.py', 'replace_windows_assets.py']
        offsets = [replace.index(step) for step in stages]
        self.assertEqual(offsets, sorted(offsets))

    def test_webhook_resumes_the_original_run_without_polling(self):
        self.assertNotIn('environment:', self.release)
        self.assertFalse((WORKFLOWS / 'signpath-wait.yml').exists())
        complete = (WORKFLOWS / 'signpath-complete.yml').read_text()
        self.assertNotIn('schedule:', complete)
        self.assertNotIn('sleep ', complete)
        self.assertIn('workflows: [pages-build-deployment, pages build and deployment, Release xcross]', complete)
        self.assertIn('  workflow_dispatch:\n', complete)
        self.assertIn("github.ref == 'refs/heads/main' && github.ref_protected", complete)
        self.assertIn('ref: refs/heads/main\n', complete)
        script = (WORKFLOWS.parent / 'scripts/signpath_complete.py').read_text()
        for constant, job in (('STATUS', 'signature-status'), ('VERIFY', 'sign-windows'), ('REPLACE', 'replace-windows')):
            name = re.search(rf"^{constant} = '(.*)'$", script, re.M)[1]
            self.assertIn(f'    name: {name}\n', self.jobs[job])

    def test_signpath_probe_is_read_only_and_fails_closed(self):
        status_job = self.jobs['signature-status']
        self.assertNotIn('sleep ', status_job)
        self.assertNotIn('continue-on-error', status_job)
        script = textwrap.dedent(status_job.split('        run: |\n')[1])
        request = '12345678-4321-1234-5678-abcdef123456'
        stub = '''curl() {
          [[ "${!#}" == "https://app.signpath.io/Api/v1/$ORG/SigningRequests/$REQUEST/Status" ]] || return 1
          echo "$REPLY_JSON"
        }
        '''
        for status in ('WaitingForApproval', 'InProgress', 'Completed', 'Denied', 'Canceled', 'Failed', 'Unknown', 'wrong-id'):
            with self.subTest(status=status), tempfile.TemporaryDirectory() as tmp:
                output = Path(tmp) / 'output'
                output.touch()
                data = {'signingRequestId': request, 'status': status}
                if status == 'wrong-id':
                    data = {'signingRequestId': 'other', 'status': 'Completed'}
                result = subprocess.run(['bash', '-c', stub + script], text=True, capture_output=True,
                                        env=dict(os.environ, REQUEST=request, ORG=request, TOKEN='test',
                                                 GITHUB_OUTPUT=str(output), REPLY_JSON=json.dumps(data)))
                ok = status in ('WaitingForApproval', 'InProgress', 'Completed')
                self.assertEqual(result.returncode == 0, ok, result.stderr)
                ready = 'true' if status == 'Completed' else 'false'
                self.assertEqual(output.read_text(), f'ready={ready}\n' if ok else '')

    def test_no_outage_flags_or_cancellation_holds(self):
        for workflow in (HEADER + JOBS, self.release):
            self.assertNotRegex(workflow, r'(?i)runner_unavailable|macos-outage|hold for macOS|await protected cancellation|sleep 480')


if __name__ == '__main__':
    unittest.main()
