# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Wait until a person approves this run's SignPath request and it is signed.

Only reads from SignPath. Refuses to ask for an approval unless the signing
request matches this repository commit, policy, and version.
"""

import json
import os
import time
from contextlib import closing
from http.client import HTTPException, HTTPSConnection
from uuid import UUID

# Keep below the timeout of the sign-windows job in release.yml.
TIMEOUT, DELAY = 5 * 60 * 60, 30


class Unavailable(Exception):
    """SignPath cannot answer right now."""


def signpath(path=''):
    org = UUID(os.environ['SIGNPATH_ORGANIZATION_ID'])
    request = UUID(os.environ['REQUEST_ID'])
    try:
        # Fixed origin, no redirects.
        with closing(HTTPSConnection('app.signpath.io', timeout=30)) as connection:
            connection.request('GET', f'/Api/v1/{org}/SigningRequests/{request}{path}',
                               headers={'Authorization': 'Bearer ' + os.environ['SIGNPATH_API_TOKEN']})
            response = connection.getresponse()
            status, body = response.status, response.read()
    except (OSError, HTTPException) as error:
        raise Unavailable(f'SignPath is unreachable: {error}') from error
    if status == 429 or status >= 500:
        raise Unavailable(f'SignPath returned HTTP {status}')
    if status != 200:
        raise RuntimeError(f'SignPath returned HTTP {status} for {path or "request"}')
    return json.loads(body)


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


def ask_for_approval():
    message = f'Approve the signing request in SignPath: {os.environ["REQUEST_URL"]}'
    print(f'::notice title=Waiting for manual approval::{message}', flush=True)
    with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as summary:
        summary.write(message + '\n')


def main():
    if not os.environ['SIGNPATH_API_TOKEN'].strip():
        raise ValueError('Missing SIGNPATH_API_TOKEN')
    deadline = time.monotonic() + TIMEOUT
    checked = asked = False
    while time.monotonic() < deadline:
        try:
            if not checked:
                check(signpath())
                checked = True
            status = signpath('/Status')['status']
        except Unavailable as error:
            print(f'{error}. Trying again.', flush=True)
        else:
            if status == 'Completed':
                print('Signed.')
                return
            if status not in ('WaitingForApproval', 'InProgress'):
                raise RuntimeError(f'SignPath request is {status}')
            if status == 'WaitingForApproval' and not asked:
                ask_for_approval()
                asked = True
        time.sleep(DELAY)
    raise RuntimeError('The SignPath request was not approved and signed in time')


if __name__ == '__main__':
    main()
