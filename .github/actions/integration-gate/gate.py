# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import json
import os
import re
import subprocess

COMMAND = re.compile(r"/check ([0-9a-fA-F]{40})")


def api(path):
    result = subprocess.run(
        ["gh", "api", path], check=True, capture_output=True, text=True,
    )
    return json.loads(result.stdout)


def resolve(env, fetch=api):
    event = env["EVENT_NAME"]
    repository = env["REPOSITORY"]
    denied = {"run": False, "sha": "", "trusted": False, "pr": ""}
    if event == "pull_request":
        return {
            "run": True,
            "sha": env["EVENT_SHA"],
            "trusted": env.get("PR_HEAD_REPO") == repository,
            "pr": env["PR_NUMBER"],
        }

    ref = env.get("GITHUB_REF", "")
    release = f"{repository}/.github/workflows/release.yml"
    if (event == "push" and re.fullmatch(r"refs/tags/v[0-9]+\.[0-9]+\.[0-9]+", ref)
            and env.get("GITHUB_WORKFLOW_REF") == f"{release}@{ref}"):
        return {"run": True, "sha": env["EVENT_SHA"], "trusted": True, "pr": ""}

    workflow = f"{repository}/.github/workflows/integration.yml@refs/heads/main"
    allowed = {workflow}
    if event in ("workflow_dispatch", "schedule"):
        allowed.add(f"{repository}/.github/workflows/ci-full.yml@refs/heads/main")
    if event == "workflow_dispatch":
        allowed.add(f"{release}@refs/heads/main")
    if ref != "refs/heads/main" or env.get("GITHUB_WORKFLOW_REF") not in allowed:
        return denied
    if event in ("push", "workflow_dispatch", "schedule"):
        return {"run": True, "sha": env["EVENT_SHA"], "trusted": True, "pr": ""}
    if event != "issue_comment" or env.get("EVENT_ACTION") != "created" or env.get("ISSUE_IS_PR") != "true":
        return denied

    command = COMMAND.fullmatch(env.get("COMMENT_BODY", ""))
    number = env.get("ISSUE_NUMBER", "")
    author = env.get("COMMENT_AUTHOR", "")
    if not command or not re.fullmatch(r"[1-9][0-9]*", number) or not re.fullmatch(r"[a-zA-Z0-9_-]+", author):
        return denied

    # Reruns replay the original comment. Revalidate its author (including
    # account identity in case of login reuse) and never follow a moving head.
    access = fetch(f"repos/{repository}/collaborators/{author}/permission")
    if (access.get("permission") not in ("write", "maintain", "admin")
            or str((access.get("user") or {}).get("id")) != env.get("COMMENT_AUTHOR_ID")):
        return denied
    sha = command.group(1).lower()
    pull = fetch(f"repos/{repository}/pulls/{number}")
    base = pull.get("base") or {}
    head = pull.get("head") or {}
    if (pull.get("number") != int(number) or pull.get("state") != "open"
            or pull.get("draft") is not False or base.get("ref") != "main"
            or (base.get("repo") or {}).get("full_name") != repository
            or not head.get("repo") or head.get("sha") != sha):
        return denied
    return {"run": True, "sha": sha, "trusted": True, "pr": number}


def main():
    decision = resolve(os.environ)
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.write(f"run={str(decision['run']).lower()}\n")
        output.write(f"sha={decision['sha']}\n")
        output.write(f"trusted={str(decision['trusted']).lower()}\n")
        output.write(f"pr={decision['pr']}\n")
    if decision["run"] and os.environ["EVENT_NAME"] == "issue_comment":
        print(f"::notice::Authorized PR #{decision['pr']} head {decision['sha']} (not merge evidence)")
    if decision["run"] and not decision["trusted"]:
        print("::notice::Fork pull request: building the xcross CLI and toolchain only. "
              "A maintainer /check <40-hex-head-sha> runs managed SDK, iOS build, "
              "and simulator steps.")


if __name__ == "__main__":
    main()
