# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Approve this workflow run's SignPath request and wait for the signature.

Refuses to approve unless the signing request matches this repository commit,
policy, and version.
"""

import json
import os
import time
from contextlib import closing
from http.client import HTTPSConnection
from uuid import UUID

ATTEMPTS, DELAY = 90, 10


def signpath(method, path=''):
    org = UUID(os.environ['SIGNPATH_ORGANIZATION_ID'])
    request = UUID(os.environ['REQUEST_ID'])
    # Fixed origin, no redirects: this token may approve signatures.
    with closing(HTTPSConnection('app.signpath.io', timeout=30)) as connection:
        connection.request(method, f'/Api/v1/{org}/SigningRequests/{request}{path}',
                           headers={'Authorization': 'Bearer ' + os.environ['SIGNPATH_APPROVER_TOKEN'],
                                    'Content-Length': '0'})
        response = connection.getresponse()
        body = response.read()
        expected = (200, 204) if method == 'POST' else (200,)
        if response.status not in expected:
            raise RuntimeError(f'SignPath returned HTTP {response.status} for {method} {path or "request"}')
        return json.loads(body) if body else None


def check(request):
    event = os.environ['GITHUB_EVENT_NAME']
    if event == 'push':
        policy = 'release-signing'
        version = os.environ['GITHUB_REF_NAME'].removeprefix('v')
    elif event == 'workflow_dispatch':
        policy = 'test-signing'
        version = 'unreleased'
    else:
        raise ValueError(f'Unexpected GitHub event: {event}')
    expected = {
        'projectSlug': 'xcross',
        'signingPolicySlug': policy,
        'version': version,
        'commit': os.environ['GITHUB_SHA'],
    }
    origin = (request.get('origin') or {}).get('repositoryData') or {}
    actual = dict(request, version=(request.get('parameters') or {}).get('version'), commit=origin.get('commitId'))
    for key, value in expected.items():
        if actual.get(key) != value:
            raise ValueError(f'Unexpected SignPath {key}: {actual.get(key)}')


def main():
    if not os.environ['SIGNPATH_APPROVER_TOKEN'].strip():
        raise ValueError('Missing SIGNPATH_APPROVER_TOKEN')
    request = signpath('GET')
    check(request)
    approved = False
    for _ in range(ATTEMPTS):
        status = signpath('GET', '/Status')['status']
        if status == 'Completed':
            print('Signed.')
            return
        if status == 'WaitingForApproval' and not approved:
            signpath('POST', '/Approve')
            approved = True
            print('Approved in SignPath.')
        elif status not in ('WaitingForApproval', 'InProgress'):
            raise RuntimeError(f'SignPath request is {status}')
        time.sleep(DELAY)
    raise RuntimeError('SignPath did not finish in time')


if __name__ == '__main__':
    main()
