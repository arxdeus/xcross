# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Print the toolchains.llvm directories recorded in an xcross config."""

import re
import sys


def llvm_dirs(text):
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if not re.match(r"^toolchains:\s*$", line):
            continue
        for j in range(i + 1, len(lines)):
            child = lines[j]
            if child.strip() and not child[0].isspace():
                return []
            match = re.match(r"^(\s+)llvm:\s*(.*)$", child)
            if not match:
                continue
            rest = match.group(2).strip()
            if rest.startswith("["):
                return [_unquote(item) for item in rest.strip("[]").split(",") if item.strip()]
            indent = len(match.group(1))
            dirs = []
            for item in lines[j + 1:]:
                if not item.strip():
                    continue
                item_indent = len(item) - len(item.lstrip())
                stripped = item.strip()
                if not stripped.startswith("- ") or item_indent < indent:
                    break
                dirs.append(_unquote(stripped[2:]))
            return dirs
    return []


def _unquote(value):
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
        return value[1:-1]
    return value


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as handle:
        dirs = llvm_dirs(handle.read())
    if not dirs:
        sys.exit(f"no toolchains.llvm directories in {sys.argv[1]}")
    print("\n".join(dirs))
