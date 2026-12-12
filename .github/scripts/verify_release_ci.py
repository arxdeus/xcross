# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Read-only release gate. Only ci-full.yml on main can issue a verdict."""

import json
import os
import re
import subprocess
import sys
from pathlib import Path


WORKFLOW = '.github/workflows/ci-full.yml'


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def sha(value):
    require(re.fullmatch('[0-9a-f]{40}', value), 'Expected a full SHA')
    return value


def target(get, event, ref, event_sha, payload):
    sha(event_sha)
    if event == 'workflow_dispatch':
        require(ref == 'refs/heads/main', 'Dry-run only on main')
        return event_sha
    require(event == 'push' and payload['deleted'] is False and
            re.fullmatch(r'refs/tags/v[0-9]+\.[0-9]+\.[0-9]+', ref),
            'Expected a release tag push')
    live = get('git/ref/' + ref.removeprefix('refs/'))
    require(live['ref'] == ref, 'Unexpected ref')
    obj = live['object']
    tip = sha(obj['sha'])
    for _ in range(10):
        if obj['type'] == 'commit':
            commit = sha(obj['sha'])
            # Annotated pushes can describe the tag object or peeled commit.
            require(event_sha in (tip, commit) and payload['after'] in (tip, commit),
                    'Release tag moved or does not match the push')
            return commit
        require(obj['type'] == 'tag', 'Not a commit or annotated tag')
        obj = get('git/tags/' + sha(obj['sha']))['object']
    raise ValueError('Too many nested tags')


def records(get, path, key):
    rows = []
    separator = '&' if '?' in path else '?'
    for page in range(1, 11):
        response = get(f'{path}{separator}per_page=100&page={page}')
        rows.extend(response[key])
        if len(rows) == response['total_count']:
            require(len({row['id'] for row in rows}) == len(rows), 'Duplicate REST records')
            return rows
        if len(response[key]) != 100:
            break
    raise ValueError('Incomplete REST results')


def successful(record):
    return record['status'] == 'completed' and record['conclusion'] == 'success'


def verify(get, repo, repo_id, commit):
    sha(commit)
    main = sha(get('git/ref/heads/main')['object']['sha'])
    if commit != main:
        comparison = get(f'compare/{commit}...{main}?per_page=1')
        require(comparison['merge_base_commit']['sha'] == commit, 'Target not on main')

    workflow = get('actions/workflows/ci-full.yml')
    require(workflow['path'] == WORKFLOW, 'Unexpected Full workflow')
    path = f"actions/workflows/{workflow['id']}/runs?branch=main&head_sha={commit}"
    runs = records(get, path, 'workflow_runs')
    require(runs, f'No Full CI for {commit}. Run ci-full.yml on main before tagging.')
    # Never filter by conclusion: a newer pending or failed run supersedes green.
    run = max(runs, key=lambda row: row['run_number'])
    for field in ('repository', 'head_repository'):
        require(run[field]['id'] == repo_id and run[field]['full_name'] == repo,
                'Wrong Full CI repository')
    paths = (WORKFLOW, WORKFLOW + '@main', WORKFLOW + '@refs/heads/main')
    require(run['workflow_id'] == workflow['id'] and run['path'] in paths
            and run['head_branch'] == 'main' and run['head_sha'] == commit
            and run['event'] in ('schedule', 'workflow_dispatch'), 'Wrong Full CI provenance')
    run_id, attempt = run['id'], run['run_attempt']
    require(successful(run), f'Latest Full CI {run_id}/{attempt} did not succeed')
    jobs = records(get, f'actions/runs/{run_id}/attempts/{attempt}/jobs', 'jobs')
    verdicts = [job for job in jobs if job['name'] == 'Full CI verdict']
    require(len(verdicts) == 1, 'Expected exactly one Full CI verdict')
    job = verdicts[0]
    require(job['run_id'] == run_id and job['run_attempt'] == attempt and
            job['head_sha'] == commit and successful(job), 'Invalid Full CI verdict')
    # Pagination can span a rerun or a new dispatch. Do not mix snapshots.
    latest = max(records(get, path, 'workflow_runs'), key=lambda row: row['run_number'])
    require(latest['id'] == run_id and latest['run_attempt'] == attempt and successful(latest),
            'Full CI changed while verifying the verdict')
    print(f'Full CI passed for {commit}: run {run_id}, attempt {attempt}')


def main():
    repo = os.environ['GITHUB_REPOSITORY']

    def get(path):
        return json.loads(subprocess.check_output(
            ['gh', 'api', '--method', 'GET', f'repos/{repo}/{path}']))

    payload = json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_text())
    commit = target(get, os.environ['GITHUB_EVENT_NAME'], os.environ['GITHUB_REF'],
                    os.environ['GITHUB_SHA'], payload)
    verify(get, repo, int(os.environ['GITHUB_REPOSITORY_ID']), commit)


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        sys.exit(f'Release preflight failed: {error}')
