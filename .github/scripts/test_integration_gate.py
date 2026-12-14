# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("gate", ROOT / ".github/actions/integration-gate/gate.py")
gate = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(gate)

REPO = "owner/repo"


SHA = 'ab12' * 10
MAIN = dict(REPOSITORY=REPO, EVENT_SHA='1' * 40, GITHUB_REF='refs/heads/main',
            GITHUB_WORKFLOW_REF=f'{REPO}/.github/workflows/integration.yml@refs/heads/main')
COMMENT = dict(MAIN, EVENT_NAME='issue_comment', EVENT_ACTION='created', COMMENT_AUTHOR='alice',
               COMMENT_AUTHOR_ID='42', COMMENT_BODY=f'/check {SHA}', ISSUE_IS_PR='true',
               ISSUE_NUMBER='7', GITHUB_TRIGGERING_ACTOR='bob')
DENIED = dict(run=False, trusted=False, sha='', pr='')
APPROVED = dict(run=True, trusted=True, sha=SHA, pr='7')


class GateTests(unittest.TestCase):
    def setUp(self):
        self.access = {'permission': 'write', 'user': {'id': 42}}
        self.pull = {
            'number': 7, 'state': 'open', 'draft': False,
            'base': {'repo': {'full_name': REPO}, 'ref': 'main'},
            'head': {'repo': {'full_name': 'fork/repo'}, 'sha': SHA},
        }

    def fetch(self, path):
        return {
            f'repos/{REPO}/collaborators/alice/permission': self.access,
            f'repos/{REPO}/pulls/7': self.pull,
        }[path]

    def test_control_ref(self):
        for event in ('push', 'schedule', 'workflow_dispatch', 'issue_comment'):
            env = dict(COMMENT, EVENT_NAME=event)
            if event != 'issue_comment':
                self.assertEqual(gate.resolve(env, self.fail), dict(APPROVED, sha=MAIN['EVENT_SHA'], pr=''))
            for change in ({'GITHUB_REF': 'refs/tags/main'}, {'GITHUB_REF': 'refs/heads/dev'},
                           {'GITHUB_WORKFLOW_REF': MAIN['GITHUB_WORKFLOW_REF'].replace('main', 'dev')},
                           {'REPOSITORY': 'other/repo'}):
                self.assertEqual(gate.resolve({**env, **change}, self.fail), DENIED)
        self.assertEqual(gate.resolve(dict(MAIN, EVENT_NAME='unknown'), self.fail), DENIED)

    def test_release_tag_push(self):
        ref = 'refs/tags/v12.0.34'
        release = f'{REPO}/.github/workflows/release.yml'
        env = dict(COMMENT, EVENT_NAME='push', GITHUB_REF=ref, GITHUB_WORKFLOW_REF=f'{release}@{ref}')
        self.assertEqual(gate.resolve(env, self.fail), dict(APPROVED, sha=MAIN['EVENT_SHA'], pr=''))
        for event in ('workflow_dispatch', 'schedule', 'issue_comment'):
            self.assertEqual(gate.resolve(dict(env, EVENT_NAME=event), self.fail), DENIED)
        for caller in (f'{release}@refs/tags/v12.0.35', f'{release}@refs/heads/main',
                       f'{REPO}/.github/workflows/ci-full.yml@{ref}',
                       f'{REPO}/.github/workflows/integration.yml@{ref}',
                       f'fork/repo/.github/workflows/release.yml@{ref}'):
            with self.subTest(caller=caller):
                self.assertEqual(gate.resolve(dict(env, GITHUB_WORKFLOW_REF=caller), self.fail), DENIED)
        for bad in ('refs/heads/v1.2.3', 'refs/tags/v1.2', 'refs/tags/v1.2.3-rc', 'refs/tags/v1x2x3'):
            with self.subTest(ref=bad):
                changed = dict(env, GITHUB_REF=bad, GITHUB_WORKFLOW_REF=f'{release}@{bad}')
                self.assertEqual(gate.resolve(changed, self.fail), DENIED)

    def test_release_main_dispatch_only(self):
        env = dict(COMMENT, GITHUB_WORKFLOW_REF=f'{REPO}/.github/workflows/release.yml@refs/heads/main')
        self.assertEqual(gate.resolve(dict(env, EVENT_NAME='workflow_dispatch'), self.fail),
                         dict(APPROVED, sha=MAIN['EVENT_SHA'], pr=''))
        for event in ('push', 'schedule', 'issue_comment'):
            self.assertEqual(gate.resolve(dict(env, EVENT_NAME=event), self.fail), DENIED)

    def test_full_workflow_is_not_an_approval_authority(self):
        env = dict(COMMENT, GITHUB_WORKFLOW_REF=f'{REPO}/.github/workflows/ci-full.yml@refs/heads/main')
        for event in ('workflow_dispatch', 'schedule'):
            self.assertTrue(gate.resolve(dict(env, EVENT_NAME=event), self.fail)['trusted'])
        self.assertEqual(gate.resolve(env, self.fail), DENIED)

    def test_pr_runs_merge_and_trusts_only_same_repository(self):
        for repo, trusted in ((REPO, True), ('fork/repo', False)):
            env = dict(MAIN, EVENT_NAME='pull_request', GITHUB_REF='refs/pull/7/merge',
                       PR_HEAD_REPO=repo, PR_HEAD_SHA=SHA, PR_NUMBER='7')
            self.assertEqual(gate.resolve(env, self.fail), dict(APPROVED, sha=MAIN['EVENT_SHA'], trusted=trusted))

    def test_exact_command_on_new_pr_comment_only(self):
        for body in ('', '/check', '/check abc', '/check ' + 'g' * 40, '/check ' + SHA[:-1],
                     '/check ' + SHA + '1', '/check ' + SHA + '\nextra', 'please /check ' + SHA):
            self.assertEqual(gate.resolve(dict(COMMENT, COMMENT_BODY=body), self.fail), DENIED)
        for change in ({'ISSUE_IS_PR': 'false'}, {'EVENT_ACTION': 'edited'}, {'ISSUE_NUMBER': '7/other'}):
            self.assertEqual(gate.resolve({**COMMENT, **change}, self.fail), DENIED)

    def test_authorized_same_repo_and_fork_head(self):
        for permission in ('write', 'maintain', 'admin'):
            self.access['permission'] = permission
            for repo in (REPO, 'fork/repo'):
                self.pull['head']['repo']['full_name'] = repo
                env = dict(COMMENT, COMMENT_BODY='/check ' + SHA.upper())
                self.assertEqual(gate.resolve(env, self.fetch), APPROVED)

    def test_association_does_not_grant_permission(self):
        for permission in ('none', 'read', 'triage', None):
            self.access['permission'] = permission
            for association in ('OWNER', 'MEMBER', 'COLLABORATOR'):
                env = dict(COMMENT, COMMENT_ASSOCIATION=association)
                self.assertEqual(gate.resolve(env, self.fetch), DENIED)

    def test_rerun_rechecks_original_author_and_live_fork_head(self):
        self.assertEqual(gate.resolve(COMMENT, self.fetch), APPROVED)
        rerun = dict(COMMENT, GITHUB_RUN_ATTEMPT='2')
        self.assertEqual(gate.resolve(rerun, self.fetch), APPROVED)
        self.access['permission'] = 'read'
        self.assertEqual(gate.resolve(rerun, self.fetch), DENIED)
        self.access.update(permission='admin', user={'id': 99})
        self.assertEqual(gate.resolve(rerun, self.fetch), DENIED)
        self.access['user']['id'] = 42
        self.pull['head']['sha'] = 'f' * 40
        self.assertEqual(gate.resolve(rerun, self.fetch), DENIED)

    def test_wrong_or_ineligible_pr(self):
        original = self.pull
        for change in ({'state': 'closed'}, {'draft': True}, {'draft': None}, {'number': 8},
                       {'base': dict(original['base'], ref='dev')},
                       {'base': dict(original['base'], repo={'full_name': 'other/repo'})},
                       {'head': {'repo': None, 'sha': SHA}}):
            with self.subTest(change=change):
                self.pull = {**original, **change}
                self.assertEqual(gate.resolve(COMMENT, self.fetch), DENIED)

    def test_action_preserves_audit_comment(self):
        action = Path(gate.__file__).with_name('action.yml').read_text()
        self.assertNotIn('DELETE', action)
        self.assertIn('github.event.comment.user.login', action)
        self.assertIn('github.event.comment.user.id', action)


if __name__ == '__main__':
    unittest.main()
