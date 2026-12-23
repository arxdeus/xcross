# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import Mock, patch

import integration_verdict as verdict

RUN_ID = 123
HEAD_SHA = 'a' * 40
JOBS_PATH = f'actions/runs/{RUN_ID}/jobs?filter=latest&per_page=100'
ANNOTATIONS_PATH = 'check-runs/456/annotations?per_page=100'
ALLOCATION = {
    'annotation_level': 'failure',
    'message': 'The job was not acquired by Runner of type hosted even after multiple attempts',
}
REFERENCE = 'Flutter AOT reference (macOS)'
MAC_HOST = 'Native ARM64 host (macos-15)'
LINUX_HOST = 'Native ARM64 host (ubuntu-24.04-arm)'


def job(leaf=REFERENCE, **overrides):
    return {
        'id': 456,
        'name': f'Integration / Reusable workflow / {leaf}',
        'run_id': RUN_ID,
        'run_attempt': 2,
        'head_sha': HEAD_SHA,
        'status': 'completed',
        'conclusion': 'cancelled',
        'labels': ['macos-15'],
        'runner_id': 0,
        'runner_name': '',
        'steps': [],
        'check_run_url': 'https://api.github.com/repos/example/project/check-runs/456',
    } | overrides


def run_jobs(*jobs, annotations=None):
    payloads = {
        JOBS_PATH: [{'total_count': len(jobs), 'jobs': [item]} for item in jobs],
        ANNOTATIONS_PATH: annotations if annotations is not None else [[ALLOCATION]],
    }
    fetch = Mock(side_effect=payloads.__getitem__)
    return verdict.RunJobs(RUN_ID, 2, HEAD_SHA, fetch=fetch)


def needs_for(suite, *, flutter='true', compose='true'):
    plan = {'plan_id': 'plan', 'flutter': flutter, 'compose': compose}
    suite_result = 'success' if plan[suite] == 'true' else 'skipped'
    shared_result = 'success' if 'true' in (flutter, compose) else 'skipped'
    needs = {'gate': {'result': 'success', 'outputs': plan}}
    needs.update({name: {'result': suite_result} for name in verdict.SUITES[suite]})
    needs.update({name: {'result': shared_result} for name in verdict.SHARED})
    needs['scene-lifecycle']['outputs'] = {
        case: 'success' if plan[case] == 'true' else 'skipped' for case in verdict.SUITES
    }
    return needs


class RunJobsTests(unittest.TestCase):
    def test_nested_job_with_exact_annotation_from_earlier_attempt(self):
        for conclusion in ('cancelled', 'failure'):
            with self.subTest(conclusion=conclusion):
                jobs = run_jobs(job(run_attempt=1, conclusion=conclusion),
                                annotations=[[{'annotation_level': 'notice', 'message': 'Queued'}],
                                             [ALLOCATION]])
                self.assertTrue(jobs.unavailable('flutter-aot-reference'))
                self.assertEqual([call.args[0] for call in jobs.fetch.call_args_list],
                                 [JOBS_PATH, ANNOTATIONS_PATH])

    def test_rejects_assigned_started_timed_out_and_wrong_identity(self):
        for condition, overrides in {
            'assigned ID': {'runner_id': 9},
            'assigned name': {'runner_name': 'GitHub Actions 9'},
            'started': {'steps': [{'name': 'Set up job', 'status': 'completed',
                                  'conclusion': 'success', 'number': 1}]},
            'timed out': {'conclusion': 'timed_out'},
            'wrong runner label': {'labels': ['ubuntu-24.04-arm']},
            'other run': {'run_id': RUN_ID + 1},
            'other SHA': {'head_sha': 'b' * 40},
            'future attempt': {'run_attempt': 3},
            'unrecognized attempt': {'run_attempt': 0},
            'not completed': {'status': 'in_progress'},
            'similar name': {'name': f'Integration / {REFERENCE} extra'},
            'missing check run': {'check_run_url': None},
        }.items():
            with self.subTest(condition=condition):
                jobs = run_jobs(job(**overrides))
                self.assertFalse(jobs.unavailable('flutter-aot-reference'))
                jobs.fetch.assert_called_once_with(JOBS_PATH)

    def test_rejects_manual_cancellation_partial_match_and_non_failure_annotation(self):
        for annotation in (
            {'annotation_level': 'failure', 'message': 'The operation was canceled by the user.'},
            ALLOCATION | {'message': ALLOCATION['message'] + ' (retry suggested)'},
            ALLOCATION | {'annotation_level': 'warning'},
        ):
            with self.subTest(annotation=annotation):
                jobs = run_jobs(job(), annotations=[[annotation]])
                self.assertFalse(jobs.unavailable('flutter-aot-reference'))

    def test_rejects_ambiguous_leaf_name_even_when_one_candidate_matches(self):
        other = job(name=f'Other caller / {REFERENCE}', id=789, run_attempt=1)
        jobs = run_jobs(job(), other)
        self.assertFalse(jobs.unavailable('flutter-aot-reference'))
        jobs.fetch.assert_called_once_with(JOBS_PATH)

    def test_native_host_requires_the_independent_linux_matrix_sibling(self):
        mac = job(MAC_HOST)
        linux = job(LINUX_HOST, id=789, run_attempt=1, labels=['ubuntu-24.04-arm'],
                    runner_id=9, runner_name='GitHub Actions 9', conclusion='success')
        self.assertTrue(run_jobs(mac, linux).unavailable('native-host'))
        for siblings in (
            (),
            (linux | {'conclusion': 'failure'},),
            (linux | {'head_sha': 'b' * 40},),
            (linux | {'name': 'Integration / Native ARM64 host (ubuntu-latest)'},),
            (linux, linux | {'id': 790, 'name': f'Other caller / {LINUX_HOST}'}),
        ):
            with self.subTest(siblings=siblings):
                jobs = run_jobs(mac, *siblings)
                self.assertFalse(jobs.unavailable('native-host'))
                jobs.fetch.assert_called_once_with(JOBS_PATH)


class VerdictTests(unittest.TestCase):
    def flutter_reference_outage(self):
        needs = needs_for('flutter')
        needs['flutter-aot-reference']['result'] = 'cancelled'
        needs['flutter-aot-parity']['result'] = 'skipped'
        return needs, run_jobs(job())

    def test_parity_skip_is_blocked_only_when_explained_by_the_reference(self):
        needs, jobs = self.flutter_reference_outage()
        self.assertEqual(verdict.classify('flutter', needs, jobs.unavailable),
                         ([], ['flutter-aot-reference', 'flutter-aot-parity']))
        self.assertEqual(verdict.classify('flutter', needs, lambda _: False),
                         (['flutter-aot-reference=cancelled (expected success)',
                           'flutter-aot-parity=skipped (expected success)'], []))
        needs['flutter-build']['result'] = 'failure'
        self.assertEqual(verdict.classify('flutter', needs, jobs.unavailable),
                         (['flutter-build=failure (expected success)',
                           'flutter-aot-parity=skipped (expected success)'],
                          ['flutter-aot-reference']))

    def test_cli_never_emits_pass_on_outage_and_real_failure_outranks_outage(self):
        for real_failure in (False, True):
            with self.subTest(real_failure=real_failure), tempfile.TemporaryDirectory() as temp:
                needs, jobs = self.flutter_reference_outage()
                if real_failure:
                    needs['flutter-aot-run']['result'] = 'failure'
                output = Path(temp) / 'output'
                summary = Path(temp) / 'summary'
                env = {'GITHUB_RUN_ID': str(RUN_ID), 'GITHUB_RUN_ATTEMPT': '2',
                       'JOB_HEAD_SHA': HEAD_SHA, 'NEEDS': json.dumps(needs),
                       'GITHUB_OUTPUT': str(output), 'GITHUB_STEP_SUMMARY': str(summary)}
                with (patch.dict(os.environ, env), patch.object(verdict.sys, 'argv', ['verdict', 'flutter']),
                      patch.object(verdict, 'RunJobs', return_value=jobs), redirect_stdout(io.StringIO()) as log):
                    self.assertEqual(verdict.main(), int(real_failure))
                if real_failure:
                    self.assertIn('::error::flutter-aot-run=failure', log.getvalue())
                    self.assertNotIn('::warning::', log.getvalue())
                    self.assertFalse(output.exists())
                    self.assertFalse(summary.exists())
                else:
                    self.assertIn('::warning::flutter: macOS runner unavailable. Not verified.', log.getvalue())
                    self.assertEqual(output.read_text(), 'runner_unavailable=true\n')
                    self.assertIn('flutter-aot-reference, flutter-aot-parity', summary.read_text())

    def test_shared_scene_uses_each_cases_result_and_requires_outputs(self):
        unavailable = Mock(return_value=False)
        for passing, failing in (('flutter', 'compose'), ('compose', 'flutter')):
            for suite in (passing, failing):
                with self.subTest(passing=passing, suite=suite):
                    needs = needs_for(suite)
                    scene = needs['scene-lifecycle']
                    scene.update(result='failure', outputs={passing: 'success', failing: 'failure'})
                    expected = [] if suite == passing else ['scene-lifecycle=failure (expected success)']
                    self.assertEqual(verdict.classify(suite, needs, unavailable), (expected, []))
        needs = needs_for('compose', compose='false')
        self.assertEqual(verdict.classify('compose', needs, unavailable),
                         (['scene-lifecycle=success (expected success)'], []))
        needs = needs_for('compose', flutter='false', compose='false')
        self.assertEqual(verdict.classify('compose', needs, unavailable), ([], []))
        needs = needs_for('flutter')
        del needs['scene-lifecycle']['outputs']
        self.assertEqual(verdict.classify('flutter', needs, unavailable),
                         (['scene-lifecycle=success (expected success)'], []))

    def test_shared_scene_runner_outage_blocks_both_suites(self):
        for suite in ('flutter', 'compose'):
            with self.subTest(suite=suite):
                needs = needs_for(suite)
                needs['scene-lifecycle'] = {'result': 'cancelled'}
                jobs = run_jobs(job('iOS 27 scene lifecycle', labels=['xcode-27']))
                self.assertEqual(verdict.classify(suite, needs, jobs.unavailable),
                                 ([], ['scene-lifecycle']))


if __name__ == '__main__':
    unittest.main()
