# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Cancel only attempts proven to be blocked by hosted macOS allocation."""

import json
import os
import re
import subprocess
import time

from integration_verdict import LINUX_HOST, MAC_JOBS, RunJobs, api

HOLD = 'Hold for macOS outage cancellation'
REPORT = 'Report verified runner outage'
WORKFLOWS = {
    '.github/workflows/integration.yml': ('Integration Tests', ''),
    '.github/workflows/ci-full.yml': ('Full CI', 'Integration / '),
    '.github/workflows/release.yml': ('Release xcross', 'Full CI / Integration / '),
}
POLL_SECONDS = 75
WATCH_SECONDS = 5 * 60 * 60


def positive_int(value):
    return type(value) is int and value > 0


def get_one(path, fetch):
    pages = fetch(path)
    if len(pages) != 1 or not isinstance(pages[0], dict):
        raise RuntimeError('Expected one GitHub API object')
    return pages[0]


def same_repository(value, repo):
    return bool(value) and value.get('id') == repo['id'] and value.get('full_name') == repo['full_name']


def trusted_trigger(event, repository, fetch):
    repo = event['repository']
    run = event['workflow_run']
    path = run['path']
    if (event['action'] != 'in_progress' or repo['full_name'] != repository
            or repo['default_branch'] != 'main' or not positive_int(repo['id'])
            or not same_repository(run.get('repository'), repo) or path not in WORKFLOWS
            or not same_repository(run.get('head_repository'), repo)
            or not all(positive_int(run[key]) for key in ('id', 'workflow_id', 'run_attempt'))
            or not re.fullmatch(r'[0-9a-f]{40}', run['head_sha'])):
        return False
    name, _ = WORKFLOWS[path]
    filename = path.rsplit('/', 1)[-1]
    workflow = get_one(f'actions/workflows/{filename}', fetch)
    return (workflow.get('id') == run['workflow_id'] and workflow.get('path') == path
            and workflow.get('name') == name)


def live_attempt(live, trigger, repo):
    return (live.get('conclusion', '') is None
            and same_repository(live.get('repository'), repo)
            and same_repository(live.get('head_repository'), repo)
            and all(live.get(key) == trigger[key] for key in
                    ('id', 'workflow_id', 'path', 'run_attempt', 'head_sha', 'event')))


def can_cancel(run_jobs, prefix):
    jobs = run_jobs.jobs
    ids = set()
    for job in jobs:
        if (not positive_int(job['id']) or job['id'] in ids
                or job['run_id'] != run_jobs.run_id or job['head_sha'] != run_jobs.head_sha
                or not positive_int(job['run_attempt']) or job['run_attempt'] > run_jobs.attempt):
            return False
        ids.add(job['id'])

    holds = [job for job in jobs if job['name'] == HOLD]
    if len(holds) != 1:
        return False
    hold = holds[0]
    if (hold['status'] != 'in_progress' or hold.get('conclusion', '') is not None
            or hold['run_attempt'] != run_jobs.attempt):
        return False
    reports = [step for step in hold['steps'] if step['name'] == REPORT]
    if (len(reports) != 1 or reports[0]['status'] != 'completed'
            or reports[0]['conclusion'] != 'success'):
        return False

    allowed = {prefix + name: dep for dep, (name, _) in MAC_JOBS.items()}
    blocked = []
    for job in jobs:
        if job is hold:
            continue
        if job['status'] != 'completed':
            return False
        if job['conclusion'] in ('success', 'skipped'):
            continue
        dep = allowed.get(job['name'])
        if not dep or job['run_attempt'] != run_jobs.attempt:
            return False
        blocked.append(dep)
    if 'native-host' in blocked:
        linux = run_jobs.completed(LINUX_HOST)
        if linux.get('name') != prefix + LINUX_HOST or linux.get('conclusion') != 'success':
            return False
    return bool(blocked) and all(run_jobs.unavailable(dep) for dep in blocked)


def watch(event, repository, cancel, fetch=api, monotonic=time.monotonic, sleep=time.sleep):
    if not trusted_trigger(event, repository, fetch):
        print('Ignoring unexpected workflow_run metadata.')
        return False
    run = event['workflow_run']
    repo = event['repository']
    path = f"actions/runs/{run['id']}"
    _, prefix = WORKFLOWS[run['path']]
    deadline = monotonic() + WATCH_SECONDS
    while monotonic() < deadline:
        try:
            live = get_one(path, fetch)
            if not live_attempt(live, run, repo):
                print('Original workflow attempt ended or changed. No cancellation requested.')
                return False
            status = live.get('status')
            if status not in ('in_progress', 'queued', 'requested', 'waiting', 'pending'):
                print('Original workflow attempt is no longer active. No cancellation requested.')
                return False
            jobs = RunJobs(run['id'], run['run_attempt'], run['head_sha'], fetch)
            if status == 'in_progress' and can_cancel(jobs, prefix):
                # Cancellation is not attempt-scoped. Recheck the live attempt after
                # jobs and annotations; never retry the write if the result is ambiguous.
                live = get_one(path, fetch)
                if not live_attempt(live, run, repo) or live.get('status') != 'in_progress':
                    return False
                break
        except (RuntimeError, subprocess.SubprocessError):
            print('Could not verify the current attempt; will retry the read.')
        sleep(min(POLL_SECONDS, max(0, deadline - monotonic())))
    else:
        print('No verified macOS outage was ready before the watch deadline.')
        return False
    cancel(path + '/cancel')
    print(f"Requested cancellation of verified outage in run {run['id']} attempt {run['run_attempt']}.")
    return True


def main():
    repo = os.environ['GITHUB_REPOSITORY']
    with open(os.environ['GITHUB_EVENT_PATH'], encoding='utf-8') as event_file:
        event = json.load(event_file)

    def cancel(path):
        subprocess.run(['gh', 'api', '--method', 'POST', f'repos/{repo}/{path}'],
                       check=True, timeout=30)

    watch(event, repo, cancel)


if __name__ == '__main__':
    main()
