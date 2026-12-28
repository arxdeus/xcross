# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import json
import os
import re
import shlex
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path
from unittest.mock import patch

import ci_plan
import integration_verdict

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = (ROOT / 'ci/cases.json').read_bytes()
WORKFLOW = (ROOT / 'workflows/integration.yml').read_text()
BOTH = {'compose', 'flutter'}


class PlanTests(unittest.TestCase):
    def test_only_known_additions_and_edits_can_narrow(self):
        docs = b'M\0docs/ci.md\0A\0README.md\0'
        flutter = b'M\0packages/xcross/lib/src/target/iphone/flutter/build.dart\0'
        compose = b'A\0packages/xcross/test/compose/runner_builder_test.dart\0'
        self.assertEqual(ci_plan.affected(docs), set())
        self.assertEqual(ci_plan.affected(docs + flutter), {'flutter'})
        self.assertEqual(ci_plan.affected(compose + docs), {'compose'})
        self.assertEqual(ci_plan.affected(flutter + compose), BOTH)
        for extra in (b'M\0examples\0', b'M\0.github/workflows/integration.yml\0',
                      b'M\0setup/direct.ps1\0', b'M\0docs/tool.sh\0', b'D\0docs/old.md\0',
                      b'M\0packages/xcross/lib/src/shared/core.dart\0', b'M\0new.md\0',
                      b'R100\0src/file\0docs/file.md\0', b'M\0docs/incomplete.md', b'M\0bad\npath\0'):
            self.assertEqual(ci_plan.affected(docs + extra), BOTH, extra)
        self.assertEqual(ci_plan.affected(b''), BOTH)

    def test_merge_and_plan_identity(self):
        base, head, tested = 'a' * 40, 'b' * 40, 'c' * 40
        env = dict(BASE_SHA=base, HEAD_SHA=head, TESTED_SHA=tested, PR_NUMBER='1',
                   GITHUB_EVENT_NAME='pull_request', GITHUB_SHA=tested)
        def git(command, *args):
            if command == 'show':
                return (base + ' ' + head).encode()
            self.assertIn('--no-renames', args)
            self.assertIn('-z', args)
            self.assertEqual(args[-3:], (base, tested, '--'))
            return b'M\0docs/ci.md\0'
        with patch.object(ci_plan, 'git', git):
            plan = ci_plan.plan(env, MANIFEST)
            self.assertEqual(plan['cases'], [])
            self.assertEqual(plan, ci_plan.plan(env, MANIFEST))
            self.assertNotEqual(plan['plan_id'], ci_plan.plan(dict(env, PR_NUMBER='2'), MANIFEST)['plan_id'])
            self.assertNotEqual(plan['plan_id'], ci_plan.plan(env, MANIFEST + b'\n')['plan_id'])
            for key in ('BASE_SHA', 'HEAD_SHA', 'GITHUB_SHA', 'TESTED_SHA'):
                with self.assertRaisesRegex(ValueError, 'plan_invalid'):
                    ci_plan.plan(dict(env, **{key: 'd' * 40}), MANIFEST)
        for event in ('workflow_dispatch', 'schedule', 'issue_comment'):
            full = ci_plan.plan(dict(env, GITHUB_EVENT_NAME=event), MANIFEST)
            self.assertTrue(full['flutter'] and full['compose'] and full['cases'])

    def test_plan_uses_the_base_github_merged_into(self):
        step = WORKFLOW.split('      - name: Select affected cases from the base policy\n')[1].split('\n\n')[0]
        self.assertNotIn('pull_request.base.sha', step)
        script = textwrap.dedent(step.split('        run: |\n')[1])
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / 'repo'

            def git(*args):
                return subprocess.run(['git', '-c', 'user.name=t', '-c', 'user.email=t@t', *args], cwd=repo,
                                      check=True, capture_output=True, text=True).stdout.strip()

            def commit(path, text):
                (repo / path).parent.mkdir(parents=True, exist_ok=True)
                (repo / path).write_text(text)
                git('add', '-A')
                git('commit', '-qm', path)
                return git('rev-parse', 'HEAD')

            repo.mkdir()
            git('init', '-q', '-b', 'main')
            commit('.github/scripts/ci_plan.py', Path(ci_plan.__file__).read_text())
            commit('.github/ci/cases.json', MANIFEST.decode())
            git('checkout', '-qb', 'pr')
            head = commit('docs/a.md', 'a')
            git('checkout', '-q', 'main')
            base = commit('pubspec.yaml', 'main moved on after the PR was opened')
            git('merge', '-q', '--no-ff', '-m', 'merge', 'pr')
            merge = git('rev-parse', 'HEAD')

            def plan(event, head):
                output = Path(tmp) / 'outputs'
                output.write_text('')
                result = subprocess.run(['bash', '-c', script], cwd=repo, capture_output=True, text=True, env=dict(
                    os.environ, GITHUB_EVENT_NAME=event, GITHUB_SHA=merge, TESTED_SHA=merge, HEAD_SHA=head,
                    PR_NUMBER='1', RUNNER_TEMP=tmp, GITHUB_OUTPUT=str(output), GITHUB_STEP_SUMMARY=os.devnull))
                return result, output.read_text()

            result, output = plan('pull_request', head)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('flutter=false', output)
            self.assertIn('compose=false', output)
            result, _ = plan('pull_request', base)
            self.assertNotEqual(result.returncode, 0)
            result, output = plan('push', '')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('flutter=true', output)

    def test_full_manifest_matches_actual_platforms_and_consumers(self):
        policy = json.loads(MANIFEST)
        hosts = policy['hosts']
        self.assertEqual(set(hosts), {'linux-x64', 'linux-arm64', 'windows-x64', 'windows-arm64', 'macos-arm64'})
        def job(name):
            return re.search(rf'(?ms)^  {name}:\n(.*?)(?=^  [\w-]+:|\Z)', WORKFLOW)[1]
        def matrix(name):
            return re.search(r'os: \[(.*?)\]', job(name))[1].split(', ')
        cross = [key for key in hosts if not key.startswith('macos')]
        self.assertCountEqual(matrix('flutter-build'), [hosts[h] for h in cross])
        self.assertCountEqual(matrix('compose-build'), [hosts[h] for h in cross if h.endswith('x64')])
        self.assertCountEqual(matrix('native-host'), [hosts['linux-arm64'], hosts['macos-arm64']])
        self.assertIn(f"runs-on: {hosts['macos-arm64']}\n", job('swift-example-simulator'))
        cases = {'flutter.aot.reference', 'flutter.aot.parity', 'flutter.sim.native', 'compose.sim.native',
                 'swift.sim.native.swiftuicxx',
                 'native-host.linux-arm64', 'native-host.macos-arm64', 'scene.ios27.flutter', 'scene.ios27.compose'}
        for host in cross:
            cases.update((f'flutter.cross.{host}', f'flutter.sim.cross.{host}'))
            self.assertIn(f'host: {hosts[host]}\n', job('flutter-example-simulator-run'))
            for mode in ('release', 'profile'):
                cases.add(f'flutter.aot.catalyst.{host}.{mode}')
            if host.startswith('windows'):
                cases.add(f'flutter.windows-native-hook.{host}')
            if host.endswith('x64'):
                for example in ('compose_app', 'kmp_swiftui_xcodeproj_example'):
                    cases.add(f'compose.cross.{host}.{example}')
                    self.assertIn('example: ' + example, job('compose-build'))
        self.assertCountEqual(ci_plan.cases(policy, BOTH), cases)
        for family in BOTH:
            selected = ci_plan.cases(policy, {family})
            self.assertCountEqual(selected, [c for c in cases if c.startswith((family + '.', 'swift.', 'native-host.', 'scene.'))])
        for name, group in policy['groups'].items():
            block = job(name)
            for dep in group.get('needs', []):
                self.assertIn(dep, block.split('    if:')[0])
            for family in BOTH:
                if group['family'] in (family, 'shared'):
                    self.assertIn(f"needs.gate.outputs.{family} == 'true'", block.split('    steps:')[0])
        build = job('flutter-build')
        self.assertIn('timeout-minutes: 120', build)
        self.assertRegex(build, r"if: runner.os == 'Windows' && steps.darwin.outputs.available == 'true'\n"
                                r'        timeout-minutes: 10\n        shell: pwsh\n        run: \./\.github/scripts/smoke_windows_native_hook.ps1')
        self.assertIn('FLUTTER_VERSION: 3.47.2', WORKFLOW)

    def test_invalid_manifest_is_not_an_empty_pass(self):
        for groups in ({}, {'a': dict(family='unknown', cases=['a'])},
                       {'a': dict(family='shared', cases=['a', 'a'])},
                       {'a': dict(family='shared', cases=['a'], needs=['a'])}):
            with self.assertRaises(ValueError):
                ci_plan.cases(dict(version=1, groups=groups), BOTH)

    def test_execute_verdict_command_with_selected_and_skipped_plans(self):
        for feature in BOTH:
            script = re.search(rf'Require every selected {feature} result\n.*?        run: (.+)',
                               WORKFLOW, re.S)[1].splitlines()[0]
            with tempfile.TemporaryDirectory() as tmp:
                output = Path(tmp) / 'outputs'
                # The verdict checks raw job results, including both native-host legs.
                hosts = [dict(name=name, labels=[label], run_id=123, run_attempt=1, head_sha='a' * 40,
                              status='completed', conclusion='success', runner_id=9, runner_name='GitHub Actions 9')
                         for name, label in (*integration_verdict.MAC_JOBS.values(),
                                             (integration_verdict.LINUX_HOST, 'ubuntu-24.04-arm'))]
                gh = Path(tmp) / 'gh'
                gh.write_text('#!/bin/sh\nprintf \'%s\\n\' ' + shlex.quote(json.dumps([
                    dict(total_count=len(hosts), jobs=hosts),
                ])) + '\n')
                gh.chmod(0o755)
                for selected, valid in ((True, True), (False, True), (True, False)):
                    with self.subTest(feature=feature, selected=selected, valid=valid):
                        output.write_text('')
                        result = 'success' if selected else 'skipped'
                        needs = {job: dict(result=result) for job in
                                 (*integration_verdict.SUITES[feature], *integration_verdict.SHARED)}
                        flag = str(selected).lower()
                        needs['gate'] = dict(result='success', outputs=dict(
                            plan_id='example' if valid else '', flutter=flag, compose=flag))
                        if selected:
                            needs['scene-lifecycle']['outputs'] = dict(flutter='success', compose='success')
                        env = dict(os.environ, GITHUB_OUTPUT=str(output), NEEDS=json.dumps(needs),
                                   GITHUB_REPOSITORY='owner/repo', PATH=f'{tmp}{os.pathsep}{os.environ["PATH"]}',
                                   GITHUB_RUN_ID='123', GITHUB_RUN_ATTEMPT='1', JOB_HEAD_SHA='a' * 40)
                        proc = subprocess.run(['bash', '-c', script], capture_output=True,
                                              cwd=ROOT.parent, env=env)
                        self.assertEqual(proc.returncode == 0, valid, proc.stderr)
                        self.assertEqual(output.read_text(), 'passed=true\n' if valid else '')


if __name__ == '__main__':
    unittest.main()
