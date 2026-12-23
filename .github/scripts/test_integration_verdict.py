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


def passed_native_hosts():
    return tuple(job(name, id=900 + index, run_attempt=1 + index, conclusion='success',
                     labels=[label], runner_id=9, runner_name='GitHub Actions 9')
                 for index, (name, label) in enumerate(((MAC_HOST, 'macos-15'),
                                                       (LINUX_HOST, 'ubuntu-24.04-arm'))))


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


def suite_jobs(*overrides, omit=(), annotations=None):
    """Successful Mac jobs except for the raw outcomes under test."""
    names = {item['name'].rsplit(' / ', 1)[-1] for item in overrides} | set(omit)
    results = [*overrides]
    for index, (name, label) in enumerate((*verdict.MAC_JOBS.values(), (LINUX_HOST, 'ubuntu-24.04-arm'))):
        if name not in names:
            results.append(job(name, id=900 + index, conclusion='success', labels=[label],
                               runner_id=9, runner_name='GitHub Actions 9', steps=[{'conclusion': 'success'}]))
    return run_jobs(*results, annotations=annotations)


class VerdictTests(unittest.TestCase):
    def test_abandoned_is_not_a_blanket_skip(self):
        needs = needs_for('flutter')
        needs['flutter-aot-reference']['result'] = 'abandoned'
        needs['flutter-aot-parity']['result'] = 'skipped'
        self.assertEqual(verdict.classify('flutter', needs, suite_jobs(job())),
                         ([], ['flutter-aot-reference', 'flutter-aot-parity']))
        for jobs in (suite_jobs(job(), annotations=[[]]), suite_jobs(job(runner_id=8)), suite_jobs()):
            self.assertTrue(verdict.classify('flutter', needs, jobs)[0])
        needs['flutter-build']['result'] = 'abandoned'
        self.assertTrue(verdict.classify('flutter', needs, suite_jobs(job()))[0])

    def test_recheck_requires_original_proof_for_every_skip_including_matrix(self):
        needs = needs_for('flutter')
        skipped = ['flutter-aot-reference', 'flutter-aot-parity', 'native-host']
        for dep in skipped:
            needs[dep]['result'] = 'skipped'
        path = f'actions/runs/{RUN_ID}/attempts/1/jobs?per_page=100'
        for actor, attempt, change in [
            ('github-actions[bot]', 2, {}), ('maintainer', 2, {}), ('github-actions[bot]', 3, {}),
            ('github-actions[bot]', 2, dict(run_attempt=2)), ('github-actions[bot]', 2, dict(runner_id=8)),
            ('github-actions[bot]', 2, dict(head_sha='b' * 40)),
            ('github-actions[bot]', 2, dict(linux_failed=True)),
        ]:
            with self.subTest(actor=actor, attempt=attempt, change=change):
                linux = 'failure' if change.get('linux_failed') else 'success'
                original = [job(run_attempt=1), job(MAC_HOST, run_attempt=1) | change,
                            job(LINUX_HOST, run_attempt=1, conclusion=linux)]
                current = suite_jobs(omit=(REFERENCE, MAC_HOST, LINUX_HOST))
                def fetch(key):
                    if key == path:
                        return [dict(jobs=original, total_count=len(original))]
                    return current.fetch(key)
                jobs = verdict.RunJobs(RUN_ID, attempt, HEAD_SHA, fetch, triggering_actor=actor)
                errors, reported = verdict.classify('flutter', needs, jobs)
                if actor == 'github-actions[bot]' and attempt == 2 and not change:
                    self.assertEqual((errors, reported), ([], skipped))
                else:
                    self.assertTrue(errors)

    def test_recheck_restores_passed_jobs_before_reporting_only_actual_misses(self):
        # GitHub run 51415523853: both native-host legs passed but the new
        # job-level condition replaced them with a single skipped placeholder.
        needs = needs_for('flutter')
        for key in ('native-host', 'scene-lifecycle', 'flutter-aot-reference', 'flutter-aot-parity'):
            needs[key] = {'result': 'skipped'}
        scene = job('iOS 27 scene lifecycle', labels=['xcode-27'])
        rows = [*suite_jobs(scene).jobs, job('Flutter AOT parity', conclusion='success')]
        for broken in (None, MAC_HOST, LINUX_HOST, REFERENCE, 'Flutter AOT parity'):
            with self.subTest(broken=broken):
                jobs = verdict.RunJobs(RUN_ID, 2, HEAD_SHA, triggering_actor='github-actions[bot]')
                jobs.jobs = suite_jobs(omit=(MAC_HOST, LINUX_HOST, REFERENCE)).jobs
                jobs.original = run_jobs()
                jobs.original.jobs = [dict(row, run_attempt=1) for row in rows]
                for row in jobs.original.jobs:
                    if row['name'].rsplit(' / ', 1)[-1] == broken:
                        row.update(conclusion='failure', runner_id=9)
                errors, skipped = verdict.classify('flutter', needs, jobs)
                self.assertEqual(bool(errors), broken is not None)
                self.assertEqual(skipped, ['scene-lifecycle'])

    def test_native_host_success_requires_both_completed_legs(self):
        mac, linux = passed_native_hosts()
        for condition, metadata in {
            'both passed on partial rerun': (mac, linux),
            'macOS missing': (linux,),
            'Linux missing': (mac,),
            'macOS excluded': (mac | {'conclusion': 'skipped'}, linux),
            'Linux failed': (mac, linux | {'conclusion': 'failure'}),
            'Linux incomplete': (mac, linux | {'status': 'in_progress'}),
            'macOS wrong attempt': (mac | {'run_attempt': 3}, linux),
            'ambiguous macOS': (mac, linux, mac | {'id': 902}),
        }.items():
            with self.subTest(condition=condition):
                jobs = suite_jobs(*metadata, omit=(MAC_HOST, LINUX_HOST))
                errors, skipped = verdict.classify('flutter', needs_for('flutter'), jobs)
                self.assertEqual(bool(errors), metadata != (mac, linux))
                self.assertEqual(skipped, [])
                jobs.fetch.assert_called_once_with(JOBS_PATH)

    def test_native_host_allocation_outage_requires_linux_success_even_with_aggregate_success(self):
        _, linux = passed_native_hosts()
        for aggregate in ('success', 'cancelled', 'failure', 'abandoned'):
            for linux_passed in (True, False):
                with self.subTest(aggregate=aggregate, linux_passed=linux_passed):
                    needs = needs_for('compose', compose='false')
                    needs['scene-lifecycle']['outputs']['compose'] = 'success'
                    needs['native-host']['result'] = aggregate
                    sibling = linux if linux_passed else linux | {'conclusion': 'failure'}
                    jobs = suite_jobs(job(MAC_HOST), sibling)
                    errors, skipped = verdict.classify('compose', needs, jobs)
                    self.assertEqual(bool(errors), not linux_passed)
                    self.assertEqual(skipped, ['native-host'] if linux_passed else [])
                    paths = [JOBS_PATH, ANNOTATIONS_PATH] if linux_passed else [JOBS_PATH]
                    self.assertEqual([call.args[0] for call in jobs.fetch.call_args_list], paths)

    def test_no_selected_suites_needs_no_metadata_and_disallows_extra_jobs(self):
        needs = needs_for('flutter', flutter='false', compose='false')
        jobs = run_jobs()
        self.assertEqual(verdict.classify('flutter', needs, jobs), ([], []))
        needs['swift-example-simulator']['result'] = 'success'
        self.assertTrue(verdict.classify('flutter', needs, jobs)[0])
        jobs.fetch.assert_not_called()

    def test_raw_results_override_normalized_success_for_every_apple_job(self):
        for dependency, (name, label) in verdict.MAC_JOBS.items():
            for suite in verdict.SUITES:
                if dependency not in (*verdict.SUITES[suite], *verdict.SHARED):
                    continue
                needs = needs_for(suite)
                for conclusion in ('failure', 'timed_out', 'cancelled'):
                    with self.subTest(dependency=dependency, suite=suite, conclusion=conclusion):
                        observed = job(name, labels=[label], conclusion=conclusion, runner_id=17,
                                       runner_name='GitHub Actions 17', steps=[{'conclusion': conclusion}])
                        errors, skipped = verdict.classify(suite, needs, suite_jobs(observed))
                        self.assertTrue(errors)
                        self.assertFalse(skipped)
                with self.subTest(dependency=dependency, suite=suite, outcome='unassigned'):
                    missing = job(name, labels=[label])
                    expected = [dependency]
                    if dependency == 'flutter-aot-reference':
                        needs['flutter-aot-parity']['result'] = 'skipped'
                        expected.append('flutter-aot-parity')
                    self.assertEqual(verdict.classify(suite, needs, suite_jobs(missing)), ([], expected))
                    self.assertTrue(verdict.classify(suite, needs, suite_jobs(missing, annotations=[[]]))[0])
                    self.assertTrue(verdict.classify(suite, needs, suite_jobs(omit=(name,)))[0])

    def test_parity_requires_proven_missing_reference_not_an_unexplained_skip(self):
        needs = needs_for('flutter')
        needs['flutter-aot-parity']['result'] = 'skipped'
        self.assertTrue(verdict.classify('flutter', needs, suite_jobs())[0])
        needs['flutter-aot-reference']['result'] = 'cancelled'
        jobs = suite_jobs(job())
        self.assertEqual(verdict.classify('flutter', needs, jobs),
                         ([], ['flutter-aot-reference', 'flutter-aot-parity']))
        needs['flutter-build']['result'] = 'failure'
        self.assertEqual(verdict.classify('flutter', needs, jobs),
                         (['flutter-build=failure (expected success)',
                           'flutter-aot-parity=skipped (expected success)'],
                          ['flutter-aot-reference']))

    def test_cli_passes_only_if_every_executed_job_passes(self):
        for real_failure in (False, True):
            with self.subTest(real_failure=real_failure), tempfile.TemporaryDirectory() as temp:
                needs = needs_for('flutter')
                needs['flutter-aot-parity']['result'] = 'skipped'
                jobs = suite_jobs(job())
                if real_failure:
                    jobs = suite_jobs(job(), job(verdict.MAC_JOBS['flutter-aot-run'][0], id=42,
                                                 runner_id=10, conclusion='failure'))
                output = Path(temp) / 'output'
                summary = Path(temp) / 'summary'
                env = {'GITHUB_RUN_ID': str(RUN_ID), 'GITHUB_RUN_ATTEMPT': '2',
                       'JOB_HEAD_SHA': HEAD_SHA, 'NEEDS': json.dumps(needs),
                       'GITHUB_OUTPUT': str(output), 'GITHUB_STEP_SUMMARY': str(summary)}
                with (patch.dict(os.environ, env), patch.object(verdict.sys, 'argv', ['verdict', 'flutter']),
                      patch.object(verdict, 'RunJobs', return_value=jobs), redirect_stdout(io.StringIO()) as log):
                    self.assertEqual(verdict.main(), int(real_failure))
                self.assertIn('flutter-aot-reference, flutter-aot-parity', summary.read_text())
                self.assertIn('skipped=flutter-aot-reference flutter-aot-parity', output.read_text())
                self.assertEqual('passed=true' in output.read_text(), not real_failure)
                self.assertEqual('::error::flutter-aot-run=failure' in log.getvalue(), real_failure)
                self.assertNotIn('::warning::', log.getvalue())

    def test_shared_scene_uses_each_cases_result_and_requires_outputs(self):
        scene_job = job('iOS 27 scene lifecycle', labels=['xcode-27'], runner_id=17, conclusion='failure')
        for passing, failing in (('flutter', 'compose'), ('compose', 'flutter')):
            for suite in (passing, failing):
                with self.subTest(passing=passing, suite=suite):
                    needs = needs_for(suite)
                    needs['scene-lifecycle']['outputs'] = {passing: 'success', failing: 'failure'}
                    errors, skipped = verdict.classify(suite, needs, suite_jobs(scene_job))
                    self.assertEqual(bool(errors), suite == failing)
                    self.assertEqual(skipped, [])
        needs = needs_for('flutter')
        del needs['scene-lifecycle']['outputs']
        self.assertTrue(verdict.classify('flutter', needs, suite_jobs())[0])


if __name__ == '__main__':
    unittest.main()
