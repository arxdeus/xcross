# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Keep action.yml, the GitLab component and ci/xcross-ci.sh in step.

Both front ends only translate their inputs into XCROSS_* variables for the
driver, so a renamed variable or an input nobody forwards would silently do
nothing. Plain-text checks, no YAML library needed.
"""

import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
ACTION = (ROOT / "action.yml").read_text()
COMPONENT = (ROOT / "ci" / "gitlab" / "templates" / "build.yml").read_text()
DRIVER = (ROOT / "ci" / "xcross-ci.sh").read_text()

# Variables the front ends set for their own plumbing, not for the driver.
PLUMBING = {"XCROSS_CI_DIR", "XCROSS_CI_REF", "XCROSS_ASC_PRIVATE_KEY_INPUT"}


def driver_reads(name):
    return re.search(r"\$\{?" + re.escape(name) + r"\b", DRIVER) is not None


def block(text, key):
    """Lines of a top-level YAML block (`inputs:`), up to the next one."""
    match = re.search(rf"^{key}:\n((?:[ \t].*\n|\n)*)", text, re.M)
    return match.group(1) if match else ""


class WorkflowTest(unittest.TestCase):
    workflow = (ROOT / ".github/workflows/ci-integrations.yml").read_text()
    jobs = block(workflow, "jobs")

    def test_smoke_defaults_off(self):
        for trigger in ("workflow_call", "workflow_dispatch"):
            self.assertRegex(self.workflow, rf"  {trigger}:\n    inputs:\n      end_to_end:\n"
                             r"(?:        description: .*\n)?        type: boolean\n        default: false\n")

    def test_release_driver_matrix(self):
        driver = self.jobs.split("  driver:\n")[1].split("  action:\n")[0]
        hosts = re.search(r"os: \[(.*?)\]", driver).group(1).split(", ")
        self.assertCountEqual(hosts, ["ubuntu-24.04", "ubuntu-24.04-arm", "windows-2022", "windows-11-arm"])
        self.assertIn("XCROSS_VERSION: latest", driver)
        self.assertIn("XCROSS_VERIFY_ATTESTATION: 'true'", driver)
        for command in ("install-xcross", "install-toolchain", "sdk-cache-key"):
            self.assertIn(f"bash ci/xcross-ci.sh {command}", driver)

    def test_windows_driver_uses_checkout_setup_manifest(self):
        driver = self.jobs.split("- name: install-toolchain\n")[1].split("- name:")[0]
        self.assertIn("XCROSS_CI_WINDOWS_SETUP_MANIFEST: ${{ github.workspace }}/setup/managers.yaml", driver)
        powershell = (ROOT / "ci/xcross-ci.ps1").read_text()
        self.assertIn("Resolve-Path -LiteralPath $env:XCROSS_CI_WINDOWS_SETUP_MANIFEST", powershell)
        self.assertIn("setup_managers: '$manifest'", powershell)

    def test_unsigned_smoke_requires_opt_in(self):
        checks = self.jobs
        publish = (ROOT / '.github/workflows/publish.yml').read_text()
        self.assertNotIn("secrets.", checks)
        self.assertNotIn('publish-gem:', checks)
        self.assertIn('  publish-gem:', publish)
        self.assertIn('on:\n  workflow_call:', publish)
        self.assertEqual(publish.count("github.event_name == 'push' && startsWith(github.ref, 'refs/tags/v')"), 2)
        self.assertIn('id-token: write', publish)
        self.assertIn('secrets.RUBYGEMS_API_KEY', publish)
        smoke = checks.split("  action:\n")[1]
        self.assertIn("if: inputs.end_to_end\n", smoke)
        self.assertIn("uses: ./\n", smoke)
        self.assertIn("sdk-cache-key: xcross-darwin-linux-x64", smoke)
        self.assertIn('test "$CACHE_HIT" = true', smoke)
        self.assertIn('test "$SIGNED" = false', smoke)
        self.assertIn("bundle exec ruby -Ilib spec/unsigned_flutter_smoke.rb", smoke)
        self.assertNotRegex(smoke, r"(?m)^ +(?:sign|upload|xcode-xip|app-store-connect-[\w-]+):")


class ActionTest(unittest.TestCase):
    def test_every_input_is_forwarded(self):
        inputs = re.findall(r"^  ([a-z0-9-]+):\n", block(ACTION, "inputs"), re.M)
        self.assertGreater(len(inputs), 30)
        for name in inputs:
            with self.subTest(input=name):
                self.assertIn(f"inputs.{name}", ACTION.split("\nruns:", 1)[1])

    def test_every_variable_reaches_the_driver(self):
        for name in sorted(set(re.findall(r"^\s+(XCROSS_[A-Z0-9_]+):", ACTION, re.M))):
            with self.subTest(variable=name):
                self.assertTrue(driver_reads(name), f"{name} is set but xcross-ci.sh never reads it")

    def test_every_output_comes_from_a_step(self):
        for step, output in re.findall(r"steps\.([a-z-]+)\.outputs\.([a-z-]+)", ACTION):
            with self.subTest(output=output):
                self.assertRegex(ACTION, rf"id: {step}\n")
                if step not in ("sdk-restore",):
                    self.assertIn(f"ci_set_output {output} ", DRIVER)

    def test_third_party_actions_are_pinned(self):
        for ref in re.findall(r"uses: ([^\s]+)", ACTION):
            with self.subTest(uses=ref):
                self.assertRegex(ref, r"@[0-9a-f]{40}$")

    def test_swift_inputs_and_framework_lockstep(self):
        inputs = block(ACTION, "inputs")
        for name in ("project", "scheme", "product"):
            with self.subTest(input=name):
                self.assertRegex(inputs, rf"(?m)^  {name}:\n")
        runs = ACTION.split("\nruns:", 1)[1]
        for input_name, env_name in (
            ("project", "XCROSS_SWIFT_PROJECT"),
            ("scheme", "XCROSS_SCHEME"),
            ("product", "XCROSS_PRODUCT"),
        ):
            self.assertRegex(runs, rf"{env_name}:\s+\$\{{\{{\s*inputs\.{input_name}\s*\}}\}}")
            self.assertTrue(driver_reads(env_name))
        self.assertIn("swift", re.search(r"^  framework:\n(?:    .*\n)+", inputs, re.M).group(0))
        self.assertIn("swift", block(ACTION, "outputs"))


class ComponentTest(unittest.TestCase):
    def test_spec_header_and_job(self):
        self.assertRegex(COMPONENT, r"(?m)^spec:\n  inputs:\n")
        self.assertIn("\n---\n", COMPONENT)

    def test_inputs_are_declared_and_used(self):
        header, body = COMPONENT.split("\n---\n", 1)
        declared = set(re.findall(r"^    ([a-z0-9-]+):\n", header, re.M))
        used = set(re.findall(r"\$\[\[ inputs\.([a-z0-9-]+) \]\]", body))
        self.assertEqual(used - declared, set(), "undeclared inputs")
        self.assertEqual(declared - used, set(), "inputs never used")

    def test_every_variable_reaches_the_driver(self):
        body = COMPONENT.split("\n---\n", 1)[1]
        for name in sorted(set(re.findall(r"^\s+(XCROSS_[A-Z0-9_]+):", body, re.M)) - PLUMBING):
            with self.subTest(variable=name):
                self.assertTrue(driver_reads(name), f"{name} is set but xcross-ci.sh never reads it")

    def test_credentials_never_cached_or_uploaded(self):
        body = COMPONENT.split("\n---\n", 1)[1]
        cached = re.findall(r"^\s+- (\.xcross-ci/\S+)", body, re.M)
        self.assertTrue(cached)
        for path in cached:
            with self.subTest(path=path):
                self.assertNotIn("signing", path)
                self.assertNotIn("secrets", path)
                self.assertFalse(path.rstrip("/").endswith("config/xcross"))
        self.assertIn("cleanup", body.split("after_script:", 1)[1])

    def test_swift_inputs_and_framework_lockstep(self):
        header, body = COMPONENT.split("\n---\n", 1)
        self.assertRegex(header, r"options:\s*\[auto,\s*flutter,\s*compose,\s*swift\]")
        for input_name, env_name in (
            ("project", "XCROSS_SWIFT_PROJECT"),
            ("scheme", "XCROSS_SCHEME"),
            ("product", "XCROSS_PRODUCT"),
        ):
            self.assertRegex(header, rf"(?m)^    {input_name}:\n")
            self.assertRegex(body, rf"{env_name}:\s+\$\[\[\s*inputs\.{input_name}\s*\]\]")
            self.assertTrue(driver_reads(env_name))


if __name__ == "__main__":
    unittest.main()
