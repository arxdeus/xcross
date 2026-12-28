# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Cancel the unfinished runs of a merged pull request."""

import json
import os
import subprocess
import sys
from urllib.parse import urlencode


def unfinished(pr, runs):
    """The ids of the runs that test pr and are not completed.

    Pushes to the base branch are other events, so their runs are kept.
    """
    # Set by run-name in integration.yml. These runs belong to the default branch.
    approved = f"Approved integration #{pr['number']} "
    ids = []
    for run in runs:
        if run['status'] == 'completed':
            continue
        # Forks can use the same branch name, and a deleted fork has no repository.
        same_repo = ((run.get('head_repository') or {}).get('id')
                     == (pr['head'].get('repo') or {}).get('id'))
        if ((run['event'] == 'pull_request' and run['head_branch'] == pr['head']['ref'] and same_repo)
                or (run['event'] == 'issue_comment' and run['display_title'].startswith(approved))):
            ids.append(run['id'])
    return ids


def merged_pull(sha, pulls):
    """The pull request whose merge created the commit sha, if any."""
    return next((pr for pr in pulls if pr['merged_at'] and pr['merge_commit_sha'] == sha), None)


def cancel_merged(sha, fetch, post):
    pr = merged_pull(sha, fetch('pulls?state=closed&sort=updated&direction=desc&per_page=50'))
    if pr is None:
        return [], []
    print(f"{sha} merged #{pr['number']}")
    queries = (dict(event='pull_request', branch=pr['head']['ref']), dict(event='issue_comment'))
    runs = [run for query in queries
            for run in fetch('actions/runs?' + urlencode(dict(query, per_page=100)))['workflow_runs']]
    cancelled, failed = [], []
    for run_id in unfinished(pr, runs):
        (cancelled if post(f'actions/runs/{run_id}/cancel') else failed).append(run_id)
    return cancelled, failed


def main():
    repository = os.environ['GITHUB_REPOSITORY']

    def fetch(path):
        return json.loads(subprocess.check_output(['gh', 'api', f'repos/{repository}/{path}'], timeout=45))

    def post(path):
        return subprocess.run(['gh', 'api', '--method', 'POST', f'repos/{repository}/{path}'],
                              timeout=30).returncode == 0

    cancelled, failed = cancel_merged(os.environ['GITHUB_SHA'], fetch, post)
    print('Cancelled runs:', cancelled or 'none')
    # A run can finish between the listing and the request.
    failed = [run_id for run_id in failed if fetch(f'actions/runs/{run_id}')['status'] != 'completed']
    if failed:
        sys.exit(f'Could not cancel runs: {failed}')


if __name__ == '__main__':
    main()
