# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import io
import json
import os
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import signpath_complete as target

ORG = '12345678-1234-1234-1234-123456789abc'
REQUEST = '87654321-4321-4321-4321-123456789abc'
OLD = '00000000-4321-4321-4321-123456789abc'


class CompleteTest(unittest.TestCase):
    def setUp(self):
        self.run_info = dict(id=7, status='completed', event='push', head_branch='v1.2.3',
                             path=target.RELEASE, head_repository={'full_name': 'a/b'})
        self.jobs = {target.STATUS: 'success', target.VERIFY: 'skipped', target.REPLACE: 'skipped'}
        self.artifacts = [dict(name='signpath-request-' + REQUEST, created_at='2026-01-02T00:00:00Z'),
                          dict(name='signpath-request-' + OLD, created_at='2026-01-01T00:00:00Z'),
                          dict(name='signpath-unsigned-windows', created_at='2026-01-03T00:00:00Z')]
        self.state = 'Completed'
        self.answer = REQUEST
        self.http = 200
        self.hidden = 0
        env = patch.dict(os.environ, GITHUB_REPOSITORY='a/b', SIGNPATH_ORGANIZATION_ID=ORG,
                         SIGNPATH_API_TOKEN='test', TRIGGER='dynamic/pages/pages-build-deployment')
        network = patch.object(target, 'HTTPSConnection')
        gh = patch.object(target.subprocess, 'check_output', self.gh)
        for mock in (env, gh):
            mock.start()
            self.addCleanup(mock.stop)
        self.network = network.start()
        self.addCleanup(network.stop)

    def gh(self, command, timeout):
        method, path = command[3:]
        path = path.removeprefix('repos/a/b/')
        if method == 'POST':
            self.reruns.append(path)
            return b''
        if path.startswith('actions/workflows/release.yml/runs?status=completed&created=%3E'):
            data = {'workflow_runs': [self.run_info]}
        elif path.startswith('actions/runs/7/jobs?'):
            data = {'jobs': [dict(id=i, name=name, conclusion=result)
                             for i, (name, result) in enumerate(self.jobs.items(), 100)]}
        else:
            self.assertTrue(path.startswith('actions/runs/7/artifacts?'))
            data = {'artifacts': self.artifacts}
        items, = data.values()
        return json.dumps(dict(data, total_count=len(items) + self.hidden)).encode()

    def resume(self):
        self.reruns = []
        self.network.reset_mock()
        reply = io.BytesIO(json.dumps({'signingRequestId': self.answer, 'status': self.state}).encode())
        reply.status = self.http
        self.network.return_value.getresponse.return_value = reply
        with redirect_stdout(io.StringIO()):
            target.main()
        return self.reruns

    def test_approved_release_resumes_in_the_original_run(self):
        self.assertEqual(self.resume(), ['actions/jobs/100/rerun'])
        self.network.assert_called_once_with('app.signpath.io', timeout=30)
        self.network.return_value.request.assert_called_once_with(
            'GET', f'/Api/v1/{ORG}/SigningRequests/{REQUEST}/Status', headers={'Authorization': 'Bearer test'})

    def test_other_states_change_nothing(self):
        for self.state in ('WaitingForApproval', 'InProgress', 'Denied', 'Failed', 'Canceled'):
            with self.subTest(state=self.state):
                self.assertEqual(self.resume(), [])

    def test_finished_or_foreign_runs_never_reach_signpath(self):
        cases = [(self.jobs, {target.VERIFY: 'success', target.REPLACE: 'success'}),
                 (self.jobs, {target.STATUS: 'skipped'}),
                 (self.run_info, dict(status='in_progress')), (self.run_info, dict(head_branch='main')),
                 (self.run_info, dict(event='pull_request')), (self.run_info, dict(path='.github/workflows/x.yml')),
                 (self.run_info, dict(head_repository={'full_name': 'fork/b'}))]
        for data, change in cases:
            with self.subTest(change=change), patch.dict(data, change):
                self.assertEqual(self.resume(), [])
                self.network.assert_not_called()
        self.artifacts = self.artifacts[2:]
        self.assertEqual(self.resume(), [])
        self.network.assert_not_called()

    def test_manual_test_signing_ends_with_verification(self):
        self.run_info.update(event='workflow_dispatch', head_branch='main')
        self.assertEqual(self.resume(), ['actions/jobs/100/rerun'])
        self.jobs[target.VERIFY] = 'success'
        self.assertEqual(self.resume(), [])

    def test_failed_replacement_retries_on_events_but_not_on_itself(self):
        self.jobs.update({target.VERIFY: 'success', target.REPLACE: 'failure'})
        self.assertEqual(self.resume(), ['actions/jobs/100/rerun'])
        os.environ['TRIGGER'] = target.RELEASE
        self.assertEqual(self.resume(), [])

    def test_approval_during_the_release_is_caught_when_it_ends(self):
        os.environ['TRIGGER'] = target.RELEASE
        self.assertEqual(self.resume(), ['actions/jobs/100/rerun'])
        self.jobs[target.STATUS] = 'failure'
        self.assertEqual(self.resume(), [])

    def test_truncated_listing_fails(self):
        self.hidden = 1
        with self.assertRaisesRegex(RuntimeError, 'Incomplete'):
            self.resume()
        self.assertEqual(self.reruns, [])

    def test_bad_signpath_answers_fail(self):
        self.answer = OLD
        with self.assertRaises(ValueError):
            self.resume()
        self.http = 401
        with self.assertRaises(RuntimeError):
            self.resume()
        self.assertEqual(self.reruns, [])


if __name__ == '__main__':
    unittest.main()
