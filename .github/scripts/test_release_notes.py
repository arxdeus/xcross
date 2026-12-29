# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_notes import ASSETS, main, render

ROOT = Path(__file__).resolve().parents[2]
REPO = "owner/repo"
SHA = "0123456789abcdef"

CHANGELOG = """## 2.2.0 - Compose packages

- Build Swift packages. ([#1](https://github.com/owner/repo/pull/1))

## 2.1.3

- Fix plugins.

## 2.1.2

- Older.
"""


class RenderTest(unittest.TestCase):
    def test_headline_becomes_title_and_first_heading(self):
        title, notes = render("v2.2.0", REPO, SHA, CHANGELOG)
        self.assertEqual(title, "v2.2.0 Compose packages")
        self.assertTrue(notes.startswith("## Compose packages\n\n- Build Swift packages."))
        self.assertNotIn("2.1.3", notes)

    def test_plain_heading_uses_tag_as_title(self):
        title, notes = render("v2.1.3", REPO, SHA, CHANGELOG)
        self.assertEqual(title, "v2.1.3")
        self.assertTrue(notes.startswith("## What's new\n\n- Fix plugins.\n\nRun "))
        self.assertNotIn("Older", notes)

    def test_download_table_links_archives_and_sidecars(self):
        _, notes = render("v2.1.3", REPO, SHA, CHANGELOG)
        self.assertIn("## Download xcross 2.1.3", notes)
        self.assertIn("[Code signing policy](https://github.com/owner/repo/blob/v2.1.3/docs/code-signing-policy.md)", notes)
        self.assertNotIn("published unsigned", notes)
        base = "https://github.com/owner/repo/releases/download/v2.1.3"
        for name, platform in ASSETS:
            self.assertIn(
                f"| [{name}]({base}/{name}) | {platform} | [checksum]({base}/{name}.sha256) |",
                notes,
            )

    def test_links_docs_at_the_tag(self):
        _, notes = render("v2.1.3", REPO, SHA, CHANGELOG)
        self.assertIn("https://github.com/owner/repo/blob/v2.1.3/README.md#verifying-a-release", notes)
        self.assertIn(f"commit `{SHA}`", notes)

    def test_missing_or_empty_section_fails(self):
        with self.assertRaisesRegex(ValueError, "no section for 9.9.9"):
            render("v9.9.9", REPO, SHA, CHANGELOG)
        with self.assertRaisesRegex(ValueError, "is empty"):
            render("v1.0.0", REPO, SHA, "## 1.0.0\n\n## 0.9.0\n- x\n")

    def test_repository_changelog_renders_latest_release(self):
        changelog = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
        heading = next(line for line in changelog.splitlines() if line.startswith("## "))
        version = heading.split()[1]
        title, _ = render(f"v{version}", REPO, SHA, changelog)
        self.assertTrue(title.startswith(f"v{version}"))

    def test_main_writes_files_and_reports_errors(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            (path / "CHANGELOG.md").write_text(CHANGELOG, encoding="utf-8")
            args = [
                "--repo", REPO, "--sha", SHA,
                "--changelog", str(path / "CHANGELOG.md"),
                "--notes", str(path / "notes.md"),
                "--title", str(path / "title.txt"),
            ]
            self.assertEqual(main(["--tag", "v2.2.0", *args]), 0)
            self.assertEqual((path / "title.txt").read_text(), "v2.2.0 Compose packages")
            self.assertIn("## Download xcross 2.2.0", (path / "notes.md").read_text())
            self.assertEqual(main(["--tag", "v3.0.0", *args]), 1)


if __name__ == "__main__":
    unittest.main()
