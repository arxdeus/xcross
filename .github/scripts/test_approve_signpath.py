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

import approve_signpath as target

ORG = '12345678-1234-1234-1234-123456789abc'
REQUEST = '87654321-4321-4321-4321-123456789abc'
SHA = 'a' * 40


class ApproveTest(unittest.TestCase):
    def setUp(self):
        self.request = dict(projectSlug='xcross', signingPolicySlug='release-signing',
                            parameters={'version': '1.2.3'}, origin={'repositoryData': {'commitId': SHA}})
        self.statuses = ['InProgress', 'WaitingForApproval', 'WaitingForApproval', 'InProgress', 'Completed']
        self.http = {}
        self.calls = []
        for mock in (patch.dict(os.environ, GITHUB_EVENT_NAME='push', GITHUB_REF_NAME='v1.2.3',
                                GITHUB_SHA=SHA, SIGNPATH_ORGANIZATION_ID=ORG,
                                REQUEST_ID=REQUEST, SIGNPATH_APPROVER_TOKEN='test'),
                     patch.object(target.time, 'sleep'),
                     patch.object(target, 'HTTPSConnection', self.connect)):
            mock.start()
            self.addCleanup(mock.stop)

    def connect(self, host, timeout):
        self.assertEqual(host, 'app.signpath.io')
        return self

    def close(self):
        pass

    def request_(self, method, path, headers):
        self.assertEqual(headers['Authorization'], 'Bearer test')
        self.path = path.removeprefix(f'/Api/v1/{ORG}/SigningRequests/{REQUEST}')
        self.calls.append((method, self.path))

    def getresponse(self):
        method, path = self.calls[-1]
        if path == '/Status':
            status = self.statuses.pop(0) if len(self.statuses) > 1 else self.statuses[0]
            body = json.dumps({'status': status})
        else:
            body = '' if method == 'POST' else json.dumps(self.data)
        reply = io.BytesIO(body.encode())
        reply.status = self.http.get(path, 204 if method == 'POST' else 200)
        return reply

    def run_main(self, **changes):
        self.data = dict(self.request, **changes)
        self.calls = []
        # HTTPSConnection.request shares its name with the fixture above.
        with patch.object(self, 'request', self.request_), redirect_stdout(io.StringIO()):
            target.main()

    def approvals(self):
        return self.calls.count(('POST', '/Approve'))

    def test_approves_once_and_waits_for_the_signature(self):
        self.run_main()
        self.assertEqual(self.approvals(), 1)
        self.assertEqual(self.statuses, ['Completed'])

    def test_accepts_200_on_approve(self):
        self.http['/Approve'] = 200
        self.run_main()
        self.assertEqual(self.approvals(), 1)

    def test_already_signed_or_no_approval_needed(self):
        self.statuses = ['InProgress', 'Completed']
        self.run_main()
        self.assertEqual(self.approvals(), 0)

    def test_wrong_request_is_never_approved(self):
        for changes in (dict(projectSlug='other'), dict(signingPolicySlug='test-signing'), dict(parameters=None),
                        dict(parameters={'version': '1.2.4'}), dict(origin=None),
                        dict(origin={'repositoryData': {'commitId': 'b' * 40}})):
            with self.subTest(changes=changes), self.assertRaisesRegex(ValueError, 'Unexpected SignPath'):
                self.run_main(**changes)
            self.assertEqual(self.approvals(), 0)

    def test_unexpected_event_is_rejected(self):
        os.environ['GITHUB_EVENT_NAME'] = 'pull_request'
        with self.assertRaisesRegex(ValueError, 'Unexpected GitHub event'):
            self.run_main()
        self.assertEqual(self.approvals(), 0)

    def test_manual_run_uses_the_test_policy(self):
        os.environ.update(GITHUB_EVENT_NAME='workflow_dispatch', GITHUB_REF_NAME='main')
        self.run_main(signingPolicySlug='test-signing', parameters={'version': 'unreleased'})

    def test_final_failures_and_timeouts(self):
        for status in ('Denied', 'Failed', 'Canceled', 'Unknown'):
            self.statuses = [status]
            with self.subTest(status=status), self.assertRaisesRegex(RuntimeError, status):
                self.run_main()
        self.statuses = ['InProgress']
        with self.assertRaisesRegex(RuntimeError, 'in time'):
            self.run_main()

    def test_refused_token(self):
        self.http['/Approve'] = 403
        with self.assertRaisesRegex(RuntimeError, 'HTTP 403'):
            self.run_main()
        os.environ['SIGNPATH_APPROVER_TOKEN'] = ' '
        with self.assertRaisesRegex(ValueError, 'Missing'):
            self.run_main()


if __name__ == '__main__':
    unittest.main()
