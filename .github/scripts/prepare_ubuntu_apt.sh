#!/usr/bin/env bash
# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

set -euo pipefail

# The hosted runner's Microsoft feed can return 403 and break both Swift
# installation and the later `xcross setup` apt update. Neither uses it.
for source in /etc/apt/sources.list.d/*.{list,sources}; do
  if [[ -f "$source" ]] && grep -Fq 'packages.microsoft.com/ubuntu/' "$source"; then
    echo "Disabling unused APT source: $source"
    sudo mv "$source" "$source.disabled"
  fi
done
