# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest

import integration_verdict


ROOT = Path(__file__).resolve().parents[2]
ACTION = ROOT / ".github/actions/setup-darwin-sdk/action.yml"
WORKFLOWS = ROOT / ".github/workflows"


def steps(source):
    return re.findall(
        r"(?m)^( +)- name: ([^\n]+)\n(.*?)(?=^\1- name: |\Z)",
        source, re.S,
    )


def step(source, name):
    return next(body for _, title, body in steps(source) if title == name)


def script(body):
    return textwrap.dedent(body.split("run: |\n", 1)[1]).rstrip() + "\n"


def job(source, name):
    return re.search(
        rf"(?ms)^  {re.escape(name)}:\n(.*?)(?=^  [\w-]+:\n|\Z)", source,
    ).group(1)


class CacheMissTests(unittest.TestCase):
    def test_cache_miss_fails_and_points_to_warm_workflow(self):
        action = ACTION.read_text()
        miss = step(action, "Require warmed Darwin SDK cache")
        self.assertIn("if: steps.darwin-cache.outputs.cache-hit != 'true'", miss)
        result = subprocess.run(
            ["bash", "-c", script(miss)], capture_output=True, text=True,
            env={**os.environ, "CACHE_KEY": "xcross-darwin-linux-x64"},
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("::error::", result.stdout)
        self.assertIn("xcross-darwin-linux-x64", result.stdout)
        self.assertIn('"Warm Darwin SDK cache"', result.stdout)
        self.assertIn("protected main", result.stdout)

    def test_action_only_restores_and_never_downloads_or_saves(self):
        action = ACTION.read_text()
        self.assertNotIn("inputs:", action)
        self.assertNotIn("artifactbundle-url", action)
        self.assertNotIn("urllib", action)
        self.assertNotIn("actions/cache/save@", action)
        self.assertNotIn("- name: Download Darwin SDK", action)
        names = [title for _, title, _ in steps(action)]
        self.assertLess(names.index("Restore Darwin SDK cache"), names.index("Require warmed Darwin SDK cache"))
        for kept in ("Relocate Darwin SDK restored onto the workspace drive", "Refresh clang builtin headers", "Materialize Swift compatibility resources", "Verify Darwin Swift SDK"):
            self.assertLess(names.index("Require warmed Darwin SDK cache"), names.index(kept))
        self.assertLess(names.index("Relocate Darwin SDK restored onto the workspace drive"), names.index("Refresh clang builtin headers"))


class WorkflowSecurityTests(unittest.TestCase):
    def test_sdk_cached_per_host_and_never_uploaded_as_artifact(self):
        action = ACTION.read_text()
        self.assertIn("os.environ[\"RUNNER_OS\"]", step(action, "Resolve xcross Swift SDK path"))
        self.assertIn("os.environ[\"RUNNER_ARCH\"]", step(action, "Resolve xcross Swift SDK path"))
        self.assertNotIn("revision", action)
        self.assertIn('os.environ["RUNNER_OS"].lower()', action)
        self.assertIn("uses: actions/cache/restore@", step(action, "Restore Darwin SDK cache"))
        for name in ("integration.yml", "warm-darwin-sdk.yml"):
            source = (WORKFLOWS / name).read_text()
            with self.subTest(path=name):
                caches = re.findall(r"(?i)actions/cache[^\s]*", source)
                if name == "warm-darwin-sdk.yml":
                    self.assertEqual([c.split("@")[0] for c in caches], ["actions/cache/restore", "actions/cache/save"])
                elif name == "integration.yml":
                    cached = [body for _, _, body in steps(source) if "actions/cache" in body]
                    self.assertEqual(len(cached), len(caches))
                    for body in cached:
                        paths = re.findall(r"(?m)^ {12}(\S.*)$", body.split("path: |\n", 1)[1])
                        self.assertTrue(paths)
                        if "key: gradle-" in body:
                            paths = re.findall(r"(?m)^ {12}(\S.*)$", body.split("path: |\n", 1)[1].split("key:", 1)[0])
                            # Gradle cache: only the wrapper distribution and the
                            # dependency store under the Gradle user home. It must
                            # never reach the Darwin SDK or xcross caches, which are
                            # restored read-only from the trusted warm workflow.
                            for path in paths:
                                self.assertRegex(path, r"^\$\{\{ runner\.temp \}\}/gradle/(wrapper/dists|caches/modules-2)$")
                                self.assertNotRegex(path.lower(), r"darwin|sdk|xcross")
                            continue
                        if "key: konan-prebuilt-" in body:
                            paths = re.findall(r"(?m)^ {12}(\S.*)$", body.split("path: |\n", 1)[1].split("key:", 1)[0])
                            self.assertEqual(paths, ["${{ runner.temp }}/konan/kotlin-native-prebuilt-*"])
                            continue
                        for path in paths:
                            self.assertRegex(path, r"/xcross(-cache)?/open-apple-macros/\*/(identity\.json|OpenAppleMacrosServer\*?)$")
                        self.assertIn("key: open-apple-macros-", body)
                else:
                    self.assertEqual(caches, [])
                uploads = [body for _, _, body in steps(source) if "actions/upload-artifact@" in body]
                if name == "warm-darwin-sdk.yml":
                    self.assertEqual(uploads, [])
                else:
                    paths = sorted(
                        path for body in uploads
                        for path in re.findall(r"(?m)^\s+path: (?!\|)(.+)$", body) + re.findall(r"(?m)^ {12}(\S.*)$", body)
                    )
                    smoke = "${{ runner.temp }}/ios-simulator-smoke"
                    staged = (smoke + "/*/screenshot.png", smoke + "/*/result.json")
                    allowed = {smoke, *staged}
                    if name == "integration.yml":
                        allowed.add("examples/flutter_example/build/xcross-ios-simulator/*.app")
                        # The release IPA of the same example app: built
                        # output only, no Darwin SDK content.
                        allowed.add("examples/flutter_example/build/xcross-ios/*.ipa")
                        allowed.add("${{ runner.temp }}/aot-reference")
                        allowed.add("${{ runner.temp }}/aot-digests")
                        allowed.add("${{ runner.temp }}/aot-apps")
                        allowed.add("${{ runner.temp }}/aot-run")
                    self.assertTrue(paths)
                    self.assertLessEqual(set(paths), allowed)
                    self.assertEqual(paths.count(smoke), paths.count(staged[0]))
                    self.assertEqual(paths.count(staged[0]), paths.count(staged[1]))
                    self.assertIn(staged[0], paths)
                    for body in uploads:
                        body_paths = set(re.findall(r"(?m)^\s+path: (.+)$", body)) | set(re.findall(r"(?m)^ {12}(\S.*)$", body))
                        condition = re.search(r"(?m)^\s+if: (.+)$", body)
                        condition = condition and condition.group(1)
                        if smoke in body_paths:
                            self.assertEqual(condition, "failure() || cancelled()")
                        elif "${{ runner.temp }}/aot-run" in body_paths:
                            self.assertEqual(condition, "failure() || cancelled()")
                        elif staged[0] in body_paths:
                            self.assertEqual(condition, "success()")
                            self.assertIn("retention-days: 1", body)

    def test_trusted_cross_host_jobs_restore_cache_without_secrets_and_forks_keep_toolchain_checks(self):
        for filename, job_name in (("integration.yml", "flutter-build"), ("integration.yml", "compose-build")):
            with self.subTest(workflow=filename):
                source = (WORKFLOWS / filename).read_text()
                build = job(source, job_name)
                gate = step(build, "Resolve Darwin SDK availability")
                self.assertIn("IS_FORK_PR: ${{ needs.gate.outputs.trusted != 'true' }}", gate)
                self.assertIn("    needs: gate", build)
                self.assertIn("    if: needs.gate.outputs.run == 'true'", build)
                for fork, expected in (("true", "false"), ("false", "true")):
                    with tempfile.TemporaryDirectory(dir=os.environ.get("JCODE_SCRATCH_DIR")) as directory:
                        output = Path(directory) / "output"
                        result = subprocess.run(
                            ["bash", "-c", script(gate)], check=True, capture_output=True, text=True,
                            env={**os.environ, "IS_FORK_PR": fork, "GITHUB_OUTPUT": str(output)},
                        )
                        self.assertEqual(output.read_text(), f"available={expected}\n")
                        if fork == "true":
                            self.assertIn("toolchain", result.stdout)
                download = step(build, "Download Darwin SDK")
                self.assertIn("if: steps.darwin.outputs.available == 'true'", download)
                self.assertIn("uses: ./.github/actions/setup-darwin-sdk", download)
                self.assertNotIn("with:", download)
                self.assertNotIn("secrets.", source)
                self.assertNotIn("steps.darwin.outputs.available", step(build, "Checkout"))

    def test_every_workflow_pins_the_minimum_supported_swift_release(self):
        x64 = "76169A85BCBA82854A0CD8F9655FFB74B3758D60C35A245457510095F2823C03"
        arm64 = "F48E393634995CB589F547E40D64673BC641CA76B099697BA8227A8904BE4A49"
        for filename, job_name, pins in (
            ("integration.yml", "flutter-build",
             {"SWIFT_WINDOWS_X64_SHA256": x64, "SWIFT_WINDOWS_ARM64_SHA256": arm64}),
            ("integration.yml", "compose-build", {"SWIFT_WINDOWS_X64_SHA256": x64}),
            ("warm-darwin-sdk.yml", "warm-cache",
             {"SWIFT_WINDOWS_X64_SHA256": x64, "SWIFT_WINDOWS_ARM64_SHA256": arm64}),
        ):
            with self.subTest(workflow=filename):
                source = (WORKFLOWS / filename).read_text()
                self.assertIn("\n  SWIFT_VERSION: 6.4.0\n", source)
                for key, value in pins.items():
                    self.assertIn(f"\n  {key}: >-\n    {value}\n", source)
                self.assertNotRegex(source, r"6\.3\.\d|matrix\.swift|swift: \[")
                build = job(source, job_name)
                linux = step(build, "Install pinned Swift on Linux")
                self.assertIn("if: runner.os == 'Linux'", linux)
                for needle in ("ubuntu2404-aarch64", "ubuntu2404", '--verify "$download/$archive.sig"'):
                    self.assertIn(needle, linux)
                tag = re.search(r'(?m)^ +(tag="[^\n]+")$', linux).group(1)
                result = subprocess.run(
                    ["bash", "-c", f'{tag}; printf %s "$tag"'], check=True, capture_output=True, text=True,
                    env={**os.environ, "SWIFT_VERSION": "6.4.0"},
                )
                self.assertEqual(result.stdout, "(swift-6.4-RELEASE)")
                self.assertIn('gzip -dcf "$download/all-keys.asc" > "$download/all-keys.txt"', linux)
                self.assertIn('--import "$download/all-keys.txt"', linux)
                self.assertIn("(swift-$($env:SWIFT_VERSION -replace '\\.0$')-RELEASE)", step(build, "Install official Swift and LLVM on Windows"))

    def test_native_simulator_jobs_use_installed_xcode_without_secrets(self):
        for filename, job_name in (("integration.yml", "flutter-simulator"), ("integration.yml", "compose-simulator")):
            with self.subTest(workflow=filename):
                native = job((WORKFLOWS / filename).read_text(), job_name)
                self.assertIn("runs-on: macos-15", native)
                self.assertIn("uses: ./.github/actions/configure-xcode", native)
                self.assertIn('xcross sdk install "$XCODE_APP"', native)
                self.assertNotIn("secrets.", native)
                self.assertNotIn("setup-darwin-sdk", native)

    def test_warm_only_seeds_missing_keys_from_authorized_main(self):
        source = (WORKFLOWS / "warm-darwin-sdk.yml").read_text()
        self.assertIn("on:\n  workflow_dispatch:\n\n", source)
        self.assertNotRegex(source, r"inputs[.:]|: write|cache delete|restore-keys")
        self.assertIn("if: github.ref == 'refs/heads/main' && github.ref_protected", source)
        self.assertIn("environment: darwin-sdk-seed", source)
        self.assertIn("ref: ${{ github.sha }}", step(source, "Checkout"))
        self.assertIn("os: [ubuntu-24.04, ubuntu-24.04-arm, windows-2022, windows-11-arm]", source)
        names = [title for _, title, _ in steps(source)]
        auth = step(source, names[0])
        for needle in ("branches/main", "GITHUB_SHA", "GITHUB_ACTOR", "github.triggering_actor",
                       "collaborators/$actor/permission", "write|maintain|admin", "*) exit 1"):
            self.assertIn(needle, auth)
        lookup = step(source, "Check immutable Darwin SDK cache")
        self.assertIn("lookup-only: true", lookup)
        save = step(source, "Save Darwin SDK cache")
        for body in (lookup, save, step(ACTION.read_text(), "Restore Darwin SDK cache")):
            self.assertIn("key: ${{ steps.sdk-path.outputs.cache-key }}", body)
            self.assertIn("path: ${{ steps.sdk-path.outputs.bundle }}", body)
        self.assertEqual(script(step(source, "Resolve xcross Swift SDK path")),
                         script(step(ACTION.read_text(), "Resolve xcross Swift SDK path")))
        self.assertEqual(source.count("secrets."), 1)
        self.assertIn("${{ secrets.XCODE_XIP_URL }}", step(source, "Download Xcode xip"))
        self.assertIn('xcross sdk install "$XCODE_XIP"', step(source, "Install Darwin SDK with xcross"))
        self.assertIn("if: always()", step(source, "Delete Xcode xip"))
        for needle in ("iPhoneOS.platform", "iPhoneSimulator.platform", '"--swift-sdks-path"'):
            self.assertIn(needle, step(source, "Verify installed Darwin SDK"))
        self.assertIn("darwin_sdk_payload.py", step(source, "Validate public cache payload"))
        order = ["Download Xcode xip", "Install Darwin SDK with xcross", "Verify installed Darwin SDK",
                 "Validate public cache payload", "Save Darwin SDK cache"]
        self.assertEqual([n for n in names if n in order], order)
        for name in order:
            self.assertIn("if: steps.existing.outputs.cache-hit != 'true'", step(source, name))

    def test_download_checks_digest_and_never_logs_url(self):
        download = script(step((WORKFLOWS / "warm-darwin-sdk.yml").read_text(), "Download Xcode xip"))
        with tempfile.TemporaryDirectory(dir=os.environ.get("JCODE_SCRATCH_DIR")) as directory:
            fake = Path(directory) / "curl"
            fake.write_text('#!/bin/bash\necho "$@" >&2\nprintf "xar!" > "$RUNNER_TEMP/Xcode.xip"\nexit "$STATUS"\n')
            fake.chmod(0o755)
            digest = hashlib.sha256(b"xar!").hexdigest()
            for status, pin in ((0, digest), (0, "0" * 64), (1, digest), (0, "")):
                output = Path(directory) / "env"
                output.write_text("")
                result = subprocess.run(["bash", "-c", download], capture_output=True, text=True,
                    env={**os.environ, "PATH": f"{directory}:{os.environ['PATH']}", "STATUS": str(status),
                         "RUNNER_TEMP": directory, "GITHUB_ENV": str(output), "XCODE_XIP_SHA256": pin,
                         "XCODE_XIP_URL": "https://example.invalid/pathToken/file?sig=queryToken"})
                self.assertEqual(result.returncode == 0, not status and pin == digest, result.stderr)
                self.assertEqual(bool(output.read_text()), result.returncode == 0)
                self.assertNotRegex(result.stdout + result.stderr + output.read_text(), "pathToken|queryToken")

    def test_only_sdk_payload_and_contained_links_are_public(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("JCODE_SCRATCH_DIR")) as directory:
            bundle = Path(directory) / "xcross-darwin.artifactbundle"
            sdk = bundle / "Developer/Platforms/iPhoneOS.platform/Developer/SDKs"
            sdk.mkdir(parents=True)
            (bundle / "info.json").write_text("{}")
            (sdk / "A.sdk").mkdir()
            (sdk / "Current.sdk").symlink_to("A.sdk")

            def check(ok):
                result = subprocess.run([sys.executable, str(ROOT / ".github/scripts/darwin_sdk_payload.py")],
                    capture_output=True, env={**os.environ, "XCROSS_DARWIN_BUNDLE": str(bundle)})
                self.assertEqual(result.returncode == 0, ok, result.stderr)

            check(True)
            for path in (bundle / "unexpected", bundle / "Developer/secret", sdk / "key.p12",
                         sdk / ".netrc", sdk / "Xcode.xip", sdk / "credentials.json"):
                path.write_text("pathToken")
                check(False)
                path.unlink()
            (sdk / "escape").symlink_to("../../../../../../outside")
            check(False)

    def test_windows_ci_setup_runs_the_checkout_direct_script(self):
        install = step(job((WORKFLOWS / "integration.yml").read_text(), "flutter-build"), "Install official Swift and LLVM on Windows")
        self.assertIn("$manifest = (Resolve-Path 'setup\\managers.yaml').Path", install)
        self.assertIn("setup_managers: '$manifest'", install)
        self.assertIn('xcross.exe" setup --yes --manager direct', install)
        for manager in ("winget", "scoop", "choco"):
            with self.subTest(manager=manager):
                self.assertNotIn(f"setup\\{manager}.ps1", install)

    def test_setup_scripts_keep_session_path_when_refreshing_environment(self):
        for name in ("direct", "winget", "scoop", "choco"):
            with self.subTest(script=name):
                source = (ROOT / f"setup/{name}.ps1").read_text()
                refresh = re.search(r"(?ms)^function Update-SessionEnvironment \{\n(.*?)^\}", source)
                self.assertIsNotNone(refresh)
                body = refresh.group(1)
                self.assertIn("$session = @($env:Path -split ';'", body)
                self.assertRegex(body, r"(?m)^  \$env:Path = \(@\(\$session\) \+ \$registered")
                self.assertNotRegex(body, r"(?m)^  \$env:Path = \(@\(\$machine, \$user\)")

    def test_direct_setup_installs_a_missing_pinned_llvm_directory(self):
        source = (ROOT / "setup/direct.ps1").read_text()
        required_bin = re.search(r"(?m)^\$requiredLlvmBin = if \(\$LlvmDir\) \{ Join-Path \$LlvmDir 'bin' \}$", source)
        self.assertIsNotNone(required_bin)
        self.assertRegex(source, r"(?m)^  \$candidates = if \(\$RequiredBin\) \{\n    Join-Path \$RequiredBin 'ld64\.lld\.exe'\n  \} else \{")
        gate = re.search(r"(?m)^if \(\(Test-Wanted 'llvm'\) -and \((.+)\)\) \{$", source)
        self.assertIsNotNone(gate)
        self.assertRegex(gate.group(1), r"(?:^| -or )-not \(Find-IosLinker \$requiredLlvmBin\)$")
        self.assertLess(required_bin.start(), gate.start())

    def test_direct_setup_uses_the_installer_specific_llvm_root(self):
        source = (ROOT / "setup/direct.ps1").read_text()
        arguments = source.split("    $arguments = if ($asset.name -like '*.msi') {\n", 1)[1]
        msi, nsis = arguments.split("    } else {\n", 1)
        self.assertIn('INSTALL_ROOT=`"$LlvmDir`"', msi)
        self.assertNotIn('INSTALLDIR=', msi)
        self.assertIn('"/D=$LlvmDir"', nsis.split("    }\n", 1)[0])

    def test_architecture_runs_on_main_push_and_non_draft_pull_requests(self):
        source = (WORKFLOWS / "architecture.yml").read_text()
        triggers = re.search(r"(?ms)^on:\n(.*?)^\S", source).group(1)
        self.assertIn("  push:\n    branches:\n      - main\n", triggers)
        self.assertIn(
            "  pull_request:\n    types: [opened, synchronize, reopened, ready_for_review]\n",
            triggers,
        )
        self.assertIn("if: github.event.pull_request.draft != true", job(source, "architecture"))
        self.assertRegex(triggers, r"(?m)^  workflow_dispatch:\s*$")

    def test_pr_workflow_is_read_only_and_tracks_every_ready_head(self):
        source = (WORKFLOWS / "integration.yml").read_text()
        triggers = source.split("\non:\n")[1].split("\npermissions:")[0]
        self.assertNotIn("  push:", triggers)
        self.assertIn("  pull_request:\n    branches: [main]\n    types: [opened, synchronize, reopened, ready_for_review]", triggers)
        self.assertIn("  issue_comment:\n    types: [created]", triggers)
        self.assertIn("  workflow_call:", triggers)
        self.assertIn("  workflow_dispatch:", triggers)
        self.assertNotIn("paths:", triggers)
        self.assertIn("github.event.pull_request.number || github.run_id", source)
        self.assertIn("cancel-in-progress: ${{ github.event_name == 'pull_request' }}", source)
        gate = job(source, "gate")
        self.assertIn("startsWith(github.event.comment.body, '/check')", gate)
        self.assertIn("github.event.pull_request.draft != true", gate)
        self.assertIn("uses: ./.github/actions/integration-gate", gate)
        self.assertNotRegex(source, r"(?m)^ +[a-z-]+: write$")
        self.assertNotIn("actions/commit-status", source)
        for checkout in re.findall(r"(?ms)uses: actions/checkout@\S+.*?\n\n", source):
            if "sparse-checkout" not in checkout:
                self.assertIn("ref: ${{ needs.gate.outputs.sha }}", checkout)
        self.assertNotIn("github.event.comment.body }}", source)

    def test_verdicts_require_every_applicable_job_and_no_advisory_report(self):
        source = (WORKFLOWS / "integration.yml").read_text()
        jobs = re.findall(r"(?m)^  ([a-z-]+):$", source.split("\njobs:\n", 1)[1])
        covered = set()
        for name in ("verdict", "compose-verdict"):
            verdict = job(source, name)
            needs = re.search(r"(?m)^    needs: \[(.+)\]$", verdict).group(1).split(", ")
            covered.update(needs)
            self.assertIn("gate", needs)
            self.assertNotIn("simulator-report", needs)
            self.assertEqual(any(j.startswith("compose-") for j in needs), name == "compose-verdict")
            self.assertIn("always() && needs.gate.outputs.run == 'true'", verdict)
            self.assertIn("needs.gate.outputs.trusted == 'true'", verdict)
            suite = 'compose' if name == 'compose-verdict' else 'flutter'
            self.assertCountEqual(needs, ('gate', *integration_verdict.SUITES[suite], *integration_verdict.SHARED))
        self.assertEqual(covered, set(jobs) - {"verdict", "compose-verdict", "simulator-report"})

    def test_unavailable_runners_do_not_trigger_auto_cancellation(self):
        source = (WORKFLOWS / "integration.yml").read_text()
        self.assertNotIn("macos-outage:", source)
        self.assertNotIn("runner_unavailable", source)
        self.assertFalse((WORKFLOWS / 'ci-cancel-macos-outage.yml').exists())
        self.assertIn("github.triggering_actor == 'github-actions[bot]' && format('recheck-{0}', github.run_id)", source)
        recheck = (WORKFLOWS / 'ci-recheck.yml').read_text()
        for required in ('types: [completed]', 'github.ref_protected', 'ref: ${{ github.sha }}',
                         'workflow_run.run_attempt == 1', "workflow_run.conclusion == 'failure'",
                         'persist-credentials: false', 'actions: write', 'checks: read', 'python3 -I'):
            self.assertIn(required, recheck)
        self.assertNotRegex(recheck, r'head_sha|download-artifact|/cancel|pull_request_target')
        self.assertIn("exclude: ${{ fromJSON(needs.gate.outputs.trusted != 'true'", job(source, "native-host"))

    def test_grouped_cases_never_cache_or_upload_an_sdk(self):
        for case in ("compose-build-case", "scene-lifecycle-case", "cross-simulator-case"):
            source = (ROOT / ".github/actions" / case / "action.yml").read_text()
            for _, _, body in steps(source):
                if "actions/cache" in body or "actions/upload-artifact" in body:
                    paths = re.findall(r"(?m)^        path: (?!\|)(.+)$|^          (\S.*)$", body.split("        key:")[0])
                    self.assertTrue(paths)
                    for fields in paths:
                        path = ''.join(fields)
                        self.assertTrue(path.startswith("${{ runner.temp }}/"), path)
                        self.assertRegex(path, r"/(gradle/(wrapper/dists|caches/modules-2)|konan/kotlin-native-prebuilt-\*|evidence|ios-simulator-smoke)(/|$)")
                        self.assertNotRegex(path.lower(), r"darwin|sdk|xcross|\.\.")


if __name__ == "__main__":
    unittest.main()
