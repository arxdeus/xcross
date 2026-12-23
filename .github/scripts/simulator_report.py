# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import argparse
import json
import os
import re
from pathlib import Path

from integration_verdict import MAC_JOBS

MARKER = "<!-- xcross-integration-report -->"
SECTIONS = (("flutter", "Flutter"), ("compose", "Compose"))
HOSTS = {"native": "macos-15 (native)"}
STATUS = {True: "✅ Ready", False: "❌ Not ready", None: "⚪ Unknown"}


def entries(staged):
    found = []
    for screenshot in sorted(staged.glob("*/*/screenshot.png")):
        app = screenshot.parent.name
        artifact = screenshot.parent.parent.name.removeprefix("simulator-report-")
        kind, _, host = artifact.partition("-")
        if kind not in dict(SECTIONS) or not host:
            kind, host = ("compose" if app.startswith("compose") else "flutter"), artifact
        result_path = screenshot.parent / "result.json"
        result = json.loads(result_path.read_text()) if result_path.is_file() else {}
        found.append({
            "kind": kind,
            "platform": HOSTS.get(host, host),
            "app": app,
            "screenshot": screenshot,
            "slug": re.sub(r"[^A-Za-z0-9._-]+", "-", f"{kind}-{host}-{app}"),
            "ready": result.get("ready_marker_found"),
        })
    return found


def artifact_name(entry):
    return f"simulator-{entry['slug']}.png"


def artifact_links(artifacts, repository_url, run_id):
    """Map unzipped screenshot artifact names to their browser URLs."""
    return {
        artifact["name"]: f"{repository_url}/actions/runs/{run_id}/artifacts/{artifact['id']}"
        for artifact in artifacts
        if artifact.get("name", "").startswith("simulator-")
        and artifact["name"].endswith(".png")
        and not artifact.get("expired")
    }


def commit_link(label, repository_url, sha):
    if not sha:
        return f"{label}: unknown"
    if not repository_url:
        return f"{label}: `{sha}`"
    return f"{label}: [`{sha[:12]}`]({repository_url.removesuffix('.git')}/commit/{sha})"


FAILED = {"failure": "❌ Failed", "cancelled": "⚪ Cancelled", "timed_out": "⏱️ Timed out"}


def split_runner_skips(jobs, dependencies, *, recheck=False):
    validated = dict(MAC_JOBS[key] for key in set(dependencies) if key in MAC_JOBS)
    # On a recheck the verdicts verified attempt 1. The latest job listing
    # contains skipped placeholders, not the original allocation failures.
    if recheck:
        return jobs, sorted(validated)
    remaining, skipped = [], []
    for job in jobs:
        name = job.get("name", "").rsplit(" / ", 1)[-1]
        if (name in validated and job.get("labels") == [validated[name]]
                and job.get("conclusion") in ("cancelled", "failure")
                and job.get("steps") == [] and job.get("runner_name") == ""
                and job.get("runner_id") == 0):
            skipped.append(name)
        else:
            remaining.append(job)
    return remaining, sorted(skipped)


def failed_jobs(jobs):
    """Pick this run's failed jobs, each with its first failed step."""
    failed = []
    for job in jobs:
        conclusion = job.get("conclusion")
        if conclusion not in FAILED:
            continue
        step = next((step.get("name") for step in job.get("steps") or []
                     if step.get("conclusion") in FAILED), None)
        failed.append({"name": job.get("name", "?"), "conclusion": conclusion,
                       "step": step, "url": job.get("html_url")})
    return sorted(failed, key=lambda job: job["name"])


def failures_section(failed):
    lines = ["### Failed jobs", ""]
    if not failed:
        return lines + ["✅ No failed jobs.", ""]
    lines += ["| Job | Status | Failed step | Report |", "| :--- | :--- | :--- | :--- |"]
    for job in failed:
        step = f"`{job['step']}`" if job["step"] else "_n/a_"
        link = f"🔗 [Open job]({job['url']})" if job["url"] else "_unavailable_"
        name = job["name"].replace("|", "\\|")
        lines.append(f"| **{name}** | {FAILED[job['conclusion']]} | {step} | {link} |")
    return lines + [""]


def section(title, found, links):
    lines = [f"### {title}", ""]
    if not found:
        return lines + [f"No {title} simulator screenshots were staged.", ""]
    lines += ["| Host | App | Status | Screenshot |", "| :--- | :--- | :--- | :--- |"]
    for entry in found:
        status = STATUS.get(entry["ready"], STATUS[None])
        link = links.get(artifact_name(entry))
        shot = f"🖼️ [Open image]({link})" if link else "_unavailable_"
        lines.append(f"| **{entry['platform']}** | `{entry['app']}` | {status} | {shot} |")
    return lines + [""]


def render(found, title, links=None, commits=(), failed=None, skipped=()):
    links = links or {}
    lines = [MARKER, f"## {title}", ""]
    if commits:
        lines += [" · ".join(commit_link(*commit) for commit in commits), ""]
    if failed is not None:
        lines += failures_section(failed)
    if skipped:
        lines += ["### Skipped: no macOS runner", "", *[f"- {name}" for name in skipped], ""]
    for kind, heading in SECTIONS:
        lines += section(heading, [entry for entry in found if entry["kind"] == kind], links)
    if found:
        lines += ["<sub>Screenshots are Actions artifacts of this run. They open in the browser and expire after 30 days.</sub>", ""]
    return "\n".join(lines).rstrip("\n") + "\n"


def main():
    parser = argparse.ArgumentParser(description="Render a run report that links each simulator screenshot artifact.")
    parser.add_argument("staged", type=Path)
    parser.add_argument("--title", required=True)
    parser.add_argument("--artifacts", type=Path, help="JSON list of this run's artifacts from the Actions API.")
    parser.add_argument("--jobs", type=Path, help="JSON list of this run's jobs from the Actions API.")
    parser.add_argument("--run-id", default="")
    parser.add_argument("--commit", default="")
    parser.add_argument("--repository-url", default="")
    parser.add_argument("--examples-commit", default="")
    parser.add_argument("--examples-url", default="")
    args = parser.parse_args()
    found = entries(args.staged) if args.staged.is_dir() else []
    links = {}
    if args.artifacts is not None and args.artifacts.is_file():
        links = artifact_links(json.loads(args.artifacts.read_text()), args.repository_url, args.run_id)
    failed = None
    skipped = []
    if args.jobs is not None and args.jobs.is_file():
        jobs, skipped = split_runner_skips(
            json.loads(args.jobs.read_text()), os.environ.get("SKIPPED_MAC_JOBS", "").split(),
            recheck=(os.getenv("GITHUB_RUN_ATTEMPT") == "2" and
                     os.getenv("GITHUB_TRIGGERING_ACTOR") == "github-actions[bot]"))
        failed = failed_jobs(jobs)
    commits = (
        ("xcross", args.repository_url, args.commit),
        ("xcross_examples", args.examples_url, args.examples_commit),
    )
    report = render(found, args.title, links, commits, failed, skipped)
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as output:
            output.write(report)
    print(report, end="")


if __name__ == "__main__":
    main()
