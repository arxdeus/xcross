# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location(
    'swap', Path(__file__).with_name('replace_windows_assets.py'))
swap = importlib.util.module_from_spec(spec)
spec.loader.exec_module(swap)


def expected(signed):
    files = {'notes.txt': b'unrelated'}
    sums = b''
    for name in ('xcross-linux-x64.tar.gz', 'xcross-linux-arm64.tar.gz',
                 'xcross-windows-x64.zip', 'xcross-windows-arm64.zip'):
        folder = 'signed' if signed and name.endswith('.zip') else 'dist'
        files[name] = (folder + name).encode()
        checksum = hashlib.sha256(files[name]).hexdigest()
        files[name + '.sha256'] = f'{checksum} *{name}\n'.encode()
        sums += f'{checksum}  {name}\n'.encode()
    files['SHA256SUMS.txt'] = sums
    return files


class SwapTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(tmp.name)
        for folder, signed in [('dist', False), ('signed', True)]:
            Path(folder).mkdir()
            for name, data in expected(signed).items():
                if name.endswith('.zip') or (not signed and name.endswith('.tar.gz')):
                    (Path(folder) / name).write_bytes(data)
        self.release = dict(id=42, tag_name='v1.2.3', draft=False, immutable=False)
        self.files = dict(enumerate(expected(False).items(), 1))
        self.writes = []
        self.fail = None
        self.corrupt = False
        env = patch.dict(os.environ, GH_TOKEN='fake', GITHUB_REPOSITORY='a/b', GITHUB_REF_NAME='v1.2.3',
                         RELEASE_ID='42', GITHUB_RUN_ID='123')
        gh = patch.object(swap.subprocess, 'check_output', self.gh)
        https = patch.object(swap, 'HTTPSConnection')
        self.https = https.start()
        self.addCleanup(https.stop)
        self.https.return_value.request.side_effect = self.upload
        self.https.return_value.getresponse.return_value.status = 201
        for mock in (env, gh):
            mock.start()
            self.addCleanup(mock.stop)

    def upload(self, method, url, body, headers):
        self.https.assert_called_with('uploads.github.com', timeout=300)
        self.assertEqual(headers['Authorization'], 'Bearer fake')
        data = body.read()
        self.assertEqual(headers['Content-Length'], str(len(data)))
        self.assertEqual(method, 'POST')
        self.gh(['gh', 'api', '--method', method, url, data])

    def gh(self, command):
        self.assertEqual(command[:3], ['gh', 'api', '--method'])
        method, url, *args = command[3:]
        base = 'repos/a/b/releases'
        if method == 'GET':
            self.assertEqual(url, base + '/42')
            assets = [dict(id=i, name=n, state='uploaded',
                           digest='sha256:' + hashlib.sha256(data).hexdigest())
                      for i, (n, data) in self.files.items()]
            return json.dumps(dict(self.release, assets=assets))
        self.writes.append(method)
        if method == 'POST':
            prefix = '/' + base + '/42/assets?name='
            self.assertTrue(url.startswith(prefix))
            name = url[len(prefix):]
            self.assertNotIn(name, dict(self.files.values()))
            self.assertTrue(name.endswith('.tmp'))
            data, = args
            self.files[max(self.files) + 1] = (name, b'bad' if self.corrupt else data)
        else:
            i = int(url.split('/')[-1])
            self.assertEqual(url, f'{base}/assets/{i}')
            old, data = self.files[i]
            if method == 'PATCH':
                self.assertEqual(args[0], '-f')
                name = args[1].removeprefix('name=')
                if old != name:
                    self.assertNotIn(name, dict(self.files.values()))
                self.files[i] = (name, data)
            else:
                self.assertEqual(method, 'DELETE')
                self.assertTrue(old.startswith('backup-123-'))
                self.assertTrue(old.endswith('.tmp'))
                del self.files[i]
        if len(self.writes) == self.fail:
            raise RuntimeError('lost response')
        return b''

    def test_swap_and_repeat(self):
        swap.main()
        self.assertEqual(dict(self.files.values()), expected(True))
        self.assertEqual(self.writes, ['POST'] * 5 + ['PATCH'] * 10 + ['DELETE'] * 5)
        self.writes.clear()
        swap.main()
        self.assertFalse(self.writes)

    def test_refuse_wrong_release_or_digest(self):
        for field, value in [('id', 43), ('tag_name', 'v1.2.4'), ('draft', True),
                             ('immutable', True)]:
            with patch.dict(self.release, {field: value}), self.assertRaises(RuntimeError):
                swap.main()
        for i, (name, _) in list(self.files.items())[1:]:
            with patch.dict(self.files, {i: (name, b'bad')}), self.assertRaises(RuntimeError):
                swap.main()
        self.assertFalse(self.writes)

    def test_bad_stage_never_promoted(self):
        self.corrupt = True
        with self.assertRaises(RuntimeError):
            swap.main()
        self.assertEqual(set(self.writes), {'POST'})

    def test_retry_after_upload_failure(self):
        self.retry(3)

    def test_reverse_partial_swap(self):
        self.retry(9)

    def test_interrupted_between_renames(self):
        swap.main()
        for i, (name, data) in list(self.files.items()):
            if name == swap.SUMS:
                self.files[i] = ('stage-123-' + name + '.tmp', data)
                self.files[99] = ('backup-123-' + name + '.tmp', expected(False)[name])
        self.writes.clear()
        swap.main()
        self.assertEqual(self.writes, ['PATCH', 'DELETE'])
        self.assertEqual(dict(self.files.values()), expected(True))

    def test_resume_cleanup(self):
        self.retry(17)

    def retry(self, fail):
        self.fail = fail
        with self.assertRaisesRegex(RuntimeError, 'lost response'):
            swap.main()
        for name, data in expected(fail > 15).items():
            self.assertEqual(dict(self.files.values())[name], data)
        swap.main()
        self.assertEqual(dict(self.files.values()), expected(True))


if __name__ == '__main__':
    unittest.main()
