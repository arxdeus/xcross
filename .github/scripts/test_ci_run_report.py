# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import json
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ci_run_report as ci


class ReportTest(unittest.TestCase):
    def setUp(self):
        self.job = dict(id=11, name='mac', status='completed', conclusion='cancelled',
                        runner_id=0, steps=[], created_at='2026-01-01T01:00:00Z',
                        started_at='2026-01-01T02:00:00Z', completed_at='2026-01-01T02:02:30Z')
        ref = dict(number=4, head={'sha': 'abc'}, base={'sha': 'def', 'ref': 'main'})
        self.run = dict(event='pull_request', run_attempt=1, status='completed',
                        head_sha='abc', pull_requests=[ref])
        self.pr = dict(ref, state='open', draft=False)
        self.message = 'The job was not acquired by Runner of type hosted even after multiple attempts'
        self.jobs = [self.job]
        self.reruns = []

    def api(self, args, text):
        self.assertEqual(args[:-1], ['gh', 'api', '--method', 'GET'])
        fixtures = {
            'actions/runs/42': self.run,
            'actions/runs/42/attempts/1/jobs?per_page=100&page=1': {'jobs': self.jobs},
            'actions/runs/42/attempts/2/jobs?per_page=100&page=1': {'jobs': self.reruns},
            'pulls/4': self.pr,
            'check-runs/11/annotations?per_page=100&page=1': [{'message': self.message}],
        }
        return json.dumps(fixtures[args[-1].removeprefix('repos/o/r/')])

    def row(self, attempt=None):
        with patch.object(ci.subprocess, 'check_output', self.api):
            return ci.report('o/r', 42, attempt)['jobs'][0]

    def test_manual_only(self):
        row = self.row()
        self.assertEqual(row['diagnosis'], 'infra: runner_unavailable')
        self.assertIsNone(row['queue_seconds'])
        self.assertIsNone(row['active_minutes'])
        self.assertTrue(row['eligible_retry'])
        self.assertIn('--job 11', row['manual_guidance'])

    def test_exact_evidence(self):
        for change in (dict(steps=[{'name': 'setup'}]), dict(runner_id=None),
                       dict(runner_id=7), dict(steps=None)):
            self.jobs = [dict(self.job, **change)]
            self.assertEqual(self.row()['diagnosis'], 'cancelled')
        self.jobs = [self.job]
        self.message += ' extra'
        self.assertEqual(self.row()['diagnosis'], 'cancelled')

    def test_test_failure_and_missing_input(self):
        self.job.update(runner_id=7, conclusion='failure',
                        steps=[dict(name='test', conclusion='failure')])
        row = self.row()
        self.assertEqual(row['queue_seconds'], 3600)
        self.assertEqual(row['active_minutes'], 2.5)
        self.assertEqual(row['failed_steps'], ['test'])
        self.assertEqual(row['diagnosis'], 'failure')
        self.assertFalse(row['eligible_retry'])
        self.message = 'Unable to download artifact(s): Artifact not found for name: app'
        self.assertEqual(self.row()['diagnosis'], 'blocked_by: missing_artifact')
        self.assertFalse(self.row()['eligible_retry'])

    def test_current_pr_only(self):
        for change in (dict(state='closed'), dict(draft=True), dict(head={'sha': 'new'}),
                       dict(base={'sha': 'new', 'ref': 'main'})):
            with patch.dict(self.pr, change):
                self.assertFalse(self.row()['eligible_retry'])
        for change in (dict(status='in_progress'), dict(event='push'), dict(pull_requests=[])):
            with patch.dict(self.run, change):
                self.assertFalse(self.row()['eligible_retry'])

    def test_partial_rerun_budget(self):
        self.run['run_attempt'] = 2
        self.reruns = [dict(self.job, name='linux')]
        self.assertTrue(self.row(1)['eligible_retry'])
        self.reruns = [self.job]
        self.assertFalse(self.row(1)['eligible_retry'])
        self.assertFalse(self.row()['eligible_retry'])

    def test_ambiguous_names(self):
        self.jobs *= 2
        self.assertFalse(self.row()['eligible_retry'])

    def test_pagination(self):
        with patch.object(ci, 'get', side_effect=[{'jobs': [1]*100}, {'jobs': [2]}]):
            self.assertEqual(list(ci.pages('jobs', 'jobs')), [1]*100 + [2])


if __name__ == '__main__':
    unittest.main()
