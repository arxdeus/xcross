# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Tests for ci/xcross-ci.sh, the driver behind action.yml and ci/gitlab.

A fake `xcross` on PATH records its argv and prints what the real one does,
so every subcommand runs end to end without Apple, Swift or a network.
"""

import base64
import hashlib
import io
import os
import pathlib
import shutil
import stat
import subprocess
import tarfile
import tempfile
import textwrap
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "ci" / "xcross-ci.sh"

FAKE_XCROSS = textwrap.dedent(
    """\
    #!/usr/bin/env bash
    [ "$1" = --version ] || printf '%s\\n' "$*" >> "$FAKE_LOG"
    if [ -n "${XCROSS_BUNDLE_ID:-}" ]; then echo "XCROSS_BUNDLE_ID=$XCROSS_BUNDLE_ID" >> "$FAKE_LOG"; fi
    case "$1" in
      --version) echo "xcross 9.9.9"; exit 0 ;;
      sdk)
        sdk="$XDG_CONFIG_HOME/xcross/swift-sdks/xcross-darwin.artifactbundle"
        mkdir -p "$sdk" && echo '{}' > "$sdk/info.json" && echo '{}' > "$sdk/swift-sdk.json"
        exit 0 ;;
      upload)
        printf '\033[2m›\033[0m  Upload id     0f1e2d3c-aaaa-bbbb\n'
        exit "${FAKE_EXIT:-0}" ;;
    esac
    for arg in "$@"; do
      case "$arg" in
        build)
          out="${FAKE_OUT_DIR:-$PWD/build/xcross-ios}"
          mkdir -p "$out/My App.app" "$out/My App.app.dSYM"
          if printf '%s\\n' "$@" | grep -qx -- --ipa; then
            : > "$out/My App.ipa"; target="$out/My App.ipa"
          else
            target="$out/My App.app"
          fi
          if [ -z "${FAKE_NO_WROTE:-}" ]; then
            if printf '%s\\n' "$@" | grep -qxE -- '--sign|--export-method'; then
              printf '\\033[32m✓\\033[0m Wrote %s (signed as XCR-TEAM.com.example.app)  1.2s\\n' "$target"
            else
              printf '✓ Wrote unsigned %s (use --sign, xcross flutter run, or an external re-signer)\\n' "$target"
            fi
          fi
          exit "${FAKE_EXIT:-0}" ;;
      esac
    done
    exit 0
    """
)


def make_tar(members):
    """members: list of (name, bytes or None for a directory, type)."""
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as archive:
        for name, data, kind in members:
            info = tarfile.TarInfo(name)
            if kind == "dir":
                info.type = tarfile.DIRTYPE
                info.mode = 0o755
                archive.addfile(info)
            elif kind == "symlink":
                info.type = tarfile.SYMTYPE
                info.linkname = data
                archive.addfile(info)
            else:
                info.size = len(data)
                info.mode = 0o600
                archive.addfile(info, io.BytesIO(data))
    return buffer.getvalue()


class DriverTest(unittest.TestCase):
    def setUp(self):
        self.tmp = pathlib.Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        fake = self.bin / "xcross"
        fake.write_text(FAKE_XCROSS)
        fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
        flutter = self.bin / "flutter"
        flutter.write_text("#!/bin/sh\nexit 0\n")
        flutter.chmod(0o755)
        swift = self.bin / "swift"
        swift.write_text("#!/bin/sh\nexit 0\n")
        swift.chmod(0o755)
        self.log = self.tmp / "xcross.log"
        self.project = self.tmp / "app"
        self.project.mkdir()
        (self.project / "pubspec.yaml").write_text("name: my_app\n")
        self.config_home = self.tmp / "config"
        self.github_output = self.tmp / "github_output"
        self.github_output.touch()
        self.dotenv = self.tmp / "outputs.env"

    def env(self, **extra):
        env = {
            "PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}",
            "HOME": str(self.tmp / "home"),
            "XDG_CONFIG_HOME": str(self.config_home),
            "XCROSS_CI_HOME": str(self.tmp / "ci-home"),
            "FAKE_LOG": str(self.log),
            "GITHUB_OUTPUT": str(self.github_output),
            "XCROSS_CI_OUTPUTS": str(self.dotenv),
            "XCROSS_PROJECT_DIR": str(self.project),
        }
        env.update(extra)
        return env

    def run_driver(self, *args, check=True, **extra):
        result = subprocess.run(
            ["bash", str(SCRIPT), *args],
            env=self.env(**extra),
            capture_output=True,
            text=True,
        )
        if check and result.returncode != 0:
            self.fail(f"exit {result.returncode}\n{result.stdout}\n{result.stderr}")
        return result

    def run_function(self, code, **extra):
        return subprocess.run(
            ["bash", "-c", f'XCROSS_CI_SOURCED=1 . "{SCRIPT}"; {code}'],
            env=self.env(**extra),
            capture_output=True,
            text=True,
        )

    def outputs(self):
        lines = self.github_output.read_text().splitlines()
        return dict(line.split("=", 1) for line in lines if "=" in line)

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []


class BuildTest(DriverTest):
    def test_unsigned_flutter_release_ipa(self):
        self.run_driver("build")
        self.assertIn("flutter build --release --target-platform iphone --ipa", self.calls())
        outputs = self.outputs()
        expected = str((self.project / "build/xcross-ios/My App.ipa").resolve())
        self.assertEqual(os.path.realpath(outputs["path"]), expected)
        self.assertEqual(os.path.realpath(outputs["ipa-path"]), expected)
        self.assertEqual(outputs["signed"], "false")
        self.assertEqual(outputs["framework"], "flutter")
        self.assertNotIn("bundle-id", outputs)
        self.assertTrue(outputs["dsym-path"].endswith("My App.app.dSYM"))
        dotenv = self.dotenv.read_text()
        self.assertIn("XCROSS_OUTPUT_IPA_PATH=", dotenv)
        self.assertIn("XCROSS_OUTPUT_SIGNED=false", dotenv)

    def test_signed_build_parses_bundle_id_through_ansi(self):
        result = self.run_driver(
            "build",
            XCROSS_SIGN="true",
            XCROSS_UDID="00008110-000A1B2C3D4E5F60",
            XCROSS_BUNDLE_ID_MODE="original",
        )
        call = self.calls()[0]
        self.assertIn("--sign --udid 00008110-000A1B2C3D4E5F60", call)
        self.assertIn("XCROSS_BUNDLE_ID=original", self.calls())
        outputs = self.outputs()
        self.assertEqual(outputs["bundle-id"], "XCR-TEAM.com.example.app")
        self.assertEqual(outputs["signed"], "true")
        self.assertTrue(outputs["path"].endswith("My App.ipa"))
        # No signing identity was restored, so the job warns about quota.
        self.assertIn("development certificate", result.stdout + result.stderr)

    def test_app_store_export_signs_without_a_device(self):
        result = self.run_driver("build", XCROSS_EXPORT_METHOD="app-store", XCROSS_IPA="false")
        call = self.calls()[0]
        self.assertIn("flutter build --release --target-platform iphone --ipa --export-method app-store", call)
        self.assertNotIn("--sign", call)
        self.assertNotIn("--udid", call)
        outputs = self.outputs()
        self.assertEqual(outputs["signed"], "true")
        self.assertEqual(outputs["export-method"], "app-store")
        self.assertIn("Apple Distribution certificate", result.stdout + result.stderr)

    def test_app_store_export_rejects_debug_and_devices(self):
        for extra in (
            {"XCROSS_MODE": "debug"},
            {"XCROSS_UDID": "00008110-000A1B2C3D4E5F60"},
            {"XCROSS_TARGET_PLATFORM": "simulator"},
            {"XCROSS_EXPORT_METHOD": "enterprise"},
        ):
            env = {"XCROSS_EXPORT_METHOD": "app-store", **extra}
            result = self.run_driver("build", check=False, **env)
            self.assertNotEqual(result.returncode, 0, extra)
        self.assertEqual(self.calls(), [])

    def test_ad_hoc_export_allows_profile_builds(self):
        self.run_driver("build", XCROSS_EXPORT_METHOD="ad-hoc", XCROSS_MODE="profile")
        self.assertIn("--profile --target-platform iphone --ipa --export-method ad-hoc", self.calls()[0])

    def test_upload_sends_the_built_ipa(self):
        self.run_driver("build", XCROSS_EXPORT_METHOD="app-store")
        self.run_driver(
            "upload",
            XCROSS_APP_STORE_APP_ID="123456789",
            XCROSS_UPLOAD_WAIT="false",
            XCROSS_UPLOAD_TIMEOUT="45",
        )
        call = self.calls()[-1]
        self.assertTrue(call.startswith("upload "), call)
        self.assertTrue(call.endswith("My App.ipa --app-id 123456789 --no-wait --timeout 45"), call)
        self.assertEqual(self.outputs()["upload-id"], "0f1e2d3c-aaaa-bbbb")

    def test_upload_needs_an_ipa(self):
        result = self.run_driver("upload", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("run build first", result.stderr)
        self.run_driver("build", XCROSS_IPA="false")
        result = self.run_driver("upload", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("needs an .ipa", result.stderr)

    def test_failed_build_clears_previous_upload_artifact(self):
        self.run_driver("build", XCROSS_EXPORT_METHOD="app-store")
        failed = self.run_driver("build", check=False, FAKE_EXIT="1")
        self.assertNotEqual(failed.returncode, 0)
        result = self.run_driver("upload", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("run build first", result.stderr)
        self.assertFalse(any(call.startswith("upload ") for call in self.calls()))

    def test_failed_upload_fails_the_step(self):
        self.run_driver("build", XCROSS_EXPORT_METHOD="app-store")
        result = self.run_driver("upload", check=False, FAKE_EXIT="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("xcross upload failed", result.stderr)

    def test_sign_requires_udid(self):
        result = self.run_driver("build", check=False, XCROSS_SIGN="true")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("udid", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_flutter_flags(self):
        self.run_driver(
            "build",
            XCROSS_MODE="profile",
            XCROSS_IPA="false",
            XCROSS_TARGET="lib/main_staging.dart",
            XCROSS_FLAVOR="staging",
            XCROSS_BUILD_NAME="1.2.3",
            XCROSS_BUILD_NUMBER="42",
            XCROSS_DART_DEFINES="API=https://x.test\n\n  MODE=a b  \n",
            XCROSS_DART_DEFINE_FROM_FILE="env/staging.json",
            XCROSS_SPLIT_DEBUG_INFO="build/symbols",
            XCROSS_OBFUSCATE="true",
            XCROSS_TREE_SHAKE_ICONS="false",
            XCROSS_PUB="false",
            XCROSS_VERBOSE="true",
            XCROSS_EXTRA_ARGS="--foo  bar",
        )
        self.assertEqual(
            self.calls()[0],
            "--verbose flutter build --profile --target lib/main_staging.dart "
            "--flavor staging --build-name 1.2.3 --build-number 42 "
            "--dart-define API=https://x.test --dart-define MODE=a b "
            "--dart-define-from-file env/staging.json --split-debug-info build/symbols "
            "--obfuscate --no-tree-shake-icons --no-pub --target-platform iphone --foo bar",
        )
        self.assertTrue(self.outputs()["app-path"].endswith("My App.app"))

    def test_obfuscate_needs_split_debug_info(self):
        result = self.run_driver("build", check=False, XCROSS_OBFUSCATE="true")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("split-debug-info", result.stderr)

    def test_compose_detected_from_gradle(self):
        (self.project / "pubspec.yaml").unlink()
        (self.project / "settings.gradle.kts").write_text("")
        self.run_driver(
            "build",
            XCROSS_BUNDLE_ID_OVERRIDE="com.example.compose",
            XCROSS_ENTRY="swift",
            XCROSS_IOS_APP_DIR="iosApp",
        )
        calls = self.calls()
        self.assertEqual(calls[0], "compose setup")
        self.assertEqual(
            calls[1],
            "compose build --configuration release --bundle-id com.example.compose "
            "--entry swift --ios-app-dir iosApp --target-platform iphone --ipa",
        )
        self.assertEqual(self.outputs()["framework"], "compose")

    def test_compose_rejects_profile(self):
        result = self.run_driver("build", check=False, XCROSS_FRAMEWORK="compose", XCROSS_MODE="profile")
        self.assertNotEqual(result.returncode, 0)

    def test_swift_detected_from_package_swift_and_xcross_project_yaml(self):
        (self.project / "pubspec.yaml").unlink()
        (self.project / "Package.swift").write_text("// swift-tools-version: 6.0\n")
        self.run_driver(
            "build",
            XCROSS_MODE="debug",
            XCROSS_PRODUCT="MyApp",
            XCROSS_BUNDLE_ID_OVERRIDE="com.example.swiftpm",
            XCROSS_APP_NAME="MyApp",
            XCROSS_IPA="false",
            XCROSS_TARGET_PLATFORM="simulator",
        )
        self.assertEqual(
            self.calls(),
            [
                "swift build --configuration debug --product MyApp "
                "--bundle-id com.example.swiftpm --app-name MyApp "
                "--target-platform simulator"
            ],
        )
        outputs = self.outputs()
        self.assertEqual(outputs["framework"], "swift")
        self.assertEqual(outputs["signed"], "false")
        self.assertTrue(outputs["app-path"].endswith("My App.app"))

        (self.project / "Package.swift").unlink()
        # Non-swift xcross_project.yaml must not detect swift.
        (self.project / "xcross_project.yaml").write_text("bundle_id: original\n")
        res = self.run_driver("build", check=False)
        self.assertNotEqual(res.returncode, 0)

        (self.project / "xcross_project.yaml").write_text(
            "swift:\n  bundle_id: com.example.swiftapp\n"
        )
        self.github_output.write_text("")
        self.run_driver("build")
        self.assertEqual(
            self.calls()[-1],
            "swift build --configuration release --target-platform iphone --ipa",
        )
        self.assertEqual(self.outputs()["framework"], "swift")

    def test_swift_detected_from_xcode_containers(self):
        (self.project / "pubspec.yaml").unlink()
        for container in ("My App.xcodeproj", "My App.xcworkspace"):
            with self.subTest(container=container):
                path = self.project / container
                path.mkdir()
                self.github_output.write_text("")
                self.log.unlink(missing_ok=True)
                self.run_driver(
                    "build",
                    XCROSS_SWIFT_PROJECT=container,
                    XCROSS_SCHEME="AppScheme",
                    XCROSS_SIGN="true",
                    XCROSS_UDID="00008110-000A1B2C3D4E5F60",
                    XCROSS_VERBOSE="true",
                    XCROSS_EXTRA_ARGS="--foo bar",
                )
                self.assertEqual(
                    self.calls(),
                    [
                        f"--verbose swift build --configuration release --project {container} "
                        "--scheme AppScheme --target-platform iphone --ipa "
                        "--sign --udid 00008110-000A1B2C3D4E5F60 --foo bar"
                    ],
                )
                outputs = self.outputs()
                self.assertEqual(outputs["framework"], "swift")
                self.assertEqual(outputs["signed"], "true")
                self.assertEqual(outputs["bundle-id"], "XCR-TEAM.com.example.app")
                self.assertTrue(outputs["ipa-path"].endswith("My App.ipa"))
                shutil.rmtree(path)

    def test_explicit_swift_framework_and_flags(self):
        (self.project / "pubspec.yaml").unlink()
        self.run_driver(
            "build",
            XCROSS_FRAMEWORK="swift",
            XCROSS_MODE="release",
            XCROSS_SWIFT_PROJECT="ios/App.xcodeproj",
            XCROSS_SCHEME="App",
            XCROSS_PRODUCT="AppTarget",
            XCROSS_BUNDLE_ID_OVERRIDE="com.example.app",
            XCROSS_APP_NAME="ExampleApp",
            XCROSS_EXPORT_METHOD="app-store",
        )
        self.assertEqual(
            self.calls(),
            [
                "swift build --configuration release --project ios/App.xcodeproj "
                "--scheme App --product AppTarget --bundle-id com.example.app "
                "--app-name ExampleApp --target-platform iphone --ipa --export-method app-store"
            ],
        )
        outputs = self.outputs()
        self.assertEqual(outputs["framework"], "swift")
        self.assertEqual(outputs["export-method"], "app-store")
        self.assertEqual(outputs["signed"], "true")

    def test_swift_auto_detection_precedence(self):
        (self.project / "Package.swift").write_text("")
        out = self.run_function("cd \"$XCROSS_PROJECT_DIR\" && detect_framework")
        self.assertEqual(out.stdout.strip(), "flutter")

        (self.project / "pubspec.yaml").unlink()
        (self.project / "settings.gradle.kts").write_text("")
        out = self.run_function("cd \"$XCROSS_PROJECT_DIR\" && detect_framework")
        self.assertEqual(out.stdout.strip(), "compose")

    def test_swift_rejects_profile_and_invalid_framework(self):
        result = self.run_driver("build", check=False, XCROSS_FRAMEWORK="swift", XCROSS_MODE="profile")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("debug or release", result.stderr)
        result = self.run_driver("build", check=False, XCROSS_FRAMEWORK="react-native")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("auto, flutter, compose or swift", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_swift_requires_swift_on_path_and_supports_swift_exe(self):
        (self.project / "pubspec.yaml").unlink()
        (self.project / "Package.swift").write_text("")
        missing = self.run_function(
            'command() { if [ "$1" = -v ] && { [ "$2" = swift ] || [ "$2" = swift.exe ]; }; then return 1; fi; builtin command "$@"; }; cmd_build'
        )
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn("swift is not on PATH", missing.stderr)
        self.assertEqual(self.calls(), [])

        win_swift = self.run_function(
            'command() { if [ "$1" = -v ] && [ "$2" = swift ]; then return 1; fi; if [ "$1" = -v ] && [ "$2" = swift.exe ]; then return 0; fi; builtin command "$@"; }; cmd_build',
            XCROSS_MODE="debug",
            XCROSS_IPA="false",
        )
        self.assertEqual(win_swift.returncode, 0, win_swift.stderr)
        self.assertEqual(
            self.calls(),
            ["swift build --configuration debug --target-platform iphone"],
        )

    def test_swift_simulator_fallback_artifact(self):
        (self.project / "pubspec.yaml").unlink()
        (self.project / "Package.swift").write_text("")
        sim_dir = self.project / "build/xcross-ios/simulator"
        self.run_driver(
            "build",
            XCROSS_MODE="debug",
            XCROSS_TARGET_PLATFORM="simulator",
            XCROSS_IPA="false",
            FAKE_OUT_DIR=str(sim_dir),
            FAKE_NO_WROTE="1",
        )
        outputs = self.outputs()
        expected = str((sim_dir / "My App.app").resolve())
        self.assertEqual(os.path.realpath(outputs["path"]), expected)
        self.assertEqual(os.path.realpath(outputs["app-path"]), expected)
        self.assertEqual(outputs["framework"], "swift")

    def test_failed_build_fails_the_step(self):
        result = self.run_driver("build", check=False, FAKE_EXIT="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("path=", self.github_output.read_text())

    def test_unknown_framework_without_project_files(self):
        (self.project / "pubspec.yaml").unlink()
        result = self.run_driver("build", check=False)
        self.assertIn("cannot tell the framework", result.stderr)


class ParseTest(DriverTest):
    def parse(self, line, function="parse_output_path"):
        log = self.tmp / "build.log"
        log.write_text(f"✓ Compiling Runner 0.6s\n{line}\n")
        return self.run_function(f'{function} "{log}"').stdout.strip()

    def test_paths(self):
        cases = {
            "✓ Wrote unsigned /b/x/my_app.ipa (use --sign, xcross flutter run, or an external re-signer)": "/b/x/my_app.ipa",
            "✓ Wrote /b/x/My App.app (signed as XCR-T.com.example.app)": "/b/x/My App.app",
            "✓ Wrote /b/x/a.ipa": "/b/x/a.ipa",
            "✓ Wrote /b/x/a.ipa   3.4s": "/b/x/a.ipa",
            "Wrote C:\\a\\b\\app.ipa (signed as a.b.app)": "C:\\a\\b\\app.ipa",
            "✓ Wrote .vscode/launch.json": "",
        }
        for line, expected in cases.items():
            with self.subTest(line=line):
                self.assertEqual(self.parse(line), expected)

    def test_signed_bundle_id(self):
        self.assertEqual(
            self.parse("✓ Wrote /b/a.ipa (signed as com.example.app)", "parse_signed_bundle_id"),
            "com.example.app",
        )
        self.assertEqual(self.parse("✓ Wrote unsigned /b/a.ipa (use --sign)", "parse_signed_bundle_id"), "")

    def test_llvm_dirs(self):
        config = self.tmp / "setup.yaml"
        for text, expected in (
            ("toolchains:\n  llvm:\n    - /a/bin\n    - '/b/bin'\n  swift: /s\n", ["/a/bin", "/b/bin"]),
            ("toolchains:\n  llvm: [/a/bin, '/b/bin']\n", ["/a/bin", "/b/bin"]),
            ("toolchains:\n  llvm: /a/bin\n", ["/a/bin"]),
            ("setup_managers: x\n", []),
        ):
            with self.subTest(text=text):
                config.write_text(text)
                out = self.run_function(f'llvm_dirs "{config}"').stdout.split()
                self.assertEqual(out, expected)


class AuthTest(DriverTest):
    def state(self, members):
        return base64.b64encode(make_tar(members)).decode()

    def identity(self):
        return [
            ("signing", None, "dir"),
            ("signing/ISSUER/identity/cert.pem", b"cert", "file"),
            ("signing/ISSUER/identity/key.pem", b"key", "file"),
            ("signing/ISSUER/identity/state.json", b"{}", "file"),
        ]

    def test_api_key_from_base64_content(self):
        pem = b"-----BEGIN PRIVATE KEY-----\nabc\n-----END PRIVATE KEY-----\n"
        self.run_driver(
            "auth",
            XCROSS_ASC_KEY_ID="ABC123",
            XCROSS_ASC_ISSUER_ID="issuer-uuid",
            XCROSS_ASC_PRIVATE_KEY=base64.b64encode(pem).decode(),
        )
        key = self.tmp / "ci-home/secrets/AuthKey_ABC123.p8"
        self.assertEqual(key.read_bytes(), pem)
        self.assertEqual(stat.S_IMODE(key.stat().st_mode), 0o600)
        # Compare real paths: on macOS the temp dir is /var -> /private/var.
        prefix = "auth --issuer-id issuer-uuid --key-id ABC123 --private-key "
        (call,) = self.calls()
        self.assertTrue(call.startswith(prefix), call)
        self.assertEqual(os.path.realpath(call[len(prefix):]), str(key.resolve()))
        self.assertIn("XCROSS_CI_SIGNED_IN", (self.tmp / "ci-home/env.sh").read_text())

    def test_api_key_from_pem_content(self):
        self.run_driver(
            "auth",
            XCROSS_ASC_KEY_ID="ABC123",
            XCROSS_ASC_ISSUER_ID="issuer",
            XCROSS_ASC_PRIVATE_KEY="-----BEGIN PRIVATE KEY-----\nabc\n-----END PRIVATE KEY-----",
        )
        self.assertEqual(len(self.calls()), 1)

    def test_partial_api_key_fails(self):
        result = self.run_driver("auth", check=False, XCROSS_ASC_KEY_ID="ABC123")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_not_a_p8(self):
        result = self.run_driver(
            "auth",
            check=False,
            XCROSS_ASC_KEY_ID="A",
            XCROSS_ASC_ISSUER_ID="B",
            XCROSS_ASC_PRIVATE_KEY=base64.b64encode(b"garbage").decode(),
        )
        self.assertIn("PKCS#8", result.stderr)

    def test_restores_signing_state_and_session_binding(self):
        members = self.identity() + [
            ("grandslam-session.json", b"{}", "file"),
            ("local.key", b"k" * 32, "file"),
        ]
        self.run_driver("auth", XCROSS_SIGNING_STATE=self.state(members))
        config = self.config_home / "xcross"
        self.assertEqual((config / "signing/ISSUER/identity/cert.pem").read_text(), "cert")
        self.assertEqual((config / "local.key").read_bytes(), b"k" * 32)
        self.assertIn("XCROSS_SESSION_BINDING='key-only'", (self.tmp / "ci-home/env.sh").read_text())
        # A restored identity silences the certificate warning.
        result = self.run_driver("build", XCROSS_SIGN="true", XCROSS_UDID="X")
        self.assertNotIn("development certificate", result.stdout + result.stderr)

    def test_signing_state_from_file(self):
        archive = self.tmp / "state.tar.gz"
        archive.write_bytes(make_tar(self.identity()))
        self.run_driver("auth", XCROSS_SIGNING_STATE=str(archive))
        self.assertTrue((self.config_home / "xcross/signing/ISSUER/identity/key.pem").is_file())
        b64 = self.tmp / "state.b64"
        b64.write_text(base64.encodebytes(make_tar(self.identity())).decode())
        shutil.rmtree(self.config_home)
        self.run_driver("auth", XCROSS_SIGNING_STATE=str(b64))
        self.assertTrue((self.config_home / "xcross/signing/ISSUER/identity/key.pem").is_file())

    def test_rejects_unsafe_signing_state(self):
        bad = {
            "traversal": [("signing/../../evil", b"x", "file")],
            "absolute": [("/tmp/evil", b"x", "file")],
            "unknown": [("config.yaml", b"x", "file")],
            "symlink": [("signing/link", "/etc/passwd", "symlink")],
        }
        for name, members in bad.items():
            with self.subTest(name=name):
                result = self.run_driver("auth", check=False, XCROSS_SIGNING_STATE=self.state(members))
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertFalse((self.config_home / "xcross/config.yaml").exists())
        result = self.run_driver("auth", check=False, XCROSS_SIGNING_STATE="bm90IGEgdGFy")
        self.assertIn(".tar.gz", result.stderr)

    def test_export_round_trip(self):
        self.run_driver("auth", XCROSS_SIGNING_STATE=self.state(self.identity()))
        (self.config_home / "xcross/signing/ISSUER/profiles/com.x").mkdir(parents=True)
        (self.config_home / "xcross/signing/ISSUER/profiles/com.x/profile.mobileprovision").write_text("p")
        distribution = self.config_home / "xcross/signing/ISSUER/distribution"
        (distribution / "identity").mkdir(parents=True)
        (distribution / "identity/cert.pem").write_text("c")
        (distribution / "profiles/app-store/com.x").mkdir(parents=True)
        (distribution / "profiles/app-store/com.x/profile.mobileprovision").write_text("p")
        exported = self.run_driver("export-signing-state").stdout.strip()
        with tarfile.open(fileobj=io.BytesIO(base64.b64decode(exported))) as archive:
            names = sorted(n for n in archive.getnames() if not archive.getmember(n).isdir())
        self.assertEqual(
            names,
            [
                "signing/ISSUER/distribution/identity/cert.pem",
                "signing/ISSUER/identity/cert.pem",
                "signing/ISSUER/identity/key.pem",
                "signing/ISSUER/identity/state.json",
            ],
        )

    def test_cleanup_signs_out_only_after_auth(self):
        self.run_driver("cleanup")
        self.assertEqual(self.calls(), [])
        self.run_driver("cleanup", XCROSS_CI_SIGNED_IN="1")
        self.assertEqual(self.calls(), ["auth clean"])

    def test_failed_sign_in_still_cleans_the_restored_identity(self):
        result = self.run_driver(
            "auth",
            check=False,
            XCROSS_SIGNING_STATE=self.state(self.identity()),
            XCROSS_ASC_KEY_ID="ABC123",
        )
        self.assertNotEqual(result.returncode, 0)
        env_sh = (self.tmp / "ci-home/env.sh").read_text()
        self.assertIn("XCROSS_CI_SIGNED_IN='1'", env_sh)
        self.assertTrue((self.config_home / "xcross/signing").is_dir())
        self.run_driver("cleanup", XCROSS_CI_SIGNED_IN="1")
        self.assertFalse((self.config_home / "xcross/signing").exists())

    def test_without_credentials_nothing_is_flagged(self):
        self.run_driver("auth")
        env_sh = self.tmp / "ci-home/env.sh"
        self.assertFalse(env_sh.exists() and "SIGNED_IN" in env_sh.read_text())


class InstallTest(DriverTest):
    def release(self, tag, asset, tamper=False):
        bundle = self.tmp / "bundle"
        (bundle / "bin").mkdir(parents=True)
        fake = bundle / "bin/xcross"
        fake.write_text("#!/bin/sh\necho 'xcross 1.0.0'\n")
        fake.chmod(0o755)
        download = self.tmp / "releases/download" / tag
        download.mkdir(parents=True)
        archive = download / asset
        with tarfile.open(archive, "w:gz") as tar:
            tar.add(bundle / "bin", arcname="bin")
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        if tamper:
            digest = "0" * 64
        (download / f"{asset}.sha256").write_text(f"{digest} *{asset}\n")
        return (self.tmp / "releases").as_uri()

    def asset(self):
        machine = os.uname().machine
        arch = "arm64" if machine in ("arm64", "aarch64") else "x64"
        return f"xcross-linux-{arch}.tar.gz"

    @unittest.skipUnless(os.uname().sysname == "Linux", "release assets exist for Linux only")
    def test_installs_verified_release(self):
        url = self.release("v1.0.0", self.asset())
        github_path = self.tmp / "github_path"
        self.run_driver(
            "install-xcross",
            XCROSS_VERSION="1.0.0",
            XCROSS_RELEASES_URL=url,
            GITHUB_PATH=str(github_path),
        )
        self.assertTrue(github_path.read_text().strip().endswith("xcross/v1.0.0/bin"))
        self.assertEqual(self.outputs()["xcross-version"], "v1.0.0")

    @unittest.skipUnless(os.uname().sysname == "Linux", "release assets exist for Linux only")
    def test_rejects_checksum_mismatch(self):
        url = self.release("v1.0.0", self.asset(), tamper=True)
        result = self.run_driver("install-xcross", check=False, XCROSS_VERSION="v1.0.0", XCROSS_RELEASES_URL=url)
        self.assertIn("SHA-256 mismatch", result.stderr)

    def test_preinstalled(self):
        self.run_driver("install-xcross", XCROSS_VERSION="preinstalled")
        self.assertEqual(self.outputs()["xcross-version"], "9.9.9")

    def test_major_only_version_stays_in_its_major(self):
        out = self.run_function(
            "resolve_version",
            XCROSS_VERSION="v1",
            XCROSS_API_URL="http://127.0.0.1:9",
            XCROSS_RELEASES_URL="http://127.0.0.1:9",
        )
        self.assertNotEqual(out.returncode, 0)

    def test_bad_version(self):
        result = self.run_driver("install-xcross", check=False, XCROSS_VERSION="main")
        self.assertNotEqual(result.returncode, 0)

    def test_toolchain_skip(self):
        self.run_driver("install-toolchain", XCROSS_TOOLCHAIN="skip")
        self.assertEqual(self.calls(), [])


class SdkTest(DriverTest):
    def test_cache_key_ignores_query_strings(self):
        first = self.run_driver("sdk-cache-key", XCROSS_XCODE_XIP="https://h/Xcode_27.xip?token=1")
        key_one = self.outputs()["sdk-cache-key"]
        self.github_output.write_text("")
        self.run_driver("sdk-cache-key", XCROSS_XCODE_XIP="https://h/Xcode_27.xip?token=2")
        self.assertEqual(self.outputs()["sdk-cache-key"], key_one)
        self.assertNotIn("token", first.stdout)
        self.assertTrue(self.outputs()["sdk-path"].endswith("swift-sdks/xcross-darwin.artifactbundle"))
        self.github_output.write_text("")
        self.run_driver("sdk-cache-key", XCROSS_SDK_CACHE_KEY="custom")
        self.assertEqual(self.outputs()["sdk-cache-key"], "custom")

    def test_installed_sdk_is_reused(self):
        bundle = self.config_home / "xcross/swift-sdks/xcross-darwin.artifactbundle"
        bundle.mkdir(parents=True)
        (bundle / "info.json").write_text("{}")
        (bundle / "swift-sdk.json").write_text("{}")
        self.run_driver("darwin-sdk")
        self.assertEqual(self.outputs()["sdk-installed"], "false")
        self.assertEqual(self.calls(), [])

    def test_stale_cached_sdk_is_rebuilt(self):
        xip = self.tmp / "Xcode_27.0.xip"
        xip.write_bytes(b"xar!rest")
        self.run_driver("darwin-sdk", XCROSS_XCODE_XIP=str(xip))
        stamp = self.config_home / "xcross/swift-sdks/xcross-darwin.artifactbundle/.xcross-ci-key"
        self.assertTrue(stamp.read_text().startswith("xcross-darwin-"))
        # Same inputs: reused.
        self.run_driver("darwin-sdk", XCROSS_XCODE_XIP=str(xip))
        self.assertEqual(len(self.calls()), 1)
        # Restored from a cache made for another toolchain: rebuilt.
        stamp.write_text("xcross-darwin-other\n")
        result = self.run_driver("darwin-sdk", XCROSS_XCODE_XIP=str(xip))
        self.assertIn("reinstalling", result.stdout)
        self.assertEqual(len(self.calls()), 2)
        # Without an Xcode to rebuild from, the stale SDK is still used.
        stamp.write_text("xcross-darwin-other\n")
        self.run_driver("darwin-sdk")
        self.assertEqual(len(self.calls()), 2)

    def test_missing_sdk_without_xip_fails(self):
        result = self.run_driver("darwin-sdk", check=False)
        self.assertIn("xcode-xip", result.stderr)

    def test_installs_from_local_xip(self):
        xip = self.tmp / "Xcode_27.0.xip"
        xip.write_bytes(b"xar!rest")
        self.run_driver("darwin-sdk", XCROSS_XCODE_XIP=str(xip))
        self.assertEqual(self.calls(), [f"sdk install {xip}"])
        self.assertEqual(self.outputs()["sdk-installed"], "true")
        self.assertTrue(xip.exists(), "a local .xip is never deleted")

    def test_rejects_non_xip(self):
        xip = self.tmp / "Xcode.xip"
        xip.write_bytes(b"<html>")
        result = self.run_driver("darwin-sdk", check=False, XCROSS_XCODE_XIP=str(xip))
        self.assertIn("xar header", result.stderr)


if __name__ == "__main__":
    unittest.main()
