# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import wait_signpath as target

ORG = '12345678-1234-1234-1234-123456789abc'
REQUEST = '87654321-4321-4321-4321-123456789abc'
URL = 'https://app.signpath.io/Web/request'
SHA = 'a' * 40


class WaitTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.summary = Path(directory.name, 'summary.md')
        self.request_data = dict(projectSlug='xcross', signingPolicySlug='release-signing',
                                 parameters={'version': '1.2.3'}, origin={'repositoryData': {'commitId': SHA}})
        self.statuses = ['InProgress', 'WaitingForApproval', 'WaitingForApproval', 'InProgress', 'Completed']
        self.replies = []
        self.now = 0
        for mock in (patch.dict(os.environ, GITHUB_EVENT_NAME='push', GITHUB_REF_NAME='v1.2.3',
                                GITHUB_SHA=SHA, SIGNPATH_ORGANIZATION_ID=ORG, REQUEST_ID=REQUEST,
                                REQUEST_URL=URL, SIGNPATH_API_TOKEN='test',
                                GITHUB_STEP_SUMMARY=str(self.summary)),
                     patch.object(target.time, 'sleep', self.sleep),
                     patch.object(target.time, 'monotonic', lambda: self.now),
                     patch.object(target, 'HTTPSConnection', self.connect)):
            mock.start()
            self.addCleanup(mock.stop)

    def sleep(self, seconds):
        self.now += seconds

    def connect(self, host, timeout):
        self.assertEqual(host, 'app.signpath.io')
        return self

    def close(self):
        pass

    def request(self, method, path, headers):
        self.assertEqual(method, 'GET')
        self.assertEqual(headers['Authorization'], 'Bearer test')
        self.path = path.removeprefix(f'/Api/v1/{ORG}/SigningRequests/{REQUEST}')
        self.assertIn(self.path, ('', '/Status'))

    def getresponse(self):
        code = self.replies.pop(0) if self.replies else 200
        if isinstance(code, Exception):
            raise code
        data = self.data
        if self.path == '/Status' and code == 200:
            data = {'status': self.statuses.pop(0) if len(self.statuses) > 1 else self.statuses[0]}
        reply = io.BytesIO(json.dumps(data).encode())
        reply.status = code
        return reply

    def run_main(self, **changes):
        self.data = dict(self.request_data, **changes)
        self.output = io.StringIO()
        with redirect_stdout(self.output):
            target.main()

    def test_asks_once_and_waits_for_a_person(self):
        self.run_main()
        self.assertEqual(self.output.getvalue().count('::notice'), 1)
        self.assertEqual(self.summary.read_text().count(URL), 1)
        self.assertEqual(self.statuses, ['Completed'])

    def test_no_approval_needed(self):
        self.statuses = ['InProgress', 'Completed']
        self.run_main()
        self.assertFalse(self.summary.exists())

    def test_wrong_request_is_never_offered_for_approval(self):
        for changes in (dict(projectSlug='other'), dict(signingPolicySlug='test-signing'), dict(parameters=None),
                        dict(parameters={'version': '1.2.4'}), dict(origin=None),
                        dict(origin={'repositoryData': {'commitId': 'b' * 40}})):
            with self.subTest(changes=changes), self.assertRaisesRegex(ValueError, 'Unexpected SignPath'):
                self.run_main(**changes)
            self.assertFalse(self.summary.exists())

    def test_unexpected_event_is_rejected(self):
        os.environ['GITHUB_EVENT_NAME'] = 'pull_request'
        with self.assertRaisesRegex(ValueError, 'Unexpected GitHub event'):
            self.run_main()

    def test_manual_run_uses_the_test_policy(self):
        os.environ.update(GITHUB_EVENT_NAME='workflow_dispatch', GITHUB_REF_NAME='main')
        self.run_main(signingPolicySlug='test-signing', parameters={'version': 'unreleased'})

    def test_final_failures(self):
        for status in ('Denied', 'Failed', 'Canceled', 'Unknown'):
            self.statuses = [status]
            with self.subTest(status=status), self.assertRaisesRegex(RuntimeError, status):
                self.run_main()

    def test_gives_up_without_an_approval(self):
        self.statuses = ['WaitingForApproval']
        with self.assertRaisesRegex(RuntimeError, 'in time'):
            self.run_main()
        self.assertEqual(self.now, target.TIMEOUT)

    def test_short_outages_do_not_end_the_wait(self):
        self.replies = [503, 200, 429, TimeoutError('timed out'), target.HTTPException('closed')]
        self.run_main()
        self.assertEqual(self.output.getvalue().count('Trying again'), 4)

    def test_refused_token(self):
        self.replies = [403]
        with self.assertRaisesRegex(RuntimeError, 'HTTP 403'):
            self.run_main()
        os.environ['SIGNPATH_API_TOKEN'] = ' '
        with self.assertRaisesRegex(ValueError, 'Missing'):
            self.run_main()


if __name__ == '__main__':
    unittest.main()
