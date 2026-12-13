# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Select integration groups from the complete test-merge tree diff, not REST paths."""

import hashlib
import json
import os
import re
import subprocess
import sys
from graphlib import TopologicalSorter
from pathlib import Path

FAMILIES = {'flutter', 'compose'}


def affected(diff):
    # --no-renames represents a move as deletion + addition. Deletions,
    # submodule changes and any unfamiliar status/path always expand to Full.
    fields = diff.split(b'\0')
    if len(fields) < 3 or fields.pop() or len(fields) % 2:
        return FAMILIES
    selected = set()
    for status, raw in zip(fields[::2], fields[1::2]):
        path = os.fsdecode(raw)
        if status not in (b'A', b'M') or not path.isprintable():
            return FAMILIES
        if path in ('README.md', 'CHANGELOG.md') or (path.startswith('docs/') and path.endswith('.md')):
            continue
        if not path.startswith(('packages/xcross/lib/src/', 'packages/xcross/test/')):
            return FAMILIES
        matches = FAMILIES.intersection(path.split('/')[:-1])
        if not matches:
            return FAMILIES
        selected.update(matches)
    return selected


def git(*args):
    return subprocess.check_output(['git', *args])


def select(env):
    if env['GITHUB_EVENT_NAME'] != 'pull_request':
        return FAMILIES
    base, head, tested = (env[k] for k in ('BASE_SHA', 'HEAD_SHA', 'TESTED_SHA'))
    if (not all(re.fullmatch('[0-9a-f]{40}', sha) for sha in (base, head, tested))
            or tested != env['GITHUB_SHA']
            or git('show', '-s', '--format=%P', tested).decode().split() != [base, head]):
        raise ValueError('plan_invalid: test merge parents do not match base and head')
    return affected(git('diff', '--name-status', '-z', '--no-renames', '--ignore-submodules=none',
                        base, tested, '--'))


def cases(policy, families):
    groups = policy['groups']
    if policy['version'] != 1 or not groups or not families <= FAMILIES:
        raise ValueError('plan_invalid: unknown or empty policy')
    graph = {name: group.get('needs', []) for name, group in groups.items()}
    seen, selected = set(), []
    for name in TopologicalSorter(graph).static_order():
        group = groups[name]
        family = group['family']
        if family not in FAMILIES | {'shared'} or not group['cases']:
            raise ValueError(f'plan_invalid: {name}')
        for case in group['cases']:
            if not re.fullmatch('[a-z0-9._-]+', case) or case in seen:
                raise ValueError(f'plan_invalid: duplicate or invalid case {case}')
            seen.add(case)
        if family in families or (families and family == 'shared'):
            if not set(graph[name]).issubset(selected):
                raise ValueError(f'plan_invalid: missing prerequisite for {name}')
            selected.append(name)
    return sorted(case for name in selected for case in groups[name]['cases'])


def plan(env, manifest):
    families = select(env)
    digest = hashlib.sha256(Path(__file__).read_bytes() + b'\0' + manifest).hexdigest()
    result = {key.lower(): env.get(key, '') for key in ('PR_NUMBER', 'HEAD_SHA', 'BASE_SHA', 'TESTED_SHA')}
    result.update(policy_digest=digest, cases=cases(json.loads(manifest), families),
                  flutter='flutter' in families, compose='compose' in families)
    result['plan_id'] = hashlib.sha256(json.dumps(result, sort_keys=True).encode()).hexdigest()
    return result


if __name__ == '__main__':
    result = plan(os.environ, Path(sys.argv[1]).read_bytes())
    print(json.dumps(result, indent=2))
    with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as summary:
        print('### Integration plan\n```json\n' + json.dumps(result, indent=2) + '\n```', file=summary)
    with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
        for key in ('flutter', 'compose', 'plan_id'):
            print(f'{key}={str(result[key]).lower()}', file=output)
