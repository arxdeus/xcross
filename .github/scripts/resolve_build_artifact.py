# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Resolve an attempt-qualified integration artifact without falling back after a rerun."""

import json
import os
import subprocess
import sys
from datetime import datetime


UPLOADS = {
    'flutter-example-simulator': 'Upload Flutter example simulator app',
    'flutter-example-ipa': 'Upload Flutter example release IPA',
    'flutter-aot-digests': 'Upload precompiled app digests',
    'flutter-aot-apps': 'Upload precompiled apps',
}


def upload_step(name, producer):
    if name == 'flutter-aot-reference' and producer == 'Flutter AOT reference (macOS)':
        return 'Upload digests'
    for base, step in UPLOADS.items():
        host = name.removeprefix(base + '-')
        if host and host != name and producer == f'Flutter SwiftPM build ({host})':
            return step
    raise ValueError(f'unknown artifact/producer pair: {name} / {producer}')


def records(path, key):
    data = subprocess.check_output([
        'gh', 'api', '--paginate', '--slurp',
        f'repos/{os.environ["GITHUB_REPOSITORY"]}/actions/runs/{path}?per_page=100',
    ])
    pages = json.loads(data)
    rows = [row for page in pages for row in page[key]]
    if not pages or len(rows) != pages[0]['total_count']:
        raise ValueError(f'incomplete {key} response')
    return rows


def single(matches, label):
    if len(matches) != 1:
        raise ValueError(f'expected one {label}, found {len(matches)}')
    return matches[0]


def resolve(name, producer, run, attempt):
    upload = upload_step(name, producer)
    carried = None
    for number in range(attempt, 0, -1):
        jobs = records(f'{run}/attempts/{number}/jobs', 'jobs')
        names = (producer, 'Integration / ' + producer, 'Full CI / Integration / ' + producer)
        matches = [job for job in jobs if job['name'] in names]
        if not matches:
            continue
        job = single(matches, producer)
        if (job['run_id'] != run or job['run_attempt'] != number or
                job['status'] != 'completed' or job['conclusion'] not in ('success', 'failure')):
            raise ValueError(f'invalid producer execution: {producer} attempt {number}')
        # A later native hook can fail independently of this upload.
        step = single([s for s in job['steps'] if s['name'] == upload], upload)
        earlier = job['steps'][:job['steps'].index(step)]
        if any(s['conclusion'] == 'failure' for s in earlier):
            raise ValueError(f'producer failed before {upload}')
        if step['conclusion'] != 'success':
            raise ValueError(f'{upload} did not succeed in attempt {number}')

        # A partial rerun can copy a completed producer into the new jobs list
        # with a new ID and creation time, but the original execution times.
        # Trace only that exact execution back, never a missing artifact.
        started, completed, created = (
            datetime.strptime(job[key], '%Y-%m-%dT%H:%M:%SZ')
            for key in ('started_at', 'completed_at', 'created_at')
        )
        execution = (job['runner_id'], started, completed)
        if started > completed or (carried is not None and carried != execution):
            raise ValueError(f'inconsistent producer execution: {producer} attempt {number}')
        if completed < created:
            carried = execution
            continue
        break
    else:
        raise ValueError(f'missing producer: {producer}')

    exact = f'{name}-a{number}'
    artifacts = records(f'{run}/artifacts', 'artifacts')
    artifact = single([a for a in artifacts if a['name'] == exact], exact)
    if (artifact['expired'] is not False or artifact['workflow_run']['id'] != run or
            type(artifact['id']) is not int or artifact['id'] <= 0):
        raise ValueError(f'invalid or expired artifact: {exact}')
    return artifact['id']


def main():
    try:
        artifact_id = resolve(os.environ['ARTIFACT_NAME'], os.environ['PRODUCER'],
                              int(os.environ['GITHUB_RUN_ID']), int(os.environ['GITHUB_RUN_ATTEMPT']))
        with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
            print(f'artifact-id={artifact_id}', file=output)
    except (ValueError, LookupError, TypeError, OSError, subprocess.SubprocessError) as error:
        print(f'::error::blocked_by: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
