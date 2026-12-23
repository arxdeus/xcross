# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Publish completed integration results from GitHub metadata, never build outputs."""

import json
import os
import re
import subprocess

from ci_recheck import outage_only
from integration_verdict import RunJobs

PATH = '.github/workflows/integration.yml'
CONTEXTS = ('Integration Tests', 'Compose Integration Tests')
APPROVAL = re.compile(r'Approved integration #([1-9][0-9]*) /check ([0-9a-fA-F]{40})')


def api(path, body=None):
    command = ['gh', 'api', f'repos/{os.environ["GITHUB_REPOSITORY"]}/{path}']
    if body is not None:
        command.extend(['--method', 'POST', '--input', '-'])
    return json.loads(subprocess.check_output(
        command, input=None if body is None else json.dumps(body).encode(), timeout=30))


def pages(fetch, path, key=None):
    separator = '&' if '?' in path else '?'
    page = 1
    while True:
        data = fetch(f'{path}{separator}per_page=100&page={page}')
        rows = data[key] if key else data
        yield from rows
        if len(rows) < 100:
            if key and data['total_count'] != 100 * (page - 1) + len(rows):
                raise RuntimeError('Incomplete job list')
            return
        page += 1


def target(run, repo, fetch):
    control = run['head_sha']
    if not re.fullmatch('[a-f0-9]{40}', control):
        return None
    if run['event'] == 'pull_request':
        if len(run['pull_requests']) != 1:
            return None
        link = run['pull_requests'][0]
        if (link['head']['sha'] != control or link['head']['repo']['id'] != repo['id']
                or link['base']['repo']['id'] != repo['id'] or link['base']['ref'] != 'main'
                or link['head']['ref'] != run['head_branch']):
            return None
        return link['number'], control
    if run['event'] == 'issue_comment' and run['head_branch'] == 'main':
        match = APPROVAL.fullmatch(run['display_title'])
        if match and fetch(f'compare/{control}...main')['status'] in ('ahead', 'identical'):
            return int(match[1]), match[2].lower()
    return None


def current_head(pr, number, sha, repo, run):
    head = pr['head']
    return (pr['number'] == number and pr['state'] == 'open' and pr['draft'] is False
            and pr['base']['ref'] == 'main' and pr['base']['repo']['id'] == repo['id']
            and head['sha'] == sha and head['repo'] is not None
            and (run['event'] == 'issue_comment' or
                 (head['repo']['id'] == repo['id'] and head['ref'] == run['head_branch'])))


def result(run, fetch):
    def annotations(path):
        # RunJobs expects a list of pages rather than flattened rows.
        return [list(pages(fetch, path.removesuffix('?per_page=100')))]

    run_jobs = RunJobs(run['id'], run['run_attempt'], run['head_sha'], fetch=annotations)
    run_jobs.jobs = list(pages(fetch, f"actions/runs/{run['id']}/jobs?filter=latest", 'jobs'))
    names = ('Gate', 'Verdict', 'Compose verdict')
    # Partial retries retain successful dependencies in the latest listing.
    # Only an executed verdict can tie that listing to this completion.
    current_verdict = False
    found = {}
    for job in run_jobs.jobs:
        name = job['name']
        if name not in names:
            continue
        if (name in found or job['run_id'] != run['id'] or job['head_sha'] != run['head_sha']
                or job['status'] != 'completed' or not 1 <= job['run_attempt'] <= run['run_attempt']):
            return None
        found[name] = job['conclusion']
        if (name in names[1:] and job['run_attempt'] == run['run_attempt']
                and job['conclusion'] in ('success', 'failure', 'timed_out')):
            current_verdict = True
    if found.get('Gate') != 'success' or not current_verdict:
        return None
    verdicts = [found.get(n) for n in names[1:]]
    if verdicts == ['success', 'success'] and (run['conclusion'] == 'success' or (
            run['conclusion'] == 'failure' and run['run_attempt'] == 1 and outage_only(run_jobs, ''))):
        return dict.fromkeys(CONTEXTS, 'success')
    # Only isolate an explicit test failure. A missing, skipped or ambiguous
    # verdict, or an unexplained workflow failure, invalidates the pair.
    if run['conclusion'] == 'failure' and set(verdicts) == {'success', 'failure'}:
        return dict(zip(CONTEXTS, verdicts))
    return dict.fromkeys(CONTEXTS, 'failure')


def publish(event, repository, fetch=api):
    repo = event['repository']
    run = event['workflow_run']
    if (event['action'] != 'completed' or repo['default_branch'] != 'main'
            or repo['full_name'] != repository or run['repository']['id'] != repo['id']
            or (run['head_repository'] or {}).get('id') != repo['id']
            or run['path'] != PATH
            or run['status'] != 'completed' or run['conclusion'] not in ('success', 'failure')):
        return
    # A run's name can be the dynamic run-name, not the workflow's name.
    workflow = fetch('actions/workflows/integration.yml')
    if workflow['path'] != PATH or workflow['id'] != run['workflow_id']:
        return
    binding = target(run, repo, fetch)
    if not binding:
        return
    number, sha = binding
    run_path = f"actions/runs/{run['id']}"

    def current():
        live = fetch(run_path)
        fields = ('id', 'workflow_id', 'path', 'event', 'head_sha', 'head_branch',
                  'run_number', 'run_attempt', 'status', 'conclusion', 'display_title')
        return (all(live[k] == run[k] for k in fields)
                and live['repository']['id'] == live['head_repository']['id'] == repo['id']
                and current_head(fetch(f'pulls/{number}'), number, sha, repo, run))

    if not current():
        return
    state = result(run, fetch)
    if not state:
        return

    # The job holds a shared concurrency lock. Check BOTH contexts before
    # either write so even a partially published newer pair fences old events.
    version = run['run_number'], run['run_attempt']
    description = f'Integration run #{version[0]} attempt {version[1]}'
    url = f"https://github.com/{repository}/{run_path}/attempts/{version[1]}"
    pending = set(CONTEXTS)
    for previous in pages(fetch, f'commits/{sha}/statuses'):
        context = previous['context']
        if context not in CONTEXTS:
            continue
        match = re.fullmatch(r'Integration run #([0-9]+) attempt ([0-9]+)(?:: macOS runner unavailable)?',
                             previous['description'] or '')
        if match:
            prior = int(match[1]), int(match[2])
            if prior > version:
                return
            if prior == version:
                pending.discard(context)
    for context in CONTEXTS:
        if context in pending:
            if not current():
                return
            fetch(f'statuses/{sha}', {'context': context, 'state': state[context],
                                     'description': description, 'target_url': url})


if __name__ == '__main__':
    if os.environ['GITHUB_EVENT_NAME'] != 'workflow_run':
        raise SystemExit('Expected workflow_run')
    with open(os.environ['GITHUB_EVENT_PATH'], encoding='utf-8') as stream:
        publish(json.load(stream), os.environ['GITHUB_REPOSITORY'])
