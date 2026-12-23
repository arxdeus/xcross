# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import unittest
from copy import deepcopy
from pathlib import Path

import ci_status

REPO = 'owner/repo'
SHA = 'a' * 40
MAIN = 'b' * 40
TITLE = f'Approved integration #12 /check {SHA}'
PR_TITLE = 'PR #12 integration'
MARKER = dict(name='Report macOS runner unavailable', status='completed', conclusion='success')


class Bridge(unittest.TestCase):
    def setUp(self):
        repo = dict(id=1, full_name=REPO, default_branch='main')
        self.pr = dict(number=12, state='open', draft=False,
                       base=dict(repo=repo, ref='main'), head=dict(repo=repo, ref='topic', sha=SHA))
        self.run = dict(id=101, run_number=20, run_attempt=2, workflow_id=7,
                        path=ci_status.PATH, name=PR_TITLE, event='pull_request',
                        repository=repo, head_repository=repo, pull_requests=[deepcopy(self.pr)],
                        head_sha=SHA, head_branch='topic', status='completed',
                        conclusion='success', display_title=PR_TITLE)
        self.event = dict(repository=repo, action='completed', workflow_run=self.run)
        self.jobs = [dict(name=name, run_id=101, run_attempt=2, status='completed',
                          conclusion='success', head_sha=SHA)
                     for name in ('Gate', 'Verdict', 'Compose verdict')]
        self.statuses = []
        self.posts = []
        self.live = {}
        self.compare = 'ahead'

    def fork(self):
        self.run.update(event='issue_comment', name=TITLE, display_title=TITLE, pull_requests=[],
                        head_sha=MAIN, head_branch='main')
        self.pr['head']['repo'] = dict(id=2)
        for job in self.jobs:
            job['head_sha'] = MAIN

    def fetch(self, path, body=None):
        if body is not None:
            self.assertEqual(path, f'statuses/{SHA}')
            self.posts.append(body)
            self.statuses.insert(0, body)
            return {}
        if path.startswith('actions/runs/101/jobs?filter=latest&per_page=100&page='):
            offset = 100 * (int(path.split('=')[-1]) - 1)
            return dict(total_count=len(self.jobs), jobs=self.jobs[offset:offset+100])
        return {
            'actions/workflows/integration.yml': dict(path=ci_status.PATH, id=7,
                                                      name='Integration Tests'),
            'actions/runs/101': {**self.run, **self.live},
            f'compare/{MAIN}...main': dict(status=self.compare),
            'pulls/12': self.pr,
            f'commits/{SHA}/statuses?per_page=100&page=1': self.statuses,
        }[path]

    def publish(self):
        self.posts.clear()
        ci_status.publish(self.event, REPO, self.fetch)
        return [post['state'] for post in self.posts]

    def test_paginated_same_repo_and_duplicate_delivery(self):
        self.jobs[:0] = [dict(name='build')] * 100
        self.assertEqual(self.publish(), ['success', 'success'])
        self.assertEqual([p['context'] for p in self.posts],
                         ['Integration Tests', 'Compose Integration Tests'])
        for post in self.posts:
            self.assertEqual(post['target_url'], f'https://github.com/{REPO}/actions/runs/101/attempts/2')
        self.assertEqual(self.publish(), [])

    def test_fork_only_from_bound_comment(self):
        self.run['display_title'] = TITLE
        self.pr['head']['repo'] = dict(id=2)
        self.assertEqual(self.publish(), [])
        self.fork()
        for title in (TITLE + '\n', TITLE + ' extra', TITLE[:-1], 'x' + TITLE, TITLE.replace(SHA, MAIN)):
            self.run['display_title'] = title
            self.assertEqual(self.publish(), [])
        self.run['display_title'] = TITLE
        self.compare = 'diverged'
        self.assertEqual(self.publish(), [])
        self.compare = 'identical'
        self.run['head_branch'] = 'other'
        self.assertEqual(self.publish(), [])
        self.run['head_branch'] = 'main'
        self.assertEqual(self.publish(), ['success', 'success'])

    def test_rejected_check(self):
        self.fork()
        for job in self.jobs[1:]:
            job['conclusion'] = 'skipped'
        self.assertEqual(self.publish(), [])
        del self.jobs[1:]
        self.assertEqual(self.publish(), [])

    def test_untrusted_or_stale(self):
        link = self.run['pull_requests'][0]
        for obj, change in [
            (self.event, dict(action='requested')), (self.run, dict(event='push')),
            (self.run, dict(path='other.yml')), (self.run, dict(workflow_id=8)),
            (self.run, dict(head_repository=dict(id=2))), (self.run, dict(pull_requests=[])),
            (link['head'], dict(sha=MAIN)), (link['base'], dict(ref='release')),
            (self.pr, dict(draft=True)), (self.pr, dict(state='closed')),
            (self.pr['base'], dict(ref='other')), (self.pr['head'], dict(sha=MAIN)),
            (self.run, dict(conclusion='cancelled')), (self.live, dict(run_attempt=3)),
            (self.live, dict(status='in_progress')), (self.live, dict(workflow_id=8)),
            (self.jobs[0], dict(conclusion='skipped')),
            (self.jobs[2], dict(run_attempt=3)), (self.jobs[1], dict(run_id=100)),
            (self.jobs[0], dict(run_attempt=0)), (self.jobs[1], dict(head_sha=MAIN)),
        ]:
            with self.subTest(change=change):
                original = obj.copy()
                obj.update(change)
                self.assertEqual(self.publish(), [])
                obj.clear()
                obj.update(original)

    def test_partial_retry(self):
        self.pr['merge_commit_sha'] = MAIN  # REST jobs use the PR head, not the merge.
        self.jobs[0]['run_attempt'] = self.jobs[1]['run_attempt'] = 1
        self.assertEqual(self.publish(), ['success', 'success'])
        self.run['run_attempt'] = self.jobs[1]['run_attempt'] = 3
        self.run['conclusion'] = self.jobs[1]['conclusion'] = 'failure'
        self.assertEqual(self.publish(), ['failure', 'success'])

    def test_retry_requires_executed_current_verdict(self):
        self.fork()
        self.jobs[1]['run_attempt'] = self.jobs[2]['run_attempt'] = 1
        self.assertEqual(self.publish(), [])
        self.jobs[2]['run_attempt'] = 2
        for conclusion in ('skipped', 'cancelled', 'neutral'):
            self.jobs[2]['conclusion'] = conclusion
            self.assertEqual(self.publish(), [])

    def test_attempt_changes_between_writes(self):
        def fetch(path, body=None):
            if body is not None:
                self.live.update(run_attempt=3, status='in_progress')
            return self.fetch(path, body)
        ci_status.publish(self.event, REPO, fetch)
        self.assertEqual(len(self.posts), 1)

    def test_duplicate_and_skipped_verdict(self):
        self.jobs.append(self.jobs[1])
        self.assertEqual(self.publish(), [])
        self.jobs.pop()
        self.jobs[2]['conclusion'] = 'skipped'
        self.assertEqual(self.publish(), ['failure', 'failure'])

    def test_explicit_runner_blocker_preserves_other_suite(self):
        self.jobs[1]['steps'] = [MARKER]
        self.jobs[2]['steps'] = [dict(MARKER, conclusion='skipped')]
        for overall, compose, expected in (
            ('success', 'success', ['pending', 'success']),
            ('failure', 'success', ['pending', 'success']),
            ('failure', 'failure', ['pending', 'failure']),
            ('cancelled', 'success', []),
        ):
            with self.subTest(overall=overall, compose=compose):
                self.statuses.clear()
                self.run['conclusion'] = overall
                self.jobs[2]['conclusion'] = compose
                self.assertEqual(self.publish(), expected)
                if expected:
                    self.assertEqual([p['description'] for p in self.posts], [
                        'Integration run #20 attempt 2: macOS runner unavailable',
                        'Integration run #20 attempt 2',
                    ])

    def test_only_exact_successful_marker_on_successful_verdict_counts(self):
        for steps, conclusion, expected in (
            ([dict(MARKER, name='Report macOS runner unavailable (debug)')], 'success', ['failure', 'failure']),
            ([dict(MARKER, conclusion='skipped')], 'success', ['failure', 'failure']),
            ([dict(MARKER, conclusion='failure')], 'success', ['failure', 'failure']),
            ([dict(MARKER, status='in_progress')], 'success', ['failure', 'failure']),
            ([MARKER, MARKER], 'success', ['failure', 'failure']),
            ([MARKER], 'failure', ['success', 'failure']),
            ([MARKER], 'pending', ['failure', 'failure']),
        ):
            with self.subTest(steps=steps, conclusion=conclusion):
                self.statuses.clear()
                self.run['conclusion'] = 'failure'
                self.jobs[2].update(steps=steps, conclusion=conclusion)
                self.assertEqual(self.publish(), expected)

    def cancelled_outage(self):
        self.run['conclusion'] = 'cancelled'
        self.jobs[1]['steps'] = [MARKER]
        marker = dict(name='Report verified runner outage', status='completed', conclusion='success')
        hold = dict(self.jobs[0], name='Hold for macOS outage cancellation',
                    conclusion='cancelled', steps=[marker])
        self.jobs.append(hold)
        return hold, marker

    def test_verified_cancellation_publishes_pending_and_unaffected_success(self):
        self.cancelled_outage()
        for integration_steps, compose_steps, expected in (
            ([MARKER], [], ['pending', 'success']),
            ([], [MARKER], ['success', 'pending']),
            ([MARKER], [MARKER], ['pending', 'pending']),
        ):
            with self.subTest(expected=expected):
                self.statuses.clear()
                self.jobs[1]['steps'], self.jobs[2]['steps'] = integration_steps, compose_steps
                self.assertEqual(self.publish(), expected)
                self.assertEqual([p['description'] for p in self.posts], [
                    'Integration run #20 attempt 2' + (ci_status.PENDING_SUFFIX if state == 'pending' else '')
                    for state in expected
                ])
                self.assertEqual(self.publish(), [])

    def test_cancelled_run_requires_exact_current_hold_and_marker(self):
        hold, marker = self.cancelled_outage()
        for change in (
            dict(name=hold['name'] + ' (duplicate)'), dict(run_attempt=1), dict(run_attempt=3),
            dict(run_id=100), dict(head_sha=MAIN), dict(status='in_progress'),
            dict(conclusion='success'), dict(steps=[]), dict(steps=[marker, marker]),
            dict(steps=[dict(marker, name=marker['name'] + ' (debug)')]),
            dict(steps=[dict(marker, conclusion='skipped')]),
            dict(steps=[dict(marker, conclusion='failure')]),
            dict(steps=[dict(marker, status='in_progress')]),
        ):
            with self.subTest(change=change):
                self.jobs[-1] = dict(hold, **change)
                self.assertEqual(self.publish(), [])
        self.jobs[-1:] = [hold, hold]
        self.assertEqual(self.publish(), [])
        del self.jobs[-2:]
        self.assertEqual(self.publish(), [])

    def test_cancelled_run_requires_pending_and_two_unambiguous_verdicts(self):
        hold, _ = self.cancelled_outage()
        for conclusion in ('failure', 'timed_out', 'skipped', 'cancelled', 'neutral'):
            with self.subTest(conclusion=conclusion):
                self.jobs[2]['conclusion'] = conclusion
                self.assertEqual(self.publish(), [])
        self.jobs[2]['conclusion'] = 'success'
        self.jobs[2]['steps'] = [dict(MARKER, conclusion='failure')]
        self.assertEqual(self.publish(), [])
        self.jobs[2]['steps'] = []
        self.jobs[1]['steps'] = [dict(MARKER, conclusion='skipped')]
        self.assertEqual(self.publish(), [])
        self.jobs[1]['steps'] = [MARKER]
        self.jobs.remove(self.jobs[2])
        self.assertIs(self.jobs[-1], hold)
        self.assertEqual(self.publish(), [])

    def test_pending_requires_unambiguous_latest_verdicts(self):
        self.run['conclusion'] = 'failure'
        self.jobs[1]['steps'] = [MARKER]
        self.jobs[1]['run_attempt'] = 1
        self.assertEqual(self.publish(), ['pending', 'success'])
        self.statuses.clear()
        self.jobs.pop()
        self.assertEqual(self.publish(), [])  # No executed current verdict.
        self.jobs[1]['run_attempt'] = 2
        self.assertEqual(self.publish(), ['failure', 'failure'])  # Missing Compose verdict.

    def test_pending_status_fences_older_events_and_duplicate_delivery(self):
        self.jobs[2]['steps'] = [MARKER]
        self.assertEqual(self.publish(), ['success', 'pending'])
        self.assertEqual(self.publish(), [])
        self.statuses.pop()  # A newer pending status alone fences both contexts.
        self.assertEqual(self.publish(), ['success'])  # The same delivery repairs the missing half.
        self.statuses.pop(0)
        for number, attempt, expected in ((19, 9, []), (20, 1, []), (20, 3, ['success', 'success'])):
            with self.subTest(number=number, attempt=attempt):
                self.run.update(run_number=number, run_attempt=attempt)
                for job in self.jobs:
                    job['run_attempt'] = attempt
                self.jobs[2]['steps'] = [dict(MARKER, conclusion='skipped')]
                self.assertEqual(self.publish(), expected)

    def test_newer_attempt_and_partial_write_fence(self):
        self.run['conclusion'] = self.jobs[1]['conclusion'] = 'failure'
        self.assertEqual(self.publish(), ['failure', 'success'])
        self.statuses.pop()
        self.run['conclusion'] = self.jobs[1]['conclusion'] = 'success'
        for number, attempt in [(19, 9), (20, 1), (20, 3)]:
            self.run.update(run_number=number, run_attempt=attempt)
            for job in self.jobs:
                job['run_attempt'] = attempt
            self.assertEqual(self.publish(), ['success', 'success'] if attempt == 3 else [])

    def test_head_moves_while_reading_jobs(self):
        def fetch(path, body=None):
            if '/jobs?' in path:
                self.pr['head']['sha'] = MAIN
            return self.fetch(path, body)
        ci_status.publish(self.event, REPO, fetch)
        self.assertFalse(self.posts)

    def test_writer_is_completed_only_and_trusted(self):
        text = (Path(__file__).parents[1] / 'workflows/ci-status.yml').read_text()
        for expected in ('workflow_run:', 'types: [completed]', 'ref: refs/heads/main',
                         'github.ref_protected', 'persist-credentials: false', 'concurrency:',
                         "workflow_run.conclusion == 'success'", "workflow_run.conclusion == 'failure'",
                         "workflow_run.conclusion == 'cancelled'",
                         'queue: max', 'cancel-in-progress: false', 'statuses: write'):
            self.assertIn(expected, text)
        for forbidden in ('pull_request:', 'issue_comment:', 'pull_request_target:',
                          'download-artifact', 'head_sha', 'head_repository'):
            self.assertNotIn(forbidden, text)


if __name__ == '__main__':
    unittest.main()
