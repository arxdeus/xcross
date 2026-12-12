# SPDX-License-Identifier: AGPL-3.0-only
import json
from pathlib import Path
import shutil
import struct
import tempfile
import unittest

import windows_native_hook as smoke

SCRIPTS = Path(__file__).resolve().parent
FIXTURE = SCRIPTS.parent / 'fixtures/flutter_native_hook'


def device(cpu=0x0100000c, platform=2):
    return struct.pack('<14I', 0xfeedfacf, cpu, 0, 6, 1, 24, 0, 0,
                       0x32, 24, platform, 0, 0, 0)


class NativeHookTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.app = root / 'probe'
        self.local = root / 'Example User/AppData/Local'
        self.dart = self.local / 'xcross/flutter-engine/workspaces/abc/bin/cache/dart-sdk/bin/dart.exe'
        self.dart.parent.mkdir(parents=True)
        self.dart.touch()
        tool = self.app / '.dart_tool'
        hook = tool / 'hooks_runner/windows_native_hook/1234'
        hook.mkdir(parents=True)
        self.trace = hook / 'stdout.txt'
        self.log = (f'Running `PATH=tools "{self.dart}" --packages={tool / "package_config.json"} '
                    f'{hook / "hook.dill"} --config={hook / "input.json"}`.\n'
                    'xcross-hook-host=windows_x64\n')
        self.trace.write_text(self.log)
        self.manifest = self.app / smoke.MANIFEST
        self.manifest.parent.mkdir(parents=True)
        entry = {smoke.ASSET: ['absolute', '@rpath/' + smoke.FRAMEWORK]}
        self.manifest.write_text(json.dumps({'native-assets': {'ios_arm64': entry}}))
        self.binary = self.app / 'build/xcross-ios/probe.app/Frameworks' / smoke.FRAMEWORK
        self.binary.parent.mkdir(parents=True)
        self.binary.write_bytes(device())

    def verify(self, abi='windows_x64'):
        smoke.verify(self.app, self.local, abi)

    def test_native_abis(self):
        self.verify()
        with self.assertRaisesRegex(ValueError, 'native hook host'):
            self.verify('windows_arm64')
        self.trace.write_text(self.log.replace('windows_x64', 'windows_arm64'))
        self.verify('windows_arm64')

    def test_requires_actual_execution_not_path_or_compilation(self):
        for log in (self.log.replace('abc', 'other'), self.log.replace('Running', 'Found'),
                    self.log.replace('--config=', '--output='), self.log.replace('hook.dill', 'other.dill')):
            self.trace.write_text(log)
            with self.assertRaisesRegex(ValueError, 'invocation'):
                self.verify()

    def test_fresh_copy_without_asset_fails(self):
        copy = shutil.copytree(self.app, self.app.with_name('negative'))
        self.verify()
        trace = next((copy / '.dart_tool').rglob('stdout.txt'))
        trace.write_text(self.log.replace(str(self.app), str(copy)))
        (copy / 'build/xcross-ios/probe.app/Frameworks' / smoke.FRAMEWORK).unlink()
        with self.assertRaises(FileNotFoundError):
            smoke.verify(copy, self.local, 'windows_x64')

    def test_manifest_target_identity_and_path(self):
        original = self.manifest.read_text()
        for key in ('ios_arm64', 'xcross_path_probe.dart', '@rpath/'):
            self.manifest.write_text(original.replace(key, 'other'))
            with self.assertRaisesRegex(ValueError, 'ARM64 probe'):
                self.verify()

    def test_device_only(self):
        for data in (device(platform=7), device(cpu=0x01000007), device()[:-1], b''):
            self.binary.write_bytes(data)
            with self.assertRaises(ValueError):
                self.verify()

    def test_smoke_contract(self):
        script = (SCRIPTS / 'smoke_windows_native_hook.ps1').read_text()
        self.assertNotIn('$env:APPDATA', script)
        self.assertNotIn('Remove-Item', script)
        commands = ['git clone', '--version --machine', 'pub get --enforce-lockfile',
                    'precache --ios', '--verbose flutter build --debug --no-pub', 'python "']
        offsets = [script.index(command) for command in commands] + [len(script)]
        for start, end in zip(offsets, offsets[1:]):
            self.assertIn('if ($LASTEXITCODE -ne 0) { throw', script[start:end])
        self.assertIn('493b58a7f990b9f69491a0116208c713946ece77', script)
        self.assertIn('xcross_path_probe.dart', (FIXTURE / 'hook/build.dart').read_text())
        self.assertNotIn('dev_dependencies:', (FIXTURE / 'pubspec.yaml').read_text())
        self.assertIn('native_toolchain_c:', (FIXTURE / 'pubspec.lock').read_text())


if __name__ == '__main__':
    unittest.main()
