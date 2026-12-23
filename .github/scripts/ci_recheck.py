# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Recheck only first attempts failed solely by hosted macOS allocation."""

import json
import os
import re
import subprocess

from integration_verdict import LINUX_HOST, MAC_JOBS, RunJobs, api

WORKFLOWS = {
    '.github/workflows/integration.yml': ('Integration Tests', ''),
    '.github/workflows/ci-full.yml': ('Full CI', 'Integration / '),
    '.github/workflows/release.yml': ('Release xcross', 'Full CI / Integration / '),
}


def positive_int(value):
    return type(value) is int and value > 0


def get_one(path, fetch):
    pages = fetch(path)
    if len(pages) != 1 or not isinstance(pages[0], dict):
        raise RuntimeError('Expected one GitHub API object')
    return pages[0]


def same_repository(value, repo):
    return bool(value) and value.get('id') == repo['id'] and value.get('full_name') == repo['full_name']


def failed_first_attempt(run, repo):
    return (run['status'] == 'completed' and run['conclusion'] == 'failure'
            and positive_int(run['run_attempt']) and run['run_attempt'] == 1
            and same_repository(run.get('repository'), repo)
            and same_repository(run.get('head_repository'), repo))


def step_result(job, name, result):
    matches = [step for step in job['steps'] if step['name'] == name]
    return (len(matches) == 1 and matches[0]['status'] == 'completed'
            and matches[0]['conclusion'] == result)


def outage_only(run_jobs, prefix):
    jobs = run_jobs.jobs
    ids = set()
    for job in jobs:
        if (not positive_int(job['id']) or job['id'] in ids or job['status'] != 'completed'
                or job['run_id'] != run_jobs.run_id or job['head_sha'] != run_jobs.head_sha
                or not positive_int(job['run_attempt']) or job['run_attempt'] != 1):
            return False
        ids.add(job['id'])

    def passed(name):
        job = run_jobs.completed(name)
        return job.get('name') == prefix + name and job.get('conclusion') == 'success'

    verdicts = ('Verdict', 'Compose verdict')
    if not all(passed(name) for name in ('Gate', *verdicts)):
        return False
    if not any(step_result(run_jobs.completed(name), 'Record skipped macOS jobs', 'success')
               for name in verdicts):
        return False

    allowed = {prefix + name: dep for dep, (name, _) in MAC_JOBS.items()}
    aggregate = prefix.removesuffix('Integration / ') + 'Full CI verdict'
    blocked = []
    for job in jobs:
        if job['conclusion'] in ('success', 'skipped'):
            continue
        if prefix and job['name'] == aggregate and job['conclusion'] == 'failure':
            if (run_jobs.completed('Full CI verdict') is not job
                    or not step_result(job, 'Require every suite for this commit', 'failure')
                    or sum(s['conclusion'] not in ('success', 'skipped') for s in job['steps']) != 1):
                return False
            continue
        dep = allowed.get(job['name'])
        if not dep or (dep == 'native-host' and not passed(LINUX_HOST)):
            return False
        blocked.append(dep)
    return bool(blocked) and all(run_jobs.unavailable(dep) for dep in blocked)


def recheck(event, repository, post, fetch=api):
    repo, run = event['repository'], event['workflow_run']
    if (event['action'] != 'completed' or repo['full_name'] != repository
            or repo['default_branch'] != 'main' or not positive_int(repo['id'])
            or not failed_first_attempt(run, repo) or run['path'] not in WORKFLOWS
            or not all(positive_int(run[key]) for key in ('id', 'workflow_id'))
            or not re.fullmatch(r'[0-9a-f]{40}', run['head_sha'])):
        return False
    name, prefix = WORKFLOWS[run['path']]
    filename = run['path'].rsplit('/', 1)[-1]
    workflow = get_one(f'actions/workflows/{filename}', fetch)
    if (workflow['id'] != run['workflow_id'] or workflow['path'] != run['path']
            or workflow['name'] != name):
        return False
    path = f"actions/runs/{run['id']}"

    def current():
        live = get_one(path, fetch)
        return failed_first_attempt(live, repo) and all(live[key] == run[key] for key in
            ('id', 'workflow_id', 'path', 'head_sha', 'event'))

    # The write isn't attempt-scoped. Revalidate after reading annotations, never retry.
    jobs = RunJobs(run['id'], 1, run['head_sha'], fetch=fetch)
    if not current() or not outage_only(jobs, prefix) or not current():
        return False
    post(path + '/rerun-failed-jobs')
    return True


if __name__ == '__main__':
    repository = os.environ['GITHUB_REPOSITORY']
    with open(os.environ['GITHUB_EVENT_PATH'], encoding='utf-8') as event_file:
        event = json.load(event_file)

    def post(path):
        subprocess.run(['gh', 'api', '--method', 'POST', f'repos/{repository}/{path}'],
                       check=True, timeout=30)

    print('Requested failed-job rerun.' if recheck(event, repository, post) else 'No recheck needed.')
