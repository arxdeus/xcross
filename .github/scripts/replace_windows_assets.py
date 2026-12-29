# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Publish verified signed Windows archives without deleting live assets first."""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from contextlib import closing
from http.client import HTTPSConnection


LINUX = ('xcross-linux-x64.tar.gz', 'xcross-linux-arm64.tar.gz')
WINDOWS = ('xcross-windows-x64.zip', 'xcross-windows-arm64.zip')
SUMS = 'SHA256SUMS.txt'


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(chunk)
    return 'sha256:' + h.hexdigest()


def manifest(windows_dir, output, original=None):
    # Match release.yml: text mode for the list, binary for individual sums.
    files = {}
    lines = []
    for name in LINUX + WINDOWS:
        path = (windows_dir if name in WINDOWS else Path('dist')) / name
        checksum = original[name][1] if original and name in LINUX else digest(path)
        files[name] = (path, checksum)
        value = checksum.split(':')[1]
        lines.append(f'{value}  {name}\n')
        sidecar = output / (name + '.sha256')
        sidecar.write_bytes(f'{value} *{name}\n'.encode())
        files[sidecar.name] = (sidecar, digest(sidecar))
    sums = output / SUMS
    sums.write_bytes(''.join(lines).encode())
    files[SUMS] = (sums, digest(sums))
    return files


def api(method, endpoint, *args):
    data = subprocess.check_output(['gh', 'api', '--method', method, endpoint, *args])
    return json.loads(data) if data else None


def upload(endpoint, path):
    headers = {
        'Authorization': 'Bearer ' + os.environ['GH_TOKEN'],
        'User-Agent': 'xcross-release',
        'Content-Type': 'application/octet-stream',
        'Content-Length': str(path.stat().st_size),
    }
    with closing(HTTPSConnection('uploads.github.com', timeout=300)) as conn:
        with path.open('rb') as body:
            conn.request('POST', endpoint, body, headers)
        response = conn.getresponse()
        if response.status != 201:
            raise RuntimeError(f'Upload failed for {path.name}: HTTP {response.status}')


def publish(original, desired):
    repo = os.environ['GITHUB_REPOSITORY']
    tag = os.environ['GITHUB_REF_NAME']
    release_id = os.environ['RELEASE_ID']
    run = os.environ['GITHUB_RUN_ID']
    if not (re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', tag)
            and re.fullmatch(r'[1-9][0-9]*', release_id)
            and re.fullmatch(r'[1-9][0-9]*', run)):
        raise ValueError('Invalid release tag, release ID or run ID')
    base = f'repos/{repo}/releases'
    targets = (*WINDOWS, *(n + '.sha256' for n in WINDOWS), SUMS)
    changes = [n for n in targets if original[n][1] != desired[n][1]]
    stage = {name: f'stage-{run}-{name}.tmp' for name in changes}
    backup = {name: f'backup-{run}-{name}.tmp' for name in changes}

    def snapshot():
        release = api('GET', f'{base}/{release_id}')
        if (release['id'] != int(release_id) or release['tag_name'] != tag
                or release['draft'] is not False or release['immutable'] is not False):
            raise RuntimeError('Unexpected, draft or immutable release')
        assets = {a['name']: a for a in release['assets']}
        if len(assets) != len(release['assets']):
            raise RuntimeError('Duplicate release asset names')
        for name in desired:
            live = assets.get(name)
            old = assets.get(backup.get(name))
            staged = assets.get(stage.get(name))
            if not live and not old:
                raise RuntimeError(f'Missing original: {name}')
            for asset, allowed in ((live, (original[name][1], desired[name][1])),
                                   (old, (original[name][1],)),
                                   (staged, (desired[name][1],))):
                if asset and (asset['state'] != 'uploaded' or asset.get('digest') not in allowed):
                    raise RuntimeError(f"Unexpected state or digest: {asset['name']}")
        return assets

    def rename(asset, name):
        api('PATCH', f"{base}/assets/{asset['id']}", '-f', f'name={name}')

    assets = snapshot()
    pending = [n for n in changes if assets.get(n, {}).get('digest') != desired[n][1]]
    for name in pending:
        if stage[name] not in assets:
            upload(f'/{base}/{release_id}/assets?name={stage[name]}', desired[name][0])

    # Re-read all staged digests before touching any public name. Run-scoped
    # names let a retry resume even if killed between two PATCH requests.
    if pending:
        assets = snapshot()
        for name in pending:
            if stage[name] not in assets or (name in assets and backup[name] in assets):
                raise RuntimeError(f'Unexpected staging state: {name}')
    undo = []
    try:
        for name in pending:
            # Record before PATCH: a lost response may still mean success.
            if name in assets:
                undo.append((assets[name], name))
                rename(assets[name], backup[name])
            else:
                undo.append((assets[backup[name]], name))
            undo.append((assets[stage[name]], stage[name]))
            rename(assets[stage[name]], name)
        final = snapshot()
        for name in desired:
            if final.get(name, {}).get('digest') != desired[name][1]:
                raise RuntimeError(f'Failed final verification: {name}')
    except Exception:
        for asset, name in reversed(undo):
            try:
                rename(asset, name)
            except Exception as error:
                print(f'Could not restore {name}: {error}', file=sys.stderr)
        raise

    # Cleanup is outside rollback: all public names are now verified.
    for name in changes:
        for temporary in (backup[name], stage[name]):
            if temporary in final:
                api('DELETE', f"{base}/assets/{final[temporary]['id']}")


def main():
    with tempfile.TemporaryDirectory() as old, tempfile.TemporaryDirectory() as new:
        original = manifest(Path('dist'), Path(old))
        publish(original, manifest(Path('signed'), Path(new), original))


if __name__ == '__main__':
    main()
