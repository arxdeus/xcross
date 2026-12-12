# SPDX-License-Identifier: AGPL-3.0-only
"""Verify stock hooks_runner launch evidence and the linked iPhone asset."""

import json
from pathlib import Path
import struct
import sys

ASSET = 'package:windows_native_hook/xcross_path_probe.dart'
FRAMEWORK = 'windows_native_hook.framework/windows_native_hook'
MANIFEST = 'build/xcross-native-assets/App.framework/flutter_assets/NativeAssetsManifest.json'


def verify_device(data):
    # The fixture has one architecture. Reject fat files and simulator arm64.
    if len(data) < 32:
        raise ValueError('Truncated Mach-O')
    magic, cpu, _, kind, count, size = struct.unpack_from('<6I', data)
    if (magic, cpu, kind) != (0xfeedfacf, 0x0100000c, 6):
        raise ValueError('Expected an ARM64 Mach-O dylib')
    pos, end = 32, 32 + size
    platforms = []
    for _ in range(count):
        if pos + 8 > end or end > len(data):
            raise ValueError('Truncated load commands')
        cmd, length = struct.unpack_from('<II', data, pos)
        if length < 8 or length % 8 or pos + length > end:
            raise ValueError('Invalid load command')
        if cmd == 0x32:  # LC_BUILD_VERSION
            if length < 24:
                raise ValueError('Truncated build version')
            platforms.append(struct.unpack_from('<I', data, pos + 8)[0])
        pos += length
    if pos != end or platforms != [2]:  # PLATFORM_IOS
        raise ValueError('Expected iOS device platform')


def verify(project, local, abi):
    if local.parts[-3:] != ('Example User', 'AppData', 'Local'):
        raise ValueError('Expected a spaced cache path')
    workspace = local / 'xcross/flutter-engine/workspaces'
    dart, = workspace.glob('*/bin/cache/dart-sdk/bin/dart.exe')
    if not dart.is_file():
        raise ValueError('Missing workspace Dart')
    # xcross --verbose echoes assemble but does not enable Flutter -v. Read the
    # actual verbose command persisted by hooks_runner, not a PATH substring.
    tool = project / '.dart_tool'
    trace, = (tool / 'hooks_runner/windows_native_hook').glob('*/stdout.txt')
    lines = trace.read_text(encoding='utf-8').splitlines()
    command = (f'"{dart}" --packages={tool / "package_config.json"} '
               f'{trace.parent / "hook.dill"} --config={trace.parent / "input.json"}')
    if not any(line.startswith('Running `') and
               line.casefold().endswith((command + '`.').casefold()) for line in lines):
        raise ValueError('Missing exact workspace hook invocation')
    if abi not in ('windows_x64', 'windows_arm64') or f'xcross-hook-host={abi}' not in lines:
        raise ValueError(f'Expected native hook host {abi}')
    print(f'{abi}: {command}')  # Never echo the environment from the runner log.
    assets = json.loads((project / MANIFEST).read_text(encoding='utf-8'))['native-assets']
    if assets.get('ios_arm64') != {ASSET: ['absolute', '@rpath/' + FRAMEWORK]}:
        raise ValueError(f'Expected iOS ARM64 probe {ASSET}')
    app, = (project / 'build/xcross-ios').glob('*.app')
    verify_device((app / 'Frameworks' / FRAMEWORK).read_bytes())
    print(f'Verified iOS device ARM64 {ASSET} in {app}')


if __name__ == '__main__':
    verify(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3])
