# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Require all selected tests except confirmed hosted macOS scheduling misses."""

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
    def __init__(self, run_id, attempt, head_sha, fetch=api, *, triggering_actor=None):
        self.run_id = run_id
        self.attempt = attempt
        self.head_sha = head_sha
        self.fetch = fetch
        self.recheck = attempt == 2 and triggering_actor == 'github-actions[bot]'

    @cached_property
    def jobs(self):
        # Latest includes saved successes from earlier attempts on partial reruns.
        return self._listing('jobs?filter=latest&per_page=100')

    def _listing(self, path):
        pages = self.fetch(f'actions/runs/{self.run_id}/{path}')
        jobs = [job for page in pages for job in page['jobs']]
        if not pages or any(page['total_count'] != len(jobs) for page in pages):
            raise RuntimeError('Incomplete workflow job listing')
        return jobs

    @cached_property
    def original(self):
        # A skipped matrix can replace BOTH original legs in the latest list.
        original = RunJobs(self.run_id, 1, self.head_sha, self.fetch)
        original.jobs = self._listing('attempts/1/jobs?per_page=100')
        return original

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

    def mac_result(self, dependency):
        """Check raw job results, including the individual native-host legs."""
        if dependency == 'native-host' and self.completed(LINUX_HOST).get('conclusion') != 'success':
            return 'linux-host-not-passed'
        name, label = MAC_JOBS[dependency]
        job = self.completed(name)
        if job.get('labels') != [label]:
            return 'missing-or-ambiguous'
        if self.unavailable(dependency):
            return 'unassigned'
        return job.get('conclusion') or 'incomplete'


def classify(suite, needs, jobs):
    gate = needs.get('gate', {})
    plan = gate.get('outputs', {})
    if (gate.get('result') != 'success' or not plan.get('plan_id')
            or any(plan.get(case) not in ('true', 'false') for case in SUITES)):
        return ['plan_invalid'], []

    dependencies = ('gate', *SUITES[suite], *SHARED)
    if set(needs) != set(dependencies):
        return ['unexpected dependencies in verdict'], []
    shared_selected = any(plan[case] == 'true' for case in SUITES)
    errors, skipped = [], []
    for dependency in (*SUITES[suite], *SHARED):
        details = needs[dependency]
        result = details.get('result')
        selected = shared_selected if dependency in SHARED else plan[suite] == 'true'
        if not selected:
            if result != 'skipped':
                errors.append(f'{dependency}={result} (expected skipped)')
            continue

        if result == 'skipped' and jobs.recheck:
            # GitHub evaluates job conditions before restoring saved results.
            # Even a successful matrix can become one skipped placeholder.
            # Preserve a proven pass, but report only actual scheduling misses.
            if dependency in MAC_JOBS:
                original = jobs.original.mac_result(dependency)
                if original == 'unassigned':
                    skipped.append(dependency)
                    continue
                if original == 'success':
                    continue
            elif (dependency == 'flutter-aot-parity' and 'flutter-aot-reference' not in skipped
                  and jobs.original.completed('Flutter AOT parity').get('conclusion') == 'success'):
                continue
        # needs reports 'abandoned' while the REST job is 'cancelled'. Neither
        # value alone is enough to classify the job as a scheduling miss.
        if dependency in MAC_JOBS and result in ('success', 'failure', 'cancelled', 'abandoned'):
            raw = jobs.mac_result(dependency)
            if raw == 'unassigned':
                skipped.append(dependency)
                continue
            # Aggregate success cannot hide a failed leg, or vice versa.
            if result == 'success' or raw != 'success':
                result = raw
        if dependency == 'scene-lifecycle':
            outputs = details.get('outputs', {})
            sibling = 'compose' if suite == 'flutter' else 'flutter'
            if outputs.get(suite) == 'success' and (result == 'success' or
                    (result == 'failure' and outputs.get(sibling) == 'failure')):
                continue
            errors.append(f'scene-lifecycle={result} {suite}={outputs.get(suite)}')
        elif (dependency == 'flutter-aot-parity' and result == 'skipped'
              and 'flutter-aot-reference' in skipped and needs['flutter-build'].get('result') == 'success'):
            # There is no reference artifact to compare without its producer.
            skipped.append(dependency)
        elif result != 'success':
            errors.append(f'{dependency}={result} (expected success)')
    return errors, skipped


def main():
    suite = sys.argv[1]
    jobs = RunJobs(int(os.environ['GITHUB_RUN_ID']), int(os.environ['GITHUB_RUN_ATTEMPT']),
                   os.environ['JOB_HEAD_SHA'], triggering_actor=os.getenv('GITHUB_TRIGGERING_ACTOR'))
    errors, skipped = classify(suite, json.loads(os.environ['NEEDS']), jobs)
    if skipped:
        message = f'{suite}: skipped for unavailable macOS runners: {", ".join(skipped)}.'
        print(f'::notice::{message}')
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as summary:
            print(message, file=summary)
        with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
            print(f'skipped={" ".join(skipped)}', file=output)
    for error in errors:
        print(f'::error::{error}')
    if errors:
        return 1
    with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
        print('passed=true', file=output)
    return 0


if __name__ == '__main__':
    sys.exit(main())
