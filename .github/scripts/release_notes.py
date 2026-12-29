# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Render the GitHub release title and notes for a tag from CHANGELOG.md.

The changelog section heading may carry a headline after the version
(`## 2.2.0 - Compose packages`). It becomes the release title and the first
heading of the notes. The section body is followed by links to the docs and a
download table pointing at each archive and its `.sha256` sidecar.
"""

import argparse
import re
import sys
from pathlib import Path

ASSETS = (
    ("xcross-linux-x64.tar.gz", "x64 Linux"),
    ("xcross-linux-arm64.tar.gz", "ARM64 Linux"),
    ("xcross-windows-x64.zip", "x64 Windows"),
    ("xcross-windows-arm64.zip", "ARM64 Windows"),
)

HEADING = re.compile(r"^##\s+v?(?P<version>\S+)(?:\s+[-:]\s+(?P<headline>.+?))?\s*$")


def version_of(tag):
    return tag[1:] if tag.startswith("v") else tag


def changelog_section(changelog, version):
    lines = changelog.splitlines()
    for index, line in enumerate(lines):
        match = HEADING.match(line)
        if not match or match["version"] != version:
            continue
        end = next(
            (i for i in range(index + 1, len(lines)) if lines[i].startswith("## ")),
            len(lines),
        )
        body = "\n".join(lines[index + 1 : end]).strip()
        if not body:
            raise ValueError(f"CHANGELOG.md section {version} is empty")
        return match["headline"], body
    raise ValueError(f"CHANGELOG.md has no section for {version}")


def render(tag, repo, sha, changelog):
    version = version_of(tag)
    headline, body = changelog_section(changelog, version)
    title = f"{tag} {headline}" if headline else tag
    blob = f"https://github.com/{repo}/blob/{tag}"
    download = f"https://github.com/{repo}/releases/download/{tag}"
    rows = "\n".join(
        f"| [{name}]({download}/{name}) | {platform} "
        f"| [checksum]({download}/{name}.sha256) |"
        for name, platform in ASSETS
    )
    notes = f"""## {headline or "What's new"}

{body}

Run `xcross --help` for the available commands and `xcross flutter doctor` or `xcross compose doctor` to check a project. See the [installation guide]({blob}/README.md#installation), the [command reference]({blob}/README.md#command-reference) and the [archive verification instructions]({blob}/README.md#verifying-a-release). The archives carry build provenance attestations for commit `{sha}`.

## Download xcross {version}

Windows archives are published unsigned. After signing, the Windows ZIPs and checksums change at the same URLs. See the [Code signing policy]({blob}/docs/code-signing-policy.md).

|  File  | Platform | Checksum |
|--------|----------|----------|
{rows}
"""
    return title, notes


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--repo", required=True)
    parser.add_argument("--sha", required=True)
    parser.add_argument("--changelog", type=Path, default=Path("CHANGELOG.md"))
    parser.add_argument("--notes", type=Path, required=True)
    parser.add_argument("--title", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        title, notes = render(
            args.tag, args.repo, args.sha, args.changelog.read_text(encoding="utf-8")
        )
    except ValueError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    args.notes.write_text(notes, encoding="utf-8")
    args.title.write_text(title, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
