# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Download the two Windows packages from a completed SignPath request."""

import json
import os
import shutil
import stat
from contextlib import closing
from http.client import HTTPSConnection
from pathlib import Path
from tempfile import TemporaryFile
from uuid import UUID
from zipfile import ZipFile

PACKAGES = {'xcross-windows-x64.zip', 'xcross-windows-arm64.zip'}


def get(path, token, output):
    # Use a fixed origin and never follow redirects or links from the response.
    with closing(HTTPSConnection('app.signpath.io', timeout=300)) as connection:
        connection.request('GET', path, headers={'Authorization': f'Bearer {token}'})
        with connection.getresponse() as response:
            if response.status != 200:
                raise RuntimeError(f'SignPath returned HTTP {response.status}')
            if output is None:
                return json.load(response)
            shutil.copyfileobj(response, output)


def extract(file):
    with ZipFile(file) as archive:
        members = archive.infolist()
        if len(members) != len(PACKAGES) or {m.orig_filename for m in members} != PACKAGES:
            raise ValueError('Unexpected signed artifact contents')
        for member in members:
            if stat.S_IFMT(member.external_attr >> 16) not in (0, stat.S_IFREG):
                raise ValueError('Expected regular files')
        directory = Path('signed')
        directory.mkdir()
        for name in PACKAGES:
            with archive.open(name) as source, (directory / name).open('xb') as target:
                shutil.copyfileobj(source, target)


def main():
    org = UUID(os.environ['SIGNPATH_ORGANIZATION_ID'])
    request = UUID(os.environ['REQUEST_ID'])
    token = os.environ['SIGNPATH_API_TOKEN']
    if not token.strip():
        raise ValueError('Missing SignPath token')
    event = os.environ['GITHUB_EVENT_NAME']
    if event == 'push':
        policy = 'release-signing'
        version = os.environ['GITHUB_REF_NAME'].removeprefix('v')
    elif event == 'workflow_dispatch':
        policy = 'test-signing'
        version = 'unreleased'
    else:
        raise ValueError('Unexpected GitHub event')

    path = f'/Api/v1/{org}/SigningRequests/{request}'
    data = get(path, token, None)
    expected = {'status': 'Completed', 'projectSlug': 'xcross', 'signingPolicySlug': policy}
    for key, value in expected.items():
        if data.get(key) != value:
            raise ValueError(f'Unexpected SignPath {key}')
    parameters = data.get('parameters')
    if not version or not isinstance(parameters, dict) or parameters.get('version') != version:
        raise ValueError('Unexpected SignPath version')

    with TemporaryFile() as artifact:
        get(path + '/SignedArtifact', token, artifact)
        extract(artifact)


if __name__ == '__main__':
    main()
