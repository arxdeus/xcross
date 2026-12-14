# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Verify the release tag matches the checkout SHA and belongs to protected main."""

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def sha(value):
    require(re.fullmatch('[0-9a-f]{40}', value), 'Expected a full SHA')
    return value


def target(get, event, ref, event_sha, payload):
    sha(event_sha)
    require(event == 'push' and payload['deleted'] is False and
            re.fullmatch(r'refs/tags/v[0-9]+\.[0-9]+\.[0-9]+', ref),
            'Expected a release tag push')
    live = get('git/ref/' + ref.removeprefix('refs/'))
    require(live['ref'] == ref, 'Unexpected ref')
    obj = live['object']
    tip = sha(obj['sha'])
    for _ in range(10):
        if obj['type'] == 'commit':
            commit = sha(obj['sha'])
            require(event_sha == commit and payload['after'] in (tip, commit),
                    'Release tag moved or does not match the push')
            return commit
        require(obj['type'] == 'tag', 'Not a commit or annotated tag')
        obj = get('git/tags/' + sha(obj['sha']))['object']
    raise ValueError('Too many nested tags')


def require_on_main(get, commit):
    sha(commit)
    branch = get('branches/main')
    require(branch['name'] == 'main' and branch['protected'] is True, 'Expected protected main')
    main = sha(branch['commit']['sha'])
    if commit != main:
        comparison = get(f'compare/{commit}...{main}?per_page=1')
        require(comparison['merge_base_commit']['sha'] == commit, 'Target not on main')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.parse_args()
    repo = os.environ['GITHUB_REPOSITORY']

    def get(path):
        return json.loads(subprocess.check_output(
            ['gh', 'api', '--method', 'GET', f'repos/{repo}/{path}']))

    payload = json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_text())
    event = os.environ['GITHUB_EVENT_NAME']
    ref = os.environ['GITHUB_REF']
    event_sha = os.environ['GITHUB_SHA']
    commit = target(get, event, ref, event_sha, payload)
    require_on_main(get, commit)


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        sys.exit(f'Release preflight failed: {error}')
