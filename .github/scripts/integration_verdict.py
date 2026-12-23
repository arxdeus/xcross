# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Require every integration result, distinguishing runner allocation from testing."""

import json
import os
import re
import subprocess
import sys
from functools import cached_property

SUITES = {
    'flutter': ('flutter-build', 'flutter-aot-reference', 'flutter-aot-parity',
                'flutter-aot-run', 'flutter-simulator', 'flutter-example-simulator-run'),
    'compose': ('compose-build', 'compose-simulator'),
}
SHARED = ('native-host', 'scene-lifecycle', 'swift-example-simulator')
MAC_JOBS = {
    'flutter-aot-reference': ('Flutter AOT reference (macOS)', 'macos-15'),
    'flutter-aot-run': ('Run cross-built precompiled apps (Mac Catalyst)', 'macos-15'),
    'flutter-simulator': ('Flutter ARM64 iOS Simulator', 'macos-15'),
    'flutter-example-simulator-run': ('Run cross-built Flutter examples on simulator', 'macos-15'),
    'compose-simulator': ('Compose ARM64 iOS Simulator', 'macos-15'),
    'swift-example-simulator': ('Swift CLI and SwiftUICxx ARM64 iOS Simulator', 'macos-15'),
    'scene-lifecycle': ('iOS 27 scene lifecycle', 'xcode-27'),
    'native-host': ('Native ARM64 host (macos-15)', 'macos-15'),
}
LINUX_HOST = 'Native ARM64 host (ubuntu-24.04-arm)'
ALLOCATION_MESSAGE = 'The job was not acquired by Runner of type hosted even after multiple attempts'


def api(path):
    return json.loads(subprocess.check_output(
        ['gh', 'api', '--paginate', '--slurp', f'repos/{os.environ["GITHUB_REPOSITORY"]}/{path}'],
        timeout=45))


class RunJobs:
    def __init__(self, run_id, attempt, head_sha, fetch=api):
        self.run_id = run_id
        self.attempt = attempt
        self.head_sha = head_sha
        self.fetch = fetch

    @cached_property
    def jobs(self):
        # Latest includes saved successes from earlier attempts on partial reruns.
        pages = self.fetch(f'actions/runs/{self.run_id}/jobs?filter=latest&per_page=100')
        jobs = [job for page in pages for job in page['jobs']]
        if not pages or any(page['total_count'] != len(jobs) for page in pages):
            raise RuntimeError('Incomplete workflow job listing')
        return jobs

    def completed(self, name):
        matches = [job for job in self.jobs if job['name'].rsplit(' / ', 1)[-1] == name]
        if len(matches) == 1:
            job = matches[0]
            if (job['run_id'] == self.run_id and job['head_sha'] == self.head_sha
                    and 1 <= job['run_attempt'] <= self.attempt and job['status'] == 'completed'):
                return job
        return {}

    def unavailable(self, dependency):
        if dependency not in MAC_JOBS:
            return False
        name, label = MAC_JOBS[dependency]
        job = self.completed(name)
        if (job.get('conclusion') not in ('cancelled', 'failure') or job.get('labels') != [label]
                or job.get('runner_id') != 0 or job.get('runner_name') != '' or job.get('steps') != []):
            return False
        # A matrix aggregate can hide an independent Linux shard failure.
        if dependency == 'native-host' and self.completed(LINUX_HOST).get('conclusion') != 'success':
            return False
        check = re.search(r'/check-runs/([0-9]+)$', job.get('check_run_url') or '')
        if not check:
            return False
        annotations = self.fetch(f'check-runs/{check[1]}/annotations?per_page=100')
        return any(item['annotation_level'] == 'failure' and item['message'] == ALLOCATION_MESSAGE
                   for page in annotations for item in page)

    def native_host_passed(self):
        return all(self.completed(name).get('conclusion') == 'success'
                   for name in (MAC_JOBS['native-host'][0], LINUX_HOST))


def classify(suite, needs, unavailable, native_host_passed):
    gate = needs.get('gate', {})
    plan = gate.get('outputs', {})
    if (gate.get('result') != 'success' or not plan.get('plan_id')
            or any(plan.get(case) not in ('true', 'false') for case in SUITES)):
        return ['plan_invalid'], []

    dependencies = ('gate', *SUITES[suite], *SHARED)
    if set(needs) != set(dependencies):
        return ['unexpected dependencies in verdict'], []
    selected = plan[suite] == 'true'
    shared_selected = any(plan[case] == 'true' for case in SUITES)
    errors, blocked = [], []
    for dependency in (*SUITES[suite], *SHARED):
        details = needs[dependency]
        result = details.get('result')
        expected = 'success' if (shared_selected if dependency in SHARED else selected) else 'skipped'
        if dependency == 'native-host' and expected == result == 'success':
            # The aggregate may report success even when macOS was never assigned.
            if not native_host_passed():
                if unavailable(dependency):
                    blocked.append(dependency)
                else:
                    errors.append('native-host: expected successful completed macOS and Linux legs')
            continue
        if dependency == 'scene-lifecycle' and shared_selected:
            outputs = details.get('outputs', {})
            sibling = 'compose' if suite == 'flutter' else 'flutter'
            if outputs.get(suite) == 'success' and (result == 'success' or
                    (result == 'failure' and outputs.get(sibling) == 'failure')):
                continue
        elif result == expected:
            continue
        if expected == 'success' and result in ('cancelled', 'failure') and unavailable(dependency):
            blocked.append(dependency)
        elif (dependency == 'flutter-aot-parity' and selected and result == 'skipped'
              and 'flutter-aot-reference' in blocked and needs['flutter-build'].get('result') == 'success'):
            # The comparison requires the artifact from the abandoned Mac job.
            blocked.append(dependency)
        else:
            errors.append(f'{dependency}={result} (expected {expected})')
    return errors, blocked


def main():
    suite = sys.argv[1]
    jobs = RunJobs(int(os.environ['GITHUB_RUN_ID']), int(os.environ['GITHUB_RUN_ATTEMPT']),
                   os.environ['JOB_HEAD_SHA'])
    errors, blocked = classify(suite, json.loads(os.environ['NEEDS']), jobs.unavailable,
                               jobs.native_host_passed)
    for error in errors:
        print(f'::error::{error}')
    if errors:
        return 1
    with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
        if blocked:
            message = f'{suite}: macOS runner unavailable. Not verified. Re-run failed jobs. Blocked: {", ".join(blocked)}.'
            print(f'::warning::{message}')
            with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as summary:
                print(message, file=summary)
            print('runner_unavailable=true', file=output)
        else:
            print('passed=true', file=output)
    return 0


if __name__ == '__main__':
    sys.exit(main())
