# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import unittest
from unittest.mock import Mock

from ci_cancel_macos_outage import HOLD, REPORT, WORKFLOWS, RunJobs, can_cancel, watch
from integration_verdict import ALLOCATION_MESSAGE, LINUX_HOST, MAC_JOBS

SHA = 'a' * 40
REPO = {'id': 42, 'full_name': 'example/xcross', 'default_branch': 'main'}
RUN_PATH = 'actions/runs/99'
JOBS_PATH = f'{RUN_PATH}/jobs?filter=latest&per_page=100'
ANNOTATION = {'annotation_level': 'failure', 'message': ALLOCATION_MESSAGE}


def job(id_, name, **overrides):
    return dict(id=id_, name=name, run_attempt=2, run_id=99, head_sha=SHA,
                status='completed', conclusion='success') | overrides


def hold(**overrides):
    return job(1, HOLD, status='in_progress', conclusion=None,
               steps=[dict(name=REPORT, status='completed', conclusion='success')]) | overrides


def mac(id_=2, dep='flutter-aot-reference', prefix='', **overrides):
    name, label = MAC_JOBS[dep]
    return job(id_, prefix + name, conclusion='failure', labels=[label], runner_id=0,
               runner_name='', steps=[], check_run_url=f'https://api.github.com/check-runs/{id_}') | overrides


def pages(jobs):
    return [dict(jobs=part, total_count=len(jobs)) for part in (jobs[:2], jobs[2:]) if part]


def decision(jobs, prefix='', annotations=None):
    def fetch(path):
        if path == JOBS_PATH:
            return pages(jobs)
        assert path.startswith('check-runs/'), path
        return [[], [ANNOTATION]] if annotations is None else annotations

    return can_cancel(RunJobs(99, 2, SHA, fetch), prefix)


class CancellationDecision(unittest.TestCase):
    def test_exact_outage_and_other_jobs_success_or_skipped(self):
        for _, prefix in WORKFLOWS.values():
            with self.subTest(prefix=prefix):
                self.assertTrue(decision([
                    hold(), mac(prefix=prefix, conclusion='cancelled'),
                    job(3, 'prior success', run_attempt=1),
                    job(4, 'optional job', conclusion='skipped'),
                ], prefix))

    def test_mixed_failures_cancels_and_incomplete_jobs(self):
        for status, conclusion in (('completed', 'failure'), ('completed', 'cancelled'),
                                   ('completed', 'timed_out'), ('completed', 'neutral'),
                                   ('queued', None), ('in_progress', None)):
            with self.subTest(status=status, conclusion=conclusion):
                self.assertFalse(decision([
                    hold(), mac(), job(3, 'other job', status=status, conclusion=conclusion),
                ]))
        self.assertFalse(decision([hold(), mac(), mac(3, 'compose-simulator', runner_id=4)]))

    def test_allocation_evidence_must_be_exact(self):
        for override in ({'runner_id': 3}, {'runner_name': 'a runner'}, {'steps': [{}]},
                         {'labels': ['ubuntu-latest']}, {'check_run_url': ''},
                         {'run_attempt': 1}, {'conclusion': 'success'}):
            with self.subTest(override=override):
                self.assertFalse(decision([hold(), mac(**override)]))
        for annotations in ([], [[]], [[ANNOTATION | {'message': ALLOCATION_MESSAGE + '.'}]],
                            [[ANNOTATION | {'annotation_level': 'warning'}]]):
            self.assertFalse(decision([hold(), mac()], annotations=annotations))
        self.assertFalse(decision([hold(), mac(prefix='Something else / ')], 'Integration / '))
        self.assertFalse(decision([hold(), mac(), mac(3)]))

    def test_hold_provenance(self):
        step, = hold()['steps']
        for item in (hold(name='Reusable / ' + HOLD), hold(conclusion='cancelled'),
                     hold(status='completed'), hold(run_attempt=1), hold(run_id=100),
                     hold(steps=[]), hold(steps=[step, step]),
                     hold(steps=[step | {'conclusion': 'skipped'}]),
                     hold(steps=[step | {'status': 'in_progress'}])):
            self.assertFalse(decision([item, mac()]))
        self.assertFalse(decision([hold(), hold(id=3), mac()]))
        self.assertFalse(decision([hold(), mac(), job(2, 'duplicate id')]))
        self.assertFalse(decision([hold(), mac(), job(3, 'wrong SHA', head_sha='b' * 40)]))

    def test_matrix_requires_matching_linux_success(self):
        prefix = 'Full CI / Integration / '
        jobs = [hold(), mac(dep='native-host', prefix=prefix)]
        self.assertTrue(decision([*jobs, job(3, prefix + LINUX_HOST)], prefix))
        self.assertFalse(decision(jobs, prefix))
        self.assertFalse(decision([*jobs, job(3, LINUX_HOST)], prefix))
        self.assertFalse(decision([*jobs, job(3, prefix + LINUX_HOST, conclusion='skipped')], prefix))

    def test_truncated_job_listing(self):
        fetch = Mock(return_value=[dict(jobs=[hold(), mac()], total_count=3)])
        with self.assertRaises(RuntimeError):
            can_cancel(RunJobs(99, 2, SHA, fetch), '')


class Watchdog(unittest.TestCase):
    def run_watch(self, final=None, trigger_overrides=None, workflow_overrides=None,
                  first_jobs=None, first_status='in_progress'):
        path = '.github/workflows/integration.yml'
        trigger = dict(id=99, run_attempt=2, head_sha=SHA, event='pull_request', path=path,
                       workflow_id=88, repository=REPO, head_repository=REPO, name='PR #328 integration')
        workflow = dict(id=88, path=path, name='Integration Tests')
        live = trigger | dict(status='in_progress', conclusion=None)
        calls, writes, sleeps = [], [], []
        event = dict(action='in_progress', repository=REPO,
                     workflow_run=trigger | (trigger_overrides or {}))

        def fetch(path):
            calls.append(path)
            if path == 'actions/workflows/integration.yml':
                return [workflow | (workflow_overrides or {})]
            if path == RUN_PATH:
                return [live | ({'status': first_status} if calls.count(path) == 1 else (final or {}))]
            if path == JOBS_PATH:
                data = first_jobs if first_jobs is not None and calls.count(path) == 1 else [hold(), mac()]
                return pages(data)
            self.assertEqual(path, 'check-runs/2/annotations?per_page=100')
            return [[ANNOTATION]]

        def cancel(path):
            calls.append(path)
            writes.append(path)

        result = watch(event, REPO['full_name'], cancel, fetch, lambda: sum(sleeps), sleeps.append)
        self.assertEqual(result, bool(writes))
        return calls, writes, sleeps

    def test_posts_after_rechecking_live_run(self):
        calls, writes, _ = self.run_watch(first_jobs=[hold(steps=[]), mac()])
        self.assertEqual(writes, [RUN_PATH + '/cancel'])
        self.assertEqual(calls[-2:], [RUN_PATH, RUN_PATH + '/cancel'])

    def test_waits_until_queued_or_requested_attempt_is_visible(self):
        for status in ('queued', 'requested'):
            calls, writes, sleeps = self.run_watch(first_status=status)
            self.assertEqual(calls[1:4], [RUN_PATH, RUN_PATH, JOBS_PATH])
            self.assertEqual(writes, [RUN_PATH + '/cancel'])
            self.assertEqual(sleeps, [75])

    def test_does_not_cancel_new_or_completed_attempt(self):
        for final in ({'run_attempt': 3}, {'status': 'completed', 'conclusion': 'cancelled'},
                      {'repository': REPO | {'id': 43}}, {'conclusion': 'failure'},
                      {'head_repository': None}, {'status': 'queued'},
                      {'head_sha': 'b' * 40}, {'workflow_id': 90}):
            with self.subTest(final=final):
                self.assertFalse(self.run_watch(final=final)[1])

    def test_rejects_bad_trigger_or_wrong_workflow_definition(self):
        for overrides in ({'run_attempt': 0}, {'path': '.github/workflows/arbitrary.yml'},
                          {'repository': REPO | {'id': 500}}, {'head_repository': None},
                          {'head_repository': REPO | {'id': 500}}):
            self.assertFalse(self.run_watch(trigger_overrides=overrides)[0])
        for overrides in ({'id': 10}, {'name': 'Different'}, {'path': 'unexpected'}):
            self.assertFalse(self.run_watch(workflow_overrides=overrides)[1])


if __name__ == '__main__':
    unittest.main()
