# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# SPDX-License-Identifier: AGPL-3.0-only

import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ACTION = Path(__file__).resolve().parents[1] / 'actions/scene-lifecycle-case'
SCRIPT = (ACTION / 'run.sh').read_text()

# Exercise control flow, globbing, pipelines and environment without macOS SDKs.
STUBS = r'''
rsync() { cp -R "$GITHUB_WORKSPACE" "$root/source"; }
curl() { :; }
shasum() { :; }
unzip() { :; }
git() { :; }
flutter() { :; }
swift() { :; }
rustup() { echo "rustup $*"; }
dart() {
  echo "dart $* $PATH $PUB_CACHE $XCROSS_CACHE_DIR $TMPDIR"
  if [[ $1 == run ]]; then mkdir -p build/cli/native/bundle; fi
}
xcross() {
  echo "xcross $*"
  if [[ $* == *' build '* ]]; then
    mkdir -p build/xcross-ios-simulator/Example.app
    if [[ $FAULT == duplicate ]]; then mkdir build/xcross-ios-simulator/Other.app; fi
    if [[ $FAULT == build ]]; then return 42; fi
  fi
}
python3() {
  echo "$*"
  case "$1" in
    */prepare_simulator_fixture.py) mkdir "$3" ;;
    */ios_bundle_check.py) if [[ $FAULT == static ]]; then return 43; fi ;;
    */simulator_smoke.py) if [[ $FAULT == smoke ]]; then return 44; fi ;;
  esac
}
'''


class SceneLifecycleTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / 'runner temp'
        self.workspace = Path(temp.name) / 'checkout'
        for path in ('packages/xcross', '.github/scripts', 'examples/flutter_example/rust'):
            (self.workspace / path).mkdir(parents=True)
        (self.workspace / '.github/scripts/prefetch_gradle_wrapper.sh').touch()
        (self.workspace / 'examples/flutter_example/rust/rust-toolchain.toml').write_text('channel = "stable"\n')

    def run_case(self, app, fault='', expected=0):
        script = SCRIPT.replace('/usr/bin/uname -m', 'echo arm64').replace(
            '/usr/libexec/java_home -v 21 -a arm64', 'echo /jdk').replace(
            '"$JAVA_HOME/bin/java"', 'echo java').replace('/usr/bin/xcrun', 'echo xcrun')
        env = dict(os.environ, APP=app, FAULT=fault, GITHUB_WORKSPACE=str(self.workspace),
                   RUNNER_TEMP=str(self.root), DEVELOPER_DIR='/devdir', XCODE_APP='/Xcode',
                   FLUTTER_VERSION='stable', JAVA_HOME='')
        result = subprocess.run(['bash', '-c', STUBS + script], env=env, cwd=self.workspace,
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return result.stdout

    def test_isolated_native_builds_and_lifecycle(self):
        compose = self.run_case('compose')
        flutter = self.run_case('flutter')
        self.assertNotIn('GITHUB_PATH', SCRIPT)
        self.assertNotIn('GITHUB_ENV', SCRIPT)
        self.assertFalse((self.workspace / 'packages/xcross/build').exists())
        for app, output, tool in [('compose', compose, 'dart-sdk'), ('flutter', flutter, 'flutter')]:
            root = self.root / f'scene-{app}'
            self.assertIn(f'dart pub get {root}/{tool}/bin:', output)
            self.assertIn(f'{root}/pub {root}/cache {root}/tmp', output)
            self.assertIn('dart run tool/build_xcross.dart', output)
            self.assertIn('-verify_arch arm64', output)
            self.assertIn('xcross sdk install /Xcode', output)
            self.assertIn(f'--output {root}/evidence/{app}-ios27', output)
            self.assertIn('--require-scene-lifecycle --minimum-runtime 27.0 --boot-timeout 600', output)
            self.assertTrue((root / 'evidence/sdk-install.log').exists())
        self.assertIn('/jdk/bin:', compose)
        self.assertNotIn('/jdk/bin:', flutter)
        self.assertIn('--source examples/compose_app', compose)
        self.assertIn('xcross --verbose compose setup', compose)
        self.assertIn('xcross --verbose compose build --target-platform simulator', compose)
        self.assertIn('--expect-scene-delegate XcrossSceneDelegate --no-main-storyboard --allow-missing-assets-car', compose)
        self.assertIn('--ready-marker XCROSS_COMPOSE_READY', compose)
        self.assertIn('--target aarch64-apple-ios-sim --target aarch64-apple-ios', flutter)
        self.assertIn('xcross --verbose flutter build --target-platform simulator --debug', flutter)
        self.assertIn('--expect-scene-delegate Runner.SceneDelegate --expect-scene-storyboard Main', flutter)
        self.assertIn('--observe-seconds 30 --grace-seconds 10 --ready-marker XCROSS_FLUTTER_EXAMPLE_READY', flutter)

    def test_failed_build_does_not_pass_through_tee_or_contaminate_sibling(self):
        self.assertNotIn('simulator_smoke.py', self.run_case('compose', 'build', 42))
        self.run_case('flutter')

    def test_assertions_fail_closed(self):
        self.assertNotIn('simulator_smoke.py', self.run_case('compose', 'static', 43))
        self.run_case('flutter', 'smoke', 44)

    def test_ambiguous_bundle_and_unknown_app(self):
        self.run_case('flutter', 'duplicate', 1)
        self.run_case('../bad', expected=2)

    def test_only_uploads_are_advisory(self):
        action = (ACTION / 'action.yml').read_text()
        self.assertIn('run: bash "$GITHUB_ACTION_PATH/run.sh"', action)
        self.assertIn('APP: ${{ inputs.app }}', action)
        self.assertIn('simulator-report-ios27-${{ inputs.app }}', action)
        self.assertIn('if: failure() || cancelled()', action)
        self.assertEqual(action.count('continue-on-error: true'), 2)
        self.assertEqual(action.count('continue-on-error: true\n      uses: actions/upload-artifact@'), 2)
        for suffix in ('/*/result.json', '/*/screenshot.png', ''):
            self.assertIn('/scene-${{ inputs.app }}/evidence' + suffix + '\n', action)


if __name__ == '__main__':
    unittest.main()
