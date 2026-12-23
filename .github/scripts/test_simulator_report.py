# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from simulator_report import MARKER, artifact_links, artifact_name, entries, failed_jobs, render
from simulator_report import split_runner_skips


class SimulatorReportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=os.environ.get("JCODE_SCRATCH_DIR"))
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.staged = self.root / "staged"

    def stage(self, artifact, app, result=None):
        directory = self.staged / artifact / app
        directory.mkdir(parents=True)
        (directory / "screenshot.png").write_bytes(b"png-" + artifact.encode() + app.encode())
        if result is not None:
            (directory / "result.json").write_text(json.dumps(result))

    def test_collects_every_staged_platform_with_smoke_results(self):
        self.stage("simulator-report-flutter-native", "flutter-example", {"ready_marker_found": True, "launch_retries": ["hung"]})
        self.stage("simulator-report-flutter-windows-11-arm", "flutter-example")
        self.stage("simulator-report-compose-native", "compose", {"ready_marker_found": False})
        found = entries(self.staged)
        self.assertEqual(
            [(entry["kind"], entry["platform"], entry["app"], entry["ready"]) for entry in found],
            [
                ("compose", "macos-15 (native)", "compose", False),
                ("flutter", "macos-15 (native)", "flutter-example", True),
                ("flutter", "windows-11-arm", "flutter-example", None),
            ],
        )
        self.assertEqual(len({entry["slug"] for entry in found}), 3)

    def test_links_each_entry_to_its_unzipped_screenshot_artifact(self):
        self.stage("simulator-report-flutter-native", "flutter-example", {"ready_marker_found": True})
        self.stage("simulator-report-flutter-windows-2022", "flutter-example", {"ready_marker_found": True})
        self.stage("simulator-report-compose-native", "compose", {"ready_marker_found": False})
        found = entries(self.staged)
        self.assertEqual(
            sorted(artifact_name(entry) for entry in found),
            ["simulator-compose-native-compose.png", "simulator-flutter-native-flutter-example.png",
             "simulator-flutter-windows-2022-flutter-example.png"],
        )
        links = artifact_links([
            {"id": 11, "name": "simulator-flutter-native-flutter-example.png"},
            {"id": 12, "name": "simulator-compose-native-compose.png"},
            {"id": 13, "name": "simulator-flutter-windows-2022-flutter-example.png", "expired": True},
            {"id": 14, "name": "simulator-report-flutter-native"},
            {"id": 15, "name": "flutter-example-simulator-ubuntu-24.04"},
        ], "https://github.com/o/xcross", "77")
        self.assertEqual(links, {
            "simulator-flutter-native-flutter-example.png": "https://github.com/o/xcross/actions/runs/77/artifacts/11",
            "simulator-compose-native-compose.png": "https://github.com/o/xcross/actions/runs/77/artifacts/12",
        })
        report = render(found, "Integration simulator report", links)
        self.assertTrue(report.startswith(MARKER + "\n## Integration simulator report\n"))
        self.assertNotIn("<img", report)
        self.assertNotIn("raw.githubusercontent", report)
        flutter, compose = report.split("### Flutter\n", 1)[1].split("### Compose\n", 1)
        self.assertIn("| **macos-15 (native)** | `flutter-example` | ✅ Ready | 🖼️ [Open image](https://github.com/o/xcross/actions/runs/77/artifacts/11) |", flutter)
        self.assertIn("| **windows-2022** | `flutter-example` | ✅ Ready | _unavailable_ |", flutter)
        self.assertIn("| **macos-15 (native)** | `compose` | ❌ Not ready | 🖼️ [Open image](https://github.com/o/xcross/actions/runs/77/artifacts/12) |", compose)
        self.assertNotIn("retries", report)
        self.assertNotIn("artifacts/12", flutter)
        self.assertNotIn("found", report)

    def test_report_names_the_exact_xcross_and_examples_commits(self):
        self.stage("simulator-report-compose-native", "compose")
        report = render(entries(self.staged), "Report", None, (
            ("xcross", "https://github.com/o/xcross", "a" * 40),
            ("xcross_examples", "https://github.com/arxdeus/xcross_examples.git", "b" * 40),
        ))
        self.assertIn(f"xcross: [`{'a' * 12}`](https://github.com/o/xcross/commit/{'a' * 40})", report)
        self.assertIn(f"xcross_examples: [`{'b' * 12}`](https://github.com/arxdeus/xcross_examples/commit/{'b' * 40})", report)
        self.assertIn("xcross_examples: unknown", render([], "Report", None, (("xcross_examples", "", ""),)))

    def test_report_without_artifact_links_still_lists_every_result(self):
        self.stage("simulator-report-compose-native", "compose")
        report = render(entries(self.staged), "Report")
        self.assertIn("| **macos-15 (native)** | `compose` | ⚪ Unknown | _unavailable_ |", report)

    def test_empty_staging_renders_an_explicit_note_per_section(self):
        self.staged.mkdir()
        report = render([], "Report")
        self.assertIn("No Flutter simulator screenshots were staged.", report)
        self.assertIn("No Compose simulator screenshots were staged.", report)

    def test_reports_only_validated_runner_skips(self):
        job = dict(name="Integration / Flutter ARM64 iOS Simulator", conclusion="cancelled",
                   steps=[], runner_name="", runner_id=0, labels=["macos-15"])
        jobs = self.root / "jobs.json"
        jobs.write_text(json.dumps([
            job, dict(job, name="Native ARM64 host (macos-15)", conclusion="failure"),
            dict(job, name="Native ARM64 host (ubuntu-24.04-arm)", labels=["ubuntu-24.04-arm"]),
            dict(job, name="Compose ARM64 iOS Simulator"), dict(job, name="flutter-aot-parity"),
        ]))
        report = subprocess.check_output([
            sys.executable, Path(__file__).with_name("simulator_report.py"), self.staged,
            "--jobs", jobs, "--title", "Report"], text=True, env=dict(
                os.environ, GITHUB_STEP_SUMMARY="",
                SKIPPED_MAC_JOBS="flutter-simulator native-host flutter-simulator flutter-aot-parity"))
        failed, skipped = report.split("### Skipped: no macOS runner\n")
        self.assertEqual(skipped.split("### Flutter")[0].strip().splitlines(),
                         ["- Flutter ARM64 iOS Simulator", "- Native ARM64 host (macos-15)"])
        self.assertNotIn("Flutter ARM64", failed)
        self.assertNotIn("macos-15", failed)
        for name in ("ubuntu-24.04-arm", "Compose ARM64", "flutter-aot-parity"):
            self.assertIn(name, failed)

        for change in (dict(steps=[dict(name="Test", conclusion="failure")], conclusion="failure"),
                       dict(runner_name="Mac"), dict(runner_id=1), dict(labels=["xcode-27"]),
                       dict(conclusion="timed_out"), dict(name=job["name"] + " extra"), dict(steps=None)):
            with self.subTest(change=change):
                rows = [dict(job, **change)]
                self.assertEqual(split_runner_skips(rows, ["flutter-simulator"]), (rows, []))

    def test_recheck_retains_verified_skips_despite_matrix_placeholder(self):
        rows = [dict(name="native-host", conclusion="skipped"),
                dict(name="Linux", conclusion="failure")]
        remaining, skipped = split_runner_skips(rows, ["native-host", "native-host", "flutter-aot-parity"],
                                               recheck=True)
        self.assertEqual(skipped, ["Native ARM64 host (macos-15)"])
        self.assertEqual([job["name"] for job in failed_jobs(remaining)], ["Linux"])

    def test_lists_failed_jobs_with_their_failed_step_and_job_link(self):
        jobs = [
            {"name": "Native ARM64 host (windows-11-arm)", "conclusion": "failure",
             "html_url": "https://github.com/o/xcross/actions/runs/77/job/2",
             "steps": [{"name": "Checkout", "conclusion": "success"},
                       {"name": "Install official Swift and LLVM on Windows", "conclusion": "failure"},
                       {"name": "Later", "conclusion": "skipped"}]},
            {"name": "Compose build (macos-15)", "conclusion": "success", "html_url": "x", "steps": []},
            {"name": "Compose ARM64 iOS Simulator", "conclusion": "cancelled", "html_url": None},
            {"name": "Simulator report", "conclusion": None, "status": "in_progress"},
        ]
        failed = failed_jobs(jobs)
        self.assertEqual([job["name"] for job in failed],
                         ["Compose ARM64 iOS Simulator", "Native ARM64 host (windows-11-arm)"])
        report = render([], "Report", failed=failed)
        failures = report.split("### Failed jobs\n", 1)[1].split("### Flutter", 1)[0]
        self.assertIn("| **Native ARM64 host (windows-11-arm)** | ❌ Failed | "
                      "`Install official Swift and LLVM on Windows` | "
                      "🔗 [Open job](https://github.com/o/xcross/actions/runs/77/job/2) |", failures)
        self.assertIn("| **Compose ARM64 iOS Simulator** | ⚪ Cancelled | _n/a_ | _unavailable_ |", failures)
        self.assertNotIn("Compose build", failures)
        self.assertIn("✅ No failed jobs.", render([], "Report", failed=[]))
        self.assertNotIn("Failed jobs", render([], "Report"))

if __name__ == "__main__":
    unittest.main()
