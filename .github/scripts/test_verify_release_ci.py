# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import json
import os
import sys
import unittest
from pathlib import Path
from unittest.mock import call, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

from verify_release_ci import main, require_on_main, target

SHA = 'a' * 40
TAG = 'b' * 40
MAIN = 'c' * 40
REF = 'refs/tags/v1.2.3'
REPO = 'org/repo'


class ReleaseTargetTest(unittest.TestCase):
    def setUp(self):
        self.refs = {
            'git/ref/tags/v1.2.3': {'ref': REF, 'object': {'type': 'tag', 'sha': TAG}},
            'git/tags/' + TAG: {'object': {'type': 'commit', 'sha': SHA}},
        }

    def push(self, ref=REF, event_sha=SHA, after=TAG, deleted=False):
        return target(self.refs.__getitem__, 'push', ref, event_sha,
                      {'after': after, 'deleted': deleted})

    def test_annotated_and_lightweight(self):
        self.assertEqual(self.push(), SHA)
        self.assertEqual(self.push(after=SHA), SHA)
        self.refs['git/ref/tags/v1.2.3']['object'] = {'type': 'commit', 'sha': SHA}
        self.assertEqual(self.push(after=SHA), SHA)

    def test_invalid_pushes(self):
        for change in (dict(ref='refs/tags/v1'), dict(event_sha=MAIN), dict(after=MAIN),
                       dict(event_sha=TAG), dict(deleted=True), dict(event_sha='latest')):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.push(**change)
        self.refs['git/tags/' + TAG]['object']['type'] = 'tree'
        with self.assertRaises(ValueError):
            self.push()

    def test_non_push(self):
        with self.assertRaises(ValueError):
            target(self.refs.__getitem__, 'workflow_dispatch', REF, SHA, {})

    def test_tag_moved_before_publication(self):
        self.assertEqual(self.push(), SHA)
        self.refs['git/ref/tags/v1.2.3']['object'] = {'type': 'commit', 'sha': MAIN}
        with self.assertRaisesRegex(ValueError, 'Release tag moved'):
            self.push(after=SHA)

    def test_read_only_preflight(self):
        env = dict(GITHUB_REPOSITORY=REPO, GITHUB_EVENT_NAME='push', GITHUB_REF=REF,
                   GITHUB_SHA=SHA, GITHUB_EVENT_PATH='event.json')
        self.refs['branches/main'] = {'name': 'main', 'protected': True, 'commit': {'sha': MAIN}}
        self.refs[f'compare/{SHA}...{MAIN}?per_page=1'] = {'merge_base_commit': {'sha': SHA}}
        payload = json.dumps({'deleted': False, 'after': TAG})
        with patch.dict(os.environ, env, clear=True), patch.object(sys, 'argv', ['validator']), \
                patch.object(Path, 'read_text', return_value=payload), \
                patch('subprocess.check_output', side_effect=map(json.dumps, self.refs.values())) as api:
            main()
        self.assertEqual(api.call_args_list, [
            call(['gh', 'api', '--method', 'GET', f'repos/{REPO}/{path}']) for path in self.refs
        ])


class ProtectedMainTest(unittest.TestCase):
    def setUp(self):
        self.branch = {'name': 'main', 'protected': True, 'commit': {'sha': MAIN}}
        self.responses = {'branches/main': self.branch}

    def test_protected_tip(self):
        require_on_main(self.responses.__getitem__, MAIN)

    def test_unprotected_or_renamed_tip(self):
        for change in (dict(protected=False), dict(name='other')):
            with self.subTest(change=change), self.assertRaisesRegex(ValueError, 'protected main'):
                require_on_main({'branches/main': {**self.branch, **change}}.__getitem__, MAIN)

    def test_off_main(self):
        self.responses[f'compare/{SHA}...{MAIN}?per_page=1'] = {'merge_base_commit': {'sha': TAG}}
        with self.assertRaisesRegex(ValueError, 'not on main'):
            require_on_main(self.responses.__getitem__, SHA)


if __name__ == '__main__':
    unittest.main()
