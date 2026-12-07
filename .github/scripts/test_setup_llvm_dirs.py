# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

import unittest

from setup_llvm_dirs import llvm_dirs


class LlvmDirsTest(unittest.TestCase):
    def test_block_list(self):
        text = (
            "setup_managers: '/w/setup/managers.yaml'\n"
            "toolchains:\n"
            "  llvm:\n"
            "    - /opt/homebrew/opt/lld/bin\n"
            "    - '/opt/homebrew/opt/llvm/bin'\n"
            "  swift: /s\n"
        )
        self.assertEqual(
            llvm_dirs(text),
            ["/opt/homebrew/opt/lld/bin", "/opt/homebrew/opt/llvm/bin"],
        )

    def test_flow_list(self):
        text = "toolchains:\n  llvm: [/a/bin, '/b/bin']\n"
        self.assertEqual(llvm_dirs(text), ["/a/bin", "/b/bin"])

    def test_list_at_key_indent(self):
        text = "toolchains:\n  llvm:\n  - /a/bin\n  swift: /s\n"
        self.assertEqual(llvm_dirs(text), ["/a/bin"])

    def test_missing(self):
        self.assertEqual(llvm_dirs("setup_managers: x\n"), [])


if __name__ == "__main__":
    unittest.main()
