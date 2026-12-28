# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import re
import unittest
from pathlib import Path

import ci_cancel_merged

WORKFLOWS = Path(__file__).resolve().parents[1] / 'workflows'
REPO, FORK = 1, 2


def run(run_id, event='pull_request', branch='fix/a', repo=REPO, status='in_progress', title=''):
    return dict(id=run_id, event=event, head_branch=branch, head_repository=repo and dict(id=repo),
                status=status, display_title=title)


def closed(merged=True, repo=REPO, branch='fix/a', sha='a' * 40, number=7):
    return dict(number=number, merged_at=merged and '2026-12-28T20:22:15Z' or None, merge_commit_sha=sha,
                head=dict(ref=branch, repo=repo and dict(id=repo)))


class CancelMergedTests(unittest.TestCase):
    def cancel(self, pr, runs, accepted=True):
        self.fetched, self.posted = [], []

        def fetch(path):
            self.fetched.append(path)
            if path.startswith('pulls?'):
                return [closed(sha='b' * 40, branch='fix/b', number=8), pr]
            kind = re.search(r'event=(\w+)', path)[1]
            return dict(workflow_runs=[r for r in runs if r['event'] == kind])

        def post(path):
            self.posted.append(path)
            return accepted

        return ci_cancel_merged.cancel_merged('a' * 40, fetch, post)

    def test_cancels_only_unfinished_runs_of_the_merged_pr(self):
        runs = [run(i, status=status) for i, status in
                enumerate(('queued', 'in_progress', 'pending', 'waiting', 'requested', 'completed'), 1)]
        runs += [run(10, branch='fix/b'), run(11, repo=FORK), run(12, repo=None),
                 run(13, event='push'), run(14, event='workflow_run'),
                 run(20, event='issue_comment', branch='main', title='Approved integration #7 /check abc'),
                 run(21, event='issue_comment', branch='main', title='Approved integration #70 /check abc'),
                 run(22, event='issue_comment', branch='main', title='Integration Tests')]
        self.assertEqual(self.cancel(closed(), runs), ([1, 2, 3, 4, 5, 20], []))
        self.assertEqual(self.posted[0], 'actions/runs/1/cancel')

    def test_cancels_runs_of_a_fork(self):
        runs = [run(1), run(2, repo=FORK)]
        self.assertEqual(self.cancel(closed(repo=FORK), runs), ([2], []))

    def test_leaves_a_pr_closed_without_merging_alone(self):
        self.assertEqual(self.cancel(closed(merged=False), [run(1)]), ([], []))
        self.assertEqual(len(self.fetched), 1)

    def test_ignores_a_push_without_a_pull_request(self):
        self.assertEqual(self.cancel(closed(sha='c' * 40), [run(1)]), ([], []))
        self.assertEqual(self.posted, [])

    def test_reports_refused_requests_and_escapes_the_branch(self):
        self.assertEqual(self.cancel(closed(branch='a&b#c'), [run(1, branch='a&b#c')], accepted=False), ([], [1]))
        self.assertIn('branch=a%26b%23c', self.fetched[1])

    def test_workflow_runs_for_merges_with_a_token_that_can_cancel(self):
        source = (WORKFLOWS / 'ci-cancel-merged.yml').read_text()
        # GitHub refuses to start pull_request_target workflows here.
        self.assertNotIn('  pull_request_target:', source)
        self.assertIn('  push:\n    branches: [main]\n', source)
        self.assertIn('      actions: write\n', source)
        self.assertEqual(source.count('uses:'), 1)
        self.assertEqual(re.findall(r'run: (.*)', source), ['python3 -I .github/scripts/ci_cancel_merged.py'])

    def test_title_matches_the_integration_run_name(self):
        source = (WORKFLOWS / 'integration.yml').read_text()
        self.assertIn("format('Approved integration #{0} {1}', github.event.issue.number", source)


if __name__ == '__main__':
    unittest.main()
