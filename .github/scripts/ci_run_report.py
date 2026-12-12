#!/usr/bin/env python3
# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Read-only GitHub Actions diagnostics. Prints JSON, not a gate verdict."""

import argparse
import json
import re
import subprocess
from collections import Counter
from datetime import datetime

PROVISIONING = 'The job was not acquired by Runner of type hosted even after multiple attempts'


def get(path):
    return json.loads(subprocess.check_output(['gh', 'api', '--method', 'GET', path], text=True))


def pages(path, key=None):
    page = 1
    while True:
        data = get(f'{path}?per_page=100&page={page}')
        rows = data[key] if key else data
        yield from rows
        if len(rows) < 100:
            return
        page += 1


def seconds(start, end):
    if start and end:
        delta = datetime.fromisoformat(end.replace('Z', '+00:00')) - datetime.fromisoformat(
            start.replace('Z', '+00:00'))
        if delta.total_seconds() >= 0:
            return delta.total_seconds()
    return None


def diagnose(root, job):
    result = job.get('conclusion') or job['status']
    assigned = (job.get('runner_id') or 0) > 0
    start = job.get('started_at') if assigned else None
    active = seconds(start, job.get('completed_at'))
    failures = [s['name'] for s in job.get('steps') or [] if s.get('conclusion') == 'failure']
    reason = result
    if job['status'] == 'completed' and result in ('cancelled', 'failure'):
        if job.get('runner_id') == 0 and job.get('steps') == []:
            annotations = pages(f"{root}/check-runs/{job['id']}/annotations")
            if any(a.get('message') == PROVISIONING for a in annotations):
                reason = 'infra: runner_unavailable'
        elif result == 'failure' and assigned:
            annotations = pages(f"{root}/check-runs/{job['id']}/annotations")
            prefix = 'Unable to download artifact(s): Artifact not found for name:'
            if any(a.get('message', '').startswith(prefix) for a in annotations):
                reason = 'blocked_by: missing_artifact'
    return {
        'id': job['id'], 'name': job['name'], 'url': job.get('html_url'),
        'labels': job.get('labels'), 'runner_id': job.get('runner_id'),
        'queue_seconds': seconds(job.get('created_at'), start),
        'active_minutes': active / 60 if active is not None else None,
        'result': result, 'diagnosis': reason, 'failed_steps': failures,
        'eligible_retry': False,
    }


def current_pr(root, run):
    refs = run.get('pull_requests') or []
    if run['event'] != 'pull_request' or len(refs) != 1:
        return False
    ref = refs[0]
    pr = get(f"{root}/pulls/{ref['number']}")
    return (pr['state'] == 'open' and pr.get('draft') is False
            and run['head_sha'] == ref['head']['sha'] == pr['head']['sha']
            and ref['base']['sha'] == pr['base']['sha']
            and ref['base']['ref'] == pr['base']['ref'] == 'main')


def report(repo, run_id, attempt=None):
    root = f'repos/{repo}'
    path = f'{root}/actions/runs/{run_id}'
    run = get(path)
    if attempt is None:
        attempt = run['run_attempt']
    jobs = list(pages(f'{path}/attempts/{attempt}/jobs', 'jobs'))
    rows = [diagnose(root, job) for job in jobs]
    names = Counter(row['name'] for row in rows)
    # A partial rerun consumes the budget only for producers it actually included.
    candidates = [row for row in rows if row['diagnosis'] == 'infra: runner_unavailable'
                  and names[row['name']] == 1]
    if candidates and attempt == 1 and run['status'] == 'completed':
        latest = get(path)
        if latest['status'] == 'completed' and current_pr(root, latest):
            repeated = {job['name'] for n in range(2, latest['run_attempt'] + 1)
                        for job in pages(f'{path}/attempts/{n}/jobs', 'jobs')}
            for row in candidates:
                if row['name'] not in repeated:
                    row['eligible_retry'] = True
                    row['manual_guidance'] = (
                        'Recheck PR and retry history first. At most once for this job/group: '
                        f"gh run rerun {run_id} --repo {repo} --job {row['id']}")
    return {'repo': repo, 'run_id': run_id, 'attempt': attempt, 'head_sha': run['head_sha'],
            'jobs': rows, 'total_active_minutes': sum(r['active_minutes'] or 0 for r in rows)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('run_id', type=int)
    parser.add_argument('--attempt', type=int, help='default: latest attempt only')
    parser.add_argument('--repo', '-R', default='arxdeus/xcross')
    args = parser.parse_args()
    if not re.fullmatch(r'[\w-]+/[\w.-]+', args.repo):
        parser.error('expected OWNER/REPO')
    if args.run_id < 1 or (args.attempt is not None and args.attempt < 1):
        parser.error('run and attempt must be positive')
    try:
        print(json.dumps(report(args.repo, args.run_id, args.attempt), indent=2))
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError) as exc:
        parser.exit(1, f'Cannot read run: {exc}\n')


if __name__ == '__main__':
    main()
