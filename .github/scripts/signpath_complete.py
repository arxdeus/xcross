# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Resume release runs whose SignPath request has completed.

The webhook body does not reach GitHub Actions, so look up the runs that still
miss their signed archives and ask SignPath once about each. Re-running a job of
the original run keeps its tag, commit, outputs and artifacts.
"""

import json
import os
import re
import subprocess
from contextlib import closing
from datetime import datetime, timedelta, timezone
from http.client import HTTPSConnection
from uuid import UUID

RELEASE = '.github/workflows/release.yml'
STATUS = 'Check signing status'
VERIFY = 'Verify Windows signatures'
REPLACE = 'Replace Windows archives and checksums'
MARKER = re.compile(r'signpath-request-([0-9a-fA-F-]{36})')


def gh(method, path):
    data = subprocess.check_output(
        ['gh', 'api', '--method', method, f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}"], timeout=45)
    return json.loads(data) if data.strip() else None


def listing(path, key):
    data = gh('GET', path + 'per_page=100')
    if data['total_count'] != len(data[key]):
        raise RuntimeError(f'Incomplete listing of {key}')
    return data[key]


def signing_status(request):
    org = UUID(os.environ['SIGNPATH_ORGANIZATION_ID'])
    with closing(HTTPSConnection('app.signpath.io', timeout=30)) as connection:
        connection.request('GET', f'/Api/v1/{org}/SigningRequests/{request}/Status',
                           headers={'Authorization': 'Bearer ' + os.environ['SIGNPATH_API_TOKEN']})
        response = connection.getresponse()
        if response.status != 200:
            raise RuntimeError(f'SignPath returned HTTP {response.status}')
        data = json.load(response)
    if UUID(data['signingRequestId']) != request:
        raise ValueError('SignPath answered for another request')
    return data['status']


def pending_job(run, jobs, after_release):
    """Return the job to re-run, or None if this run needs nothing."""
    if (run['status'] != 'completed' or run['path'].split('@')[0] != RELEASE
            or run['head_repository']['full_name'] != os.environ['GITHUB_REPOSITORY']):
        return None
    if run['event'] == 'push' and re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', run['head_branch']):
        last = REPLACE
    elif run['event'] == 'workflow_dispatch' and run['head_branch'] == 'main':
        last = VERIFY
    else:
        return None
    jobs = {job['name']: job for job in jobs}
    if not all(name in jobs for name in (STATUS, VERIFY, last)):
        return None
    status, verify = jobs[STATUS], jobs[VERIFY]
    if status['conclusion'] not in ('success', 'failure') or jobs[last]['conclusion'] == 'success':
        return None
    # A finished release may trigger itself only while it was still waiting for
    # approval. Otherwise a broken signature would re-run forever.
    if after_release and (status['conclusion'], verify['conclusion']) != ('success', 'skipped'):
        return None
    return status['id']


def request_of(artifacts):
    found = [(a['created_at'], MARKER.fullmatch(a['name'])) for a in artifacts]
    found = [(created, match[1]) for created, match in found if match]
    return UUID(max(found)[1]) if found else None


def main():
    after_release = os.environ.get('TRIGGER', '').split('@')[0] == RELEASE
    # GitHub refuses to re-run anything older than 30 days.
    since = (datetime.now(timezone.utc) - timedelta(days=30)).strftime('%Y-%m-%dT%H:%M:%SZ')
    for run in listing(f'actions/workflows/release.yml/runs?status=completed&created=%3E{since}&', 'workflow_runs'):
        path = f"actions/runs/{run['id']}"
        # Cheap check first: listing the jobs of a release takes seconds.
        request = request_of(listing(path + '/artifacts?', 'artifacts'))
        job = request and pending_job(run, listing(path + '/jobs?filter=latest&', 'jobs'), after_release)
        if not job:
            continue
        status = signing_status(request)
        print(f"{run['head_branch']} (run {run['id']}): {status}")
        if status == 'Completed':
            gh('POST', f'actions/jobs/{job}/rerun')


if __name__ == '__main__':
    main()
