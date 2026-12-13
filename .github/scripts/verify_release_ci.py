# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Start and verify release CI. Only ci-full.yml on main can issue a verdict."""

import argparse
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path


WORKFLOW = '.github/workflows/ci-full.yml'
DISCOVERY_TIMEOUT = 15 * 60
RUN_TIMEOUT = 330 * 60
POLL_INTERVAL = 45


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


def require_on_main(get, commit):
    sha(commit)
    main = sha(get('git/ref/heads/main')['object']['sha'])
    if commit != main:
        comparison = get(f'compare/{commit}...{main}?per_page=1')
        require(comparison['merge_base_commit']['sha'] == commit, 'Target not on main')
    return main


def full_runs_path(get, commit):
    workflow = get('actions/workflows/ci-full.yml')
    require(workflow['path'] == WORKFLOW, 'Unexpected Full workflow')
    workflow_id = workflow['id']
    return workflow_id, f'actions/workflows/{workflow_id}/runs?branch=main&head_sha={commit}'


def latest_run(get, repo, repo_id, commit, workflow_id, path):
    runs = records(get, path, 'workflow_runs')
    if not runs:
        return None
    # Never filter by conclusion: a newer pending or failed run supersedes green.
    run = max(runs, key=lambda row: row['run_number'])
    for field in ('repository', 'head_repository'):
        require(run[field]['id'] == repo_id and run[field]['full_name'] == repo,
                'Wrong Full CI repository')
    paths = (WORKFLOW, WORKFLOW + '@main', WORKFLOW + '@refs/heads/main')
    require(run['workflow_id'] == workflow_id and run['path'] in paths
            and run['head_branch'] == 'main' and run['head_sha'] == commit
            and run['event'] in ('schedule', 'workflow_dispatch'), 'Wrong Full CI provenance')
    return run


def dispatch_for_tag(get, post, repo, repo_id, commit):
    main = require_on_main(get, commit)
    workflow_id, path = full_runs_path(get, commit)
    run = latest_run(get, repo, repo_id, commit, workflow_id, path)
    if run is not None:
        print(f"Full CI already exists for {commit}: run {run['id']}")
        return
    require(main == commit, 'Cannot dispatch Full CI: release commit is no longer the main tip')
    post(f'actions/workflows/{workflow_id}/dispatches',
         {'ref': 'main', 'inputs': {'expected_sha': commit}})
    print(f'Dispatched Full CI on main for {commit}')


def wait_for_full_run(get, repo, repo_id, commit):
    require_on_main(get, commit)
    workflow_id, path = full_runs_path(get, commit)
    start = time.monotonic()
    seen = None
    while True:
        run = latest_run(get, repo, repo_id, commit, workflow_id, path)
        elapsed = time.monotonic() - start
        if run is None:
            require(elapsed < DISCOVERY_TIMEOUT, f'No automatic Full CI appeared for {commit}')
        else:
            if run['status'] == 'completed':
                return
            state = (run['id'], run['run_attempt'], run['status'])
            if state != seen:
                print(f'Waiting for Full CI {state[0]}/{state[1]} ({state[2]})', flush=True)
                seen = state
        require(elapsed < RUN_TIMEOUT, f'Timed out waiting for Full CI for {commit}')
        time.sleep(POLL_INTERVAL)


def verify(get, repo, repo_id, commit):
    require_on_main(get, commit)
    workflow_id, path = full_runs_path(get, commit)
    run = latest_run(get, repo, repo_id, commit, workflow_id, path)
    require(run is not None, f'No Full CI for {commit}')
    run_id, attempt = run['id'], run['run_attempt']
    require(successful(run), f'Latest Full CI {run_id}/{attempt} did not succeed')
    jobs = records(get, f'actions/runs/{run_id}/attempts/{attempt}/jobs', 'jobs')
    verdicts = [job for job in jobs if job['name'] == 'Full CI verdict']
    require(len(verdicts) == 1, 'Expected exactly one Full CI verdict')
    job = verdicts[0]
    require(job['run_id'] == run_id and job['run_attempt'] == attempt and
            job['head_sha'] == commit and successful(job), 'Invalid Full CI verdict')
    # Pagination can span a rerun or a new dispatch. Do not mix snapshots.
    latest = latest_run(get, repo, repo_id, commit, workflow_id, path)
    require(latest is not None and latest['id'] == run_id and latest['run_attempt'] == attempt
            and successful(latest),
            'Full CI changed while verifying the verdict')
    print(f'Full CI passed for {commit}: run {run_id}, attempt {attempt}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--dispatch', action='store_true')
    mode.add_argument('--wait', action='store_true')
    args = parser.parse_args()
    repo = os.environ['GITHUB_REPOSITORY']
    repo_id = int(os.environ['GITHUB_REPOSITORY_ID'])

    def get(path):
        return json.loads(subprocess.check_output(
            ['gh', 'api', '--method', 'GET', f'repos/{repo}/{path}']))

    def post(path, body):
        subprocess.run(['gh', 'api', '--method', 'POST', f'repos/{repo}/{path}', '--input', '-'],
                       input=json.dumps(body), text=True, check=True, stdout=subprocess.DEVNULL)

    payload = json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_text())
    event = os.environ['GITHUB_EVENT_NAME']
    ref = os.environ['GITHUB_REF']
    event_sha = os.environ['GITHUB_SHA']
    commit = target(get, event, ref, event_sha, payload)
    if args.dispatch:
        require(event == 'push', 'Dispatch requires a release tag push')
        dispatch_for_tag(get, post, repo, repo_id, commit)
        return
    if args.wait and event == 'push':
        wait_for_full_run(get, repo, repo_id, commit)
        require(target(get, event, ref, event_sha, payload) == commit,
                'Release tag moved while waiting for Full CI')
    verify(get, repo, repo_id, commit)


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        sys.exit(f'Release preflight failed: {error}')
