# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""SDK source identity and stamp regression tests."""

from test_xcross_ci import DriverTest, ROOT


class SdkIdentityTest(DriverTest):
    def key(self, src, **env):
        self.github_output.write_text("")
        result = self.run_driver("sdk-cache-key", XCROSS_XCODE_XIP=src, GITHUB_ACTIONS="true", **env)
        self.assertNotIn("path-token", result.stdout + result.stderr + self.github_output.read_text())
        key = self.outputs()["sdk-cache-key"]
        if not key:
            self.assertIn("sdk-revision", result.stderr)
        return key

    def test_opaque_sources_bypass_cache_unless_identified(self):
        src = "https://host/download/path-token?signature=1"
        for path in (src, "https://host/Xcode_27.0_path-token.xip", "https://host/Xcode.xip", ""):
            self.assertEqual(self.key(path), "")
        first = self.key(src, XCROSS_SDK_REVISION="27A")
        self.assertTrue(first.startswith("xcross-darwin-"))
        self.assertEqual(first, self.key("https://other/new-token", XCROSS_SDK_REVISION="27A"))
        self.assertNotEqual(first, self.key(src, XCROSS_SDK_REVISION="27B"))
        self.assertEqual(self.key(src, XCROSS_SDK_CACHE_KEY="public-key"), "public-key")

    def test_versioned_filename(self):
        first = self.key("https://host/path-token/Xcode_27.0.xip?signature=1#fragment")
        self.assertTrue(first)
        self.assertEqual(first, self.key("/tmp/Xcode_27.0.xip"))
        self.assertNotEqual(first, self.key("/tmp/Xcode_27.1.xip"))

    def test_fixed_cache_stamp(self):
        xip = self.tmp / "Xcode.xip"
        xip.write_bytes(b"xar!rest")
        for revision, installs in [("27A", 1), ("27A", 1), ("27B", 2), ("", 3), ("", 4)]:
            self.run_driver("darwin-sdk", XCROSS_XCODE_XIP=str(xip), XCROSS_SDK_REVISION=revision)
            self.assertEqual(len(self.calls()), installs)

    def test_action_gates_restore_and_save_and_pairs_stamp_inputs(self):
        action = (ROOT / "action.yml").read_text()
        self.assertEqual(action.count("inputs.sdk-cache == 'true' && steps.sdk-key.outputs.sdk-cache-key != ''"), 2)
        for name in ("sdk-revision", "sdk-cache-key", "swift-version"):
            mapping = "XCROSS_" + name.upper().replace("-", "_") + ": ${{ inputs." + name + " }}"
            self.assertEqual(action.split("- name: Resolve Darwin SDK cache key")[1].count(mapping), 2)
