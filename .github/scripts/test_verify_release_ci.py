# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from verify_release_ci import WORKFLOW, target, verify

SHA = 'a' * 40
TAG = 'b' * 40
MAIN = 'c' * 40
REF = 'refs/tags/v1.2.3'
REPO = 'org/repo'


class ReleaseTargetTest(unittest.TestCase):
    def setUp(self):
        self.refs = {
            'git/ref/tags/v1.2.3': {'ref': REF, 'object': {'type': 'tag', 'sha': TAG}},
            'git/tags/' + TAG: {'object': {'type': 'commit', 'sha': SHA}},
        }

    def push(self, ref=REF, event_sha=SHA, after=TAG, deleted=False):
        return target(self.refs.__getitem__, 'push', ref, event_sha,
                      {'after': after, 'deleted': deleted})

    def test_annotated_and_lightweight(self):
        self.assertEqual(self.push(), SHA)
        self.assertEqual(self.push(event_sha=TAG), SHA)
        self.refs['git/ref/tags/v1.2.3']['object'] = {'type': 'commit', 'sha': SHA}
        self.assertEqual(self.push(after=SHA), SHA)

    def test_invalid_pushes(self):
        for change in (dict(ref='refs/tags/v1'), dict(event_sha=MAIN), dict(after=MAIN),
                       dict(deleted=True), dict(event_sha='latest')):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.push(**change)
        self.refs['git/tags/' + TAG]['object']['type'] = 'tree'
        with self.assertRaises(ValueError):
            self.push()

    def test_dispatch_main_only(self):
        self.assertEqual(target(None, 'workflow_dispatch', 'refs/heads/main', SHA, {}), SHA)
        with self.assertRaises(ValueError):
            target(None, 'workflow_dispatch', REF, SHA, {})


class FullEvidenceTest(unittest.TestCase):
    def setUp(self):
        self.run = dict(id=90, run_number=12, run_attempt=2, workflow_id=7, path=WORKFLOW,
                        head_branch='main', head_sha=SHA, event='schedule',
                        repository=dict(id=1, full_name=REPO),
                        head_repository=dict(id=1, full_name=REPO),
                        status='completed', conclusion='success')
        self.job = dict(id=100, run_id=90, run_attempt=2, name='Full CI verdict',
                        head_sha=SHA, status='completed', conclusion='success')
        self.runs = dict(total_count=1, workflow_runs=[self.run])
        self.jobs = dict(total_count=1, jobs=[self.job])
        self.pages = {
            'git/ref/heads/main': {'object': {'sha': MAIN}},
            f'compare/{SHA}...{MAIN}?per_page=1': {'merge_base_commit': {'sha': SHA}},
            'actions/workflows/ci-full.yml': dict(path=WORKFLOW, id=7),
            f'actions/workflows/7/runs?branch=main&head_sha={SHA}&per_page=100&page=1': self.runs,
            'actions/runs/90/attempts/2/jobs?per_page=100&page=1': self.jobs,
        }

    def check(self):
        verify(self.pages.__getitem__, REPO, 1, SHA)

    def test_success_and_paginated_verdict(self):
        self.check()
        self.run['event'] = 'workflow_dispatch'
        self.jobs.update(total_count=101, jobs=[dict(id=i, name='suite') for i in range(100)])
        self.pages['actions/runs/90/attempts/2/jobs?per_page=100&page=2'] = dict(
            total_count=101, jobs=[self.job])
        self.check()

    def test_wrong_history(self):
        self.pages[f'compare/{SHA}...{MAIN}?per_page=1']['merge_base_commit']['sha'] = MAIN
        with self.assertRaises(ValueError):
            self.check()

    def test_bad_run(self):
        for change in (dict(event='pull_request'), dict(head_branch='pr'), dict(head_sha=MAIN),
                       dict(workflow_id=8), dict(path='other.yml'), dict(status='in_progress'),
                       dict(repository=dict(id=2)), dict(head_repository=dict(id=2)),
                       dict(conclusion='cancelled')):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.runs['workflow_runs'] = [dict(self.run, **change)]
                self.check()

    def test_no_fallback_to_green(self):
        self.runs.update(total_count=0, workflow_runs=[])
        with self.assertRaises(ValueError):
            self.check()
        newer = dict(self.run, id=91, run_number=13, conclusion='failure')
        self.runs.update(total_count=2, workflow_runs=[self.run, newer])
        with self.assertRaises(ValueError):
            self.check()

    def test_missing_duplicate_or_incomplete_jobs(self):
        for jobs in ([], [self.job, dict(self.job, id=101)]):
            self.jobs.update(total_count=len(jobs), jobs=jobs)
            with self.assertRaises(ValueError):
                self.check()
        self.jobs.update(total_count=2, jobs=[self.job])
        with self.assertRaises(ValueError):
            self.check()

    def test_invalid_verdict(self):
        for change in (dict(run_attempt=1), dict(run_id=89), dict(head_sha=MAIN),
                       dict(name='fake'), dict(status='queued'), dict(conclusion='skipped'),
                       dict(conclusion='failure')):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.jobs['jobs'] = [dict(self.job, **change)]
                self.check()

    def test_rerun_during_verification(self):
        def get(path):
            if path.endswith('/jobs?per_page=100&page=1'):
                self.runs['workflow_runs'] = [dict(self.run, run_attempt=3)]
            return self.pages[path]

        with self.assertRaisesRegex(ValueError, 'changed'):
            verify(get, REPO, 1, SHA)


class PublisherTest(unittest.TestCase):
    def test_preflight_required(self):
        workflows = Path(__file__).resolve().parents[1] / 'workflows'
        for file, job in [('release', 'release'), ('release', 'website'),
                          ('publish', 'publish'), ('ci-integrations', 'publish-gem')]:
            with self.subTest(file=file, job=job):
                text = (workflows / f'{file}.yml').read_text()
                self.assertIn('v[0-9]+.[0-9]+.[0-9]+', text)
                jobs = re.split(r'^  ([\w-]+):\s*$', text.split('\njobs:\n')[1], flags=re.M)
                blocks = dict(zip(jobs[1::2], jobs[2::2]))
                self.assertIn('uses: ./.github/workflows/ci-release-preflight.yml', blocks['preflight'])
                self.assertRegex(blocks[job], r'needs: \[.*\bpreflight\b.*\]')
                self.assertIn("needs.preflight.result == 'success'", blocks[job])
                self.assertIn("github.event_name == 'push'", blocks[job])
                self.assertIn("startsWith(github.ref, 'refs/tags/v')", blocks[job])
                if job == 'release':
                    self.assertIn('Move the major tag', blocks[job])
                if job == 'website':
                    self.assertRegex(blocks[job], r'needs: \[.*\brelease\b.*\]')


if __name__ == '__main__':
    unittest.main()
