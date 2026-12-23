# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import unittest
from unittest.mock import Mock

from ci_recheck import recheck

REPO = dict(id=1, full_name='org/project', default_branch='main')
SHA = 'a' * 40


def step(name, conclusion='success'):
    return dict(name=name, status='completed', conclusion=conclusion)


def job(number, name, conclusion='success', **fields):
    return dict(step(name, conclusion), id=number, run_id=42, run_attempt=1,
                head_sha=SHA, **{'steps': [], **fields})


class RecheckTests(unittest.TestCase):
    def setUp(self):
        self.setup_run('integration', 'Integration Tests', '')

    def setup_run(self, filename, name, prefix):
        path = f'.github/workflows/{filename}.yml'
        self.workflow = dict(id=7, name=name, path=path)
        self.run = dict(id=42, name=name, path=path, workflow_id=7, run_attempt=1,
                        repository=REPO, head_repository=REPO, head_sha=SHA,
                        event='workflow_dispatch', status='completed', conclusion='failure')
        self.event = dict(action='completed', repository=REPO, workflow_run=self.run)
        self.live = [self.run.copy(), self.run.copy()]
        self.jobs = [job(1, prefix + 'Gate'), job(2, prefix + 'Verdict'),
                     job(3, prefix + 'Compose verdict', steps=[step('Record skipped macOS jobs')]),
                     job(4, prefix + 'Flutter AOT reference (macOS)', 'failure',
                         runner_id=0, runner_name='', labels=['macos-15'], check_run_url='/check-runs/4')]
        self.annotation = dict(annotation_level='failure', message=
            'The job was not acquired by Runner of type hosted even after multiple attempts')
        self.post = Mock()

    def fetch(self, path):
        if path == 'actions/runs/42':
            return [self.live.pop(0)]
        return {
            'actions/workflows/' + self.run['path'].split('/')[-1]: [self.workflow],
            'actions/runs/42/jobs?filter=latest&per_page=100': [dict(total_count=len(self.jobs), jobs=self.jobs)],
            'check-runs/4/annotations?per_page=100': [[self.annotation]],
        }[path]

    def check(self, expected=False):
        self.assertEqual(recheck(self.event, REPO['full_name'], self.post, self.fetch), expected)
        if expected:
            self.post.assert_called_once_with('actions/runs/42/rerun-failed-jobs')
        else:
            self.post.assert_not_called()

    def test_outage(self):
        # A run's dynamic title is not the identity of its workflow.
        self.run['name'] = 'PR #123 integration'
        self.jobs[3]['conclusion'] = 'cancelled'
        self.check(True)

    def test_nested_aggregate(self):
        for filename, name, outer in [('ci-full', 'Full CI', ''), ('release', 'Release xcross', 'Full CI / ')]:
            for case in ('valid', 'no outage', 'wrong step', 'extra failure', 'wrong prefix'):
                with self.subTest(filename=filename, case=case):
                    self.setup_run(filename, name, outer + 'Integration / ')
                    steps = [step('Require every suite for this commit', 'failure')]
                    self.jobs.append(job(5, outer + 'Full CI verdict', 'failure', steps=steps))
                    if case == 'no outage':
                        self.jobs[3]['conclusion'] = 'success'
                    if case == 'wrong step':
                        steps[0]['name'] = 'Set up job'
                    if case == 'extra failure':
                        steps.append(step('Cleanup', 'failure'))
                    if case == 'wrong prefix':
                        self.jobs[3]['name'] = 'Flutter AOT reference (macOS)'
                    self.check(case == 'valid')

    def test_untrusted_or_stale(self):
        for target, change in [('event', dict(action='requested')), ('workflow', dict(id=8)),
                               ('run', dict(head_repository=dict(REPO, id=2))),
                               ('run', dict(run_attempt=2)), ('run', dict(conclusion='cancelled')),
                               ('live', dict(head_sha='b' * 40)), ('live', dict(run_attempt=2)),
                               ('live', dict(status='queued')), ('annotation', dict(message='other'))]:
            with self.subTest(target=target, change=change):
                self.setUp()
                obj = self.live[-1] if target == 'live' else getattr(self, target)
                obj.update(change)
                self.check()

    def test_incomplete_or_mixed_results(self):
        for index, change in [(0, dict(conclusion='skipped')), (1, dict(conclusion='failure')),
                              (2, dict(steps=[])), (2, dict(conclusion='skipped')),
                              (3, dict(runner_id=7)), (3, dict(id=2)), (3, dict(run_attempt=2)),
                              (3, dict(head_sha='b' * 40)), (3, dict(status='in_progress'))]:
            with self.subTest(index=index, change=change):
                self.setUp()
                self.jobs[index].update(change)
                self.check()
        for conclusion in ('failure', 'timed_out', 'cancelled'):
            self.setUp()
            self.jobs.append(job(5, 'Unit', conclusion))
            self.check()

    def test_second_mac_failure_also_needs_proof(self):
        self.jobs.append(dict(self.jobs[3], id=5, name='Compose ARM64 iOS Simulator', runner_id=9))
        self.check()

    def test_no_retry_after_ambiguous_write(self):
        self.post.side_effect = TimeoutError
        with self.assertRaises(TimeoutError):
            self.check()
        self.post.assert_called_once()


if __name__ == '__main__':
    unittest.main()
