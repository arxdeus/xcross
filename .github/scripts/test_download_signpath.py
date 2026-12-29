# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import call, patch
from zipfile import ZipFile

import download_signpath

ORG = '12345678-1234-1234-1234-123456789abc'
REQUEST = '87654321-4321-4321-4321-123456789abc'
X64 = 'xcross-windows-x64.zip'
ARM = 'xcross-windows-arm64.zip'


def response(body, status=200):
    stream = io.BytesIO(body)
    stream.status = status
    return stream


def bundle(*names):
    stream = io.BytesIO()
    with ZipFile(stream, 'w') as archive:
        for name in names:
            archive.writestr(name, name.encode())
    return stream.getvalue()


class DownloadTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(temp.name)
        env = patch.dict(os.environ, SIGNPATH_ORGANIZATION_ID=ORG, REQUEST_ID=REQUEST,
                         SIGNPATH_API_TOKEN='test', GITHUB_EVENT_NAME='push',
                         GITHUB_REF_NAME='v1.2.3')
        env.start()
        self.addCleanup(env.stop)
        network = patch.object(download_signpath, 'HTTPSConnection')
        self.network = network.start()
        self.addCleanup(network.stop)
        self.metadata = dict(status='Completed', projectSlug='xcross',
                             signingPolicySlug='release-signing', parameters={'version': '1.2.3'},
                             signedArtifactLink='https://invalid.example/steal')

    def run_download(self, *names, **changes):
        data = json.dumps(dict(self.metadata, **changes)).encode()
        self.network.return_value.getresponse.side_effect = [
            response(data), response(bundle(*names))]
        download_signpath.main()

    def test_release(self):
        self.run_download(X64, ARM)
        path = f'/Api/v1/{ORG}/SigningRequests/{REQUEST}'
        headers = {'Authorization': 'Bearer test'}
        self.assertEqual(self.network.call_args_list, [call('app.signpath.io', timeout=300)] * 2)
        self.assertEqual(self.network.return_value.request.call_args_list, [
            call('GET', path, headers=headers), call('GET', path + '/SignedArtifact', headers=headers)])
        for name in (X64, ARM):
            self.assertEqual((Path('signed') / name).read_bytes(), name.encode())

    def test_manual(self):
        os.environ['GITHUB_EVENT_NAME'] = 'workflow_dispatch'
        self.run_download(ARM, X64, signingPolicySlug='test-signing', parameters={'version': 'unreleased'})
        self.assertTrue((Path('signed') / ARM).is_file())

    def test_invalid_inputs(self):
        for key in ('SIGNPATH_ORGANIZATION_ID', 'REQUEST_ID', 'GITHUB_EVENT_NAME', 'SIGNPATH_API_TOKEN'):
            with self.subTest(key=key), patch.dict(os.environ, {key: ''}), self.assertRaises(ValueError):
                download_signpath.main()
        self.network.assert_not_called()

    def test_wrong_request(self):
        for changes in (dict(status='Pending'), dict(projectSlug='other'),
                        dict(signingPolicySlug='test-signing'), dict(parameters=None),
                        dict(parameters={'version': '1.2.4'})):
            self.network.reset_mock()
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                self.run_download(**changes)
            self.network.return_value.request.assert_called_once()

    def test_redirect(self):
        self.network.return_value.getresponse.return_value = response(b'', 302)
        with self.assertRaises(RuntimeError):
            download_signpath.main()
        self.network.return_value.request.assert_called_once()

    def test_wrong_members(self):
        for names in ((ARM,), (X64, ARM, 'extra'), ('../' + ARM, X64), ('nested/' + ARM, X64)):
            with self.subTest(names=names), self.assertRaises(ValueError):
                self.run_download(*names)
            self.assertFalse(Path('signed').exists())

    def test_existing_directory(self):
        Path('signed').mkdir()
        with self.assertRaises(FileExistsError):
            self.run_download(X64, ARM)


if __name__ == '__main__':
    unittest.main()
