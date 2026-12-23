# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import unittest
from copy import deepcopy
from pathlib import Path

import ci_status
from integration_verdict import ALLOCATION_MESSAGE

REPO = 'owner/repo'
SHA = 'a' * 40
MAIN = 'b' * 40
TITLE = f'Approved integration #12 /check {SHA}'
PR_TITLE = 'PR #12 integration'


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
        self.annotations = []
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
            'check-runs/4/annotations?per_page=100&page=1': self.annotations,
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

    def test_no_runner_skip_preserves_verdict_results(self):
        self.jobs.append(dict(self.jobs[1], name='macOS', runner_id=None, conclusion='skipped'))
        self.assertEqual(self.publish(), ['success', 'success'])
        for post in self.posts:
            self.assertEqual(post['description'], 'Integration run #20 attempt 2')
        self.statuses.clear()
        self.run['conclusion'] = self.jobs[2]['conclusion'] = 'failure'
        self.assertEqual(self.publish(), ['success', 'failure'])

    def test_only_confirmed_first_attempt_allocation_failure_passes(self):
        self.run.update(run_attempt=1, conclusion='failure')
        for i, job in enumerate(self.jobs, 1):
            job.update(id=i, run_attempt=1, steps=[])
        self.jobs[1]['steps'].append(dict(name='Record skipped macOS jobs',
                                          status='completed', conclusion='success'))
        self.assertEqual(self.publish(), ['failure', 'failure'])
        self.statuses.clear()
        self.jobs.append(dict(self.jobs[0], id=4, name='Flutter AOT reference (macOS)',
                              conclusion='failure', runner_id=0, runner_name='',
                              labels=['macos-15'], check_run_url='/check-runs/4'))
        self.assertEqual(self.publish(), ['failure', 'failure'])
        self.statuses.clear()
        self.annotations.append(dict(annotation_level='failure', message=ALLOCATION_MESSAGE))
        self.assertEqual(self.publish(), ['success', 'success'])
        self.statuses.clear()
        self.jobs.append(dict(self.jobs[0], id=5, name='Linux', conclusion='failure'))
        self.assertEqual(self.publish(), ['failure', 'failure'])
        self.jobs.pop()
        self.run['run_attempt'] = self.jobs[1]['run_attempt'] = 2
        self.assertEqual(self.publish(), ['failure', 'failure'])

    def test_legacy_runner_status_fences_older_events(self):
        self.statuses.append(dict(context='Compose Integration Tests', state='pending',
                                  description='Integration run #20 attempt 2: macOS runner unavailable'))
        for number, attempt, expected in ((19, 9, []), (20, 1, []), (20, 3, ['success', 'success'])):
            with self.subTest(number=number, attempt=attempt):
                self.run.update(run_number=number, run_attempt=attempt)
                for job in self.jobs:
                    job['run_attempt'] = attempt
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
                         'queue: max', 'cancel-in-progress: false', 'statuses: write',
                         'actions: read', 'checks: read', 'python3 -I', '/.github/scripts/ci_status.py',
                         '/.github/scripts/ci_recheck.py', '/.github/scripts/integration_verdict.py'):
            self.assertIn(expected, text)
        for forbidden in ('pull_request:', 'issue_comment:', 'pull_request_target:', 'actions: write',
                          "workflow_run.conclusion == 'cancelled'", 'download-artifact', 'head_sha', 'head_repository'):
            self.assertNotIn(forbidden, text)


if __name__ == '__main__':
    unittest.main()
