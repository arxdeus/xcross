#!/bin/sh
# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

# Builds (if needed) and runs coreui_verify. macOS only.
# usage: tool/coreui_verify/run.sh <Assets.car> [--source X.xcassets] [--png-dir D] [--json F]
set -e
here=$(cd "$(dirname "$0")" && pwd)
bin=${COREUI_VERIFY_BIN:-${TMPDIR:-/tmp}/xcross-coreui-verify}
if [ ! -x "$bin" ] || [ "$here/main.m" -nt "$bin" ]; then
  clang -fobjc-arc -O1 -Wall -Wno-objc-method-access "$here/main.m" -o "$bin" \
    -framework Foundation -framework CoreGraphics -framework ImageIO \
    -framework UniformTypeIdentifiers \
    -F/System/Library/PrivateFrameworks -framework CoreUI
fi
exec "$bin" "$@"
