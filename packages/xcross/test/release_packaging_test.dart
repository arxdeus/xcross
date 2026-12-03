// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

final String _repoRoot = Directory.fromUri(
  Isolate.resolvePackageUriSync(Uri.parse('package:xcross/'))!,
).parent.parent.parent.path;

void main() {
  test('installer installs xcross plus its required license notice', () {
    final installer = File('$_repoRoot/install.sh').readAsStringSync();

    for (final expected in [
      'xcross-linux-x64.tar.gz',
      'xcross-linux-arm64.tar.gz',
      r'staging_dir="$(mktemp -d)"',
      r'''trap 'rm -rf "$staging_dir"' EXIT HUP INT TERM''',
      r'download "$base_url/$archive_name" "$staging_dir/$archive_name"',
      r'tar -C "$staging_dir" -xzf "$staging_dir/$archive_name"',
      r'install -m 0755 "$staging_dir/bin/$BINARY_NAME" "$installed_binary"',
      r'install -m 0755 "$staging_dir/bin/xcrun" "$INSTALL_DIR/xcrun"',
      r'"$LICENSE_DIR/$(basename "$notice")"',
      r'"$installed_binary" --help',
      '--local',
      r'(cd "$script_dir" && dart pub get)',
      'tool/build_xcross.dart',
      r'cp -a "$bundle_dir/bin/." "$staging_dir/bin/"',
      r'cp -a "$bundle_dir/lib/." "$staging_dir/lib/"',
    ]) {
      expect(installer, contains(expected));
    }
    for (final removed in [
      'zsign',
      'ZSIGN',
      'XCROSS_ZSIGN_PATH',
      'ADI_LICENSE',
      'provision-dart',
    ]) {
      expect(installer, isNot(contains(removed)));
    }
  });

  test('Windows installer installs release zip under LOCALAPPDATA', () {
    final installer = File('$_repoRoot/install.ps1').readAsStringSync();

    for (final expected in [
      'xcross-windows-x64.zip',
      'xcross-windows-arm64.zip',
      'PROCESSOR_ARCHITEW6432',
      'OSArchitecture',
      r"$archSources -contains 'ARM64'",
      r'$Asset = $Assets[$arch]',
      'LOCALAPPDATA',
      r'bin\xcross.exe',
      r'bin\xcrun.exe',
      '--help',
      r"Join-Path $env:LOCALAPPDATA 'xcross'",
      'SetEnvironmentVariable',
    ]) {
      expect(installer, contains(expected));
    }
    for (final removed in ['zsign.exe', 'XCROSS_ZSIGN_PATH']) {
      expect(installer, isNot(contains(removed)));
    }
    expect(installer, isNot(contains("-ne 'AMD64'")));
    expect(installer, isNot(contains('x64-only')));
  });

  // studio: 050 — the simulator inside the engine bundle (P7-S-1).
  test(r'P7-S-1 T-M2-215 Windows installer replaces libexec\sim as a payload '
      'folder and checks it against its manifest first', () {
    final installer = File('$_repoRoot/install.ps1').readAsStringSync();
    expect(
      installer,
      contains(
        r"$PayloadDirs = @('bin', 'lib', 'libexec', 'THIRD_PARTY_LICENSES')",
      ),
    );
    for (final expected in [
      r"$SimManifest = 'libexec\sim\sim-manifest.json'",
      r"'libexec\sim\sim-window2.exe'",
      r"'libexec\sim\engine\build\engrun.exe'",
      'Get-FileHash -Algorithm SHA256',
      'does not match',
      'archive has an unexpected simulator file',
      'the simulator is in use',
      // A simulator still running from the parked folder (Windows allows
      // the rename) must not make the install fail after bin\ and lib\ went.
      r'Remove-Item -Recurse -Force -LiteralPath $parkedLibexec -ErrorAction SilentlyContinue',
    ]) {
      expect(installer, contains(expected));
    }
    // The manifest check comes before anything installed is removed, and a
    // running simulator is found before bin\ and lib\ go.
    final check = installer.indexOf('archive has an unexpected simulator file');
    final inUse = installer.indexOf('the simulator is in use');
    final wipe = installer.indexOf(r'foreach ($dir in $PayloadDirs)');
    expect(check, lessThan(inUse));
    expect(inUse, lessThan(wipe));
  });

  test('release workflow builds, attests and publishes every archive', () {
    final workflow = File(
      '$_repoRoot/.github/workflows/release.yml',
    ).readAsStringSync();

    for (final expected in [
      'runner: windows-2022',
      'asset: xcross-windows-x64',
      'cli-dir: windows_x64',
      'runner: windows-11-arm',
      'asset: xcross-windows-arm64',
      'cli-dir: windows_arm64',
      r'architecture: ${{ matrix.architecture }}',
      r'MSVC_ARCHITECTURE: ${{ matrix.architecture }}',
      'Microsoft.VisualStudio.Component.VC.Tools.ARM64',
    ]) {
      expect(workflow, contains(expected));
    }
    for (final asset in [
      'xcross-linux-x64.tar.gz',
      'xcross-linux-arm64.tar.gz',
      'xcross-windows-x64.zip',
      'xcross-windows-arm64.zip',
    ]) {
      expect(
        RegExp(RegExp.escape(asset)).allMatches(workflow).length,
        greaterThanOrEqualTo(3),
        reason: '$asset must be attested, checksummed and uploaded',
      );
      expect(workflow, contains('dist/$asset'));
    }
    expect(workflow, isNot(contains('build/cli/windows_x64/bundle')));
  });
}
