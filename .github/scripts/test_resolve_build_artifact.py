# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import io
import json
import os
import subprocess
import unittest
from unittest.mock import mock_open, patch

import resolve_build_artifact as resolver


NAME = 'flutter-example-simulator-ubuntu-24.04'
JOB = 'Flutter SwiftPM build (ubuntu-24.04)'
STEP = {'name': 'Upload Flutter example simulator app', 'conclusion': 'success'}
PRODUCER = dict(name=JOB, run_id=42, run_attempt=2, status='completed',
                conclusion='success', steps=[STEP], runner_id=51,
                created_at='2026-12-17T14:19:42Z', started_at='2026-12-17T14:19:43Z',
                completed_at='2026-12-17T14:50:24Z')
ART = dict(id=17, name=NAME + '-a2', expired=False, workflow_run={'id': 42})
OLD = dict(ART, id=12, name=NAME + '-a1')


class ResolveTest(unittest.TestCase):
    def resolve(self, *responses):
        with patch.object(resolver, 'records', side_effect=responses):
            return resolver.resolve(NAME, JOB, 42, 2)

    def test_partial_rerun(self):
        previous = dict(PRODUCER, name='Integration / ' + JOB, run_attempt=1)
        self.assertEqual(self.resolve([dict(PRODUCER, name=JOB + ' extra')],
                                      [previous], [OLD]), 12)

    def test_carried_producer_keeps_original_upload_across_partial_reruns(self):
        # GitHub assigns a new job ID and creation time, not a new execution.
        original = dict(PRODUCER, id=1, run_attempt=1)
        carried = dict(original, id=2, run_attempt=2, created_at='2026-12-17T17:35:13Z')
        again = dict(carried, id=3, run_attempt=3, created_at='2026-12-17T20:01:00Z')
        with patch.object(resolver, 'records', side_effect=[[again], [carried], [original], [OLD]]):
            self.assertEqual(resolver.resolve(NAME, JOB, 42, 3), OLD['id'])

    def test_carried_producer_requires_same_execution(self):
        carried = dict(PRODUCER, created_at='2026-12-17T17:35:13Z')
        original = dict(PRODUCER, run_attempt=1)
        for change in (dict(runner_id=52), dict(started_at='2026-12-17T14:19:44Z'),
                       dict(completed_at='2026-12-17T14:50:23Z'), dict(steps=[])):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.resolve([carried], [dict(original, **change)], [OLD])

    def test_real_rerun_never_reuses_previous_upload(self):
        with self.assertRaisesRegex(ValueError, NAME + '-a2'):
            self.resolve([PRODUCER], [OLD])
        self.assertEqual(self.resolve([PRODUCER], [OLD, ART]), ART['id'])

    def test_release_producer(self):
        nested = dict(PRODUCER, name='Full CI / Integration / ' + JOB)
        self.assertEqual(self.resolve([nested], [ART]), 17)
        with self.assertRaises(ValueError):
            self.resolve([dict(nested, name='Other / Integration / ' + JOB)], [])

    def test_later_hook_failure(self):
        failure = dict(name='Native hook', conclusion='failure')
        job = dict(PRODUCER, conclusion='failure', steps=[STEP, failure])
        self.assertEqual(self.resolve([job], [OLD, ART]), 17)
        with self.assertRaises(ValueError):
            self.resolve([dict(job, steps=[failure, STEP])], [ART])

    def test_no_fallback(self):
        for jobs in ([PRODUCER, PRODUCER], [dict(PRODUCER, run_id=43)],
                     [dict(PRODUCER, run_attempt=1)], [dict(PRODUCER, status='in_progress')],
                     [dict(PRODUCER, conclusion='cancelled')], [dict(PRODUCER, steps=[])],
                     [dict(PRODUCER, steps=[STEP, STEP])],
                     [dict(PRODUCER, steps=[dict(STEP, conclusion='skipped'),
                                            dict(STEP, name='Upload precompiled apps')])]):
            with self.subTest(jobs=jobs), self.assertRaises(ValueError):
                self.resolve(jobs, [ART, OLD])
        with self.assertRaises(ValueError):
            self.resolve([], [])

    def test_bad_artifacts(self):
        for artifacts in ([], [OLD], [ART, ART], [dict(ART, expired=True)],
                          [dict(ART, workflow_run={'id': 43})], [dict(ART, id=0)]):
            with self.subTest(artifacts=artifacts), self.assertRaises(ValueError):
                self.resolve([PRODUCER], artifacts)

    def test_reference(self):
        job = dict(PRODUCER, name='Flutter AOT reference (macOS)',
                   steps=[dict(STEP, name='Upload digests')])
        with patch.object(resolver, 'records', side_effect=[[job], [dict(ART, name='flutter-aot-reference-a2')]]):
            self.assertEqual(resolver.resolve('flutter-aot-reference', job['name'], 42, 2), 17)

    @patch.dict(os.environ, ARTIFACT_NAME=NAME, PRODUCER=JOB, GITHUB_RUN_ID='42',
                GITHUB_RUN_ATTEMPT='2', GITHUB_OUTPUT='out', GITHUB_REPOSITORY='a/b')
    @patch('subprocess.check_output')
    def test_cli(self, gh):
        jobs = json.dumps([dict(total_count=1, jobs=[PRODUCER])])
        artifacts = json.dumps([dict(total_count=2, artifacts=[OLD]), dict(total_count=2, artifacts=[ART])])
        gh.side_effect = [jobs, artifacts]
        with patch('builtins.open', mock_open()) as output:
            self.assertEqual(resolver.main(), 0)
            output().write.assert_any_call('artifact-id=17')
        self.assertEqual([call.args[0][-1] for call in gh.call_args_list], [
            'repos/a/b/actions/runs/42/attempts/2/jobs?per_page=100',
            'repos/a/b/actions/runs/42/artifacts?per_page=100'])
        for results in ([subprocess.CalledProcessError(1, 'gh')], [jobs, '[]'],
                        [jobs, '[{"artifacts": [], "total_count": 0}]']):
            gh.side_effect = results
            with patch('sys.stderr', io.StringIO()) as stderr, patch('builtins.open') as output:
                self.assertEqual(resolver.main(), 1)
                self.assertIn('::error::blocked_by:', stderr.getvalue())
                output.assert_not_called()
