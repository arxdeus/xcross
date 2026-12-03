// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/runtime/version.dart';

/// Where an installed xcross keeps its executable and its native libraries.
///
/// Both installers produce the same shape — `<prefix>/bin/xcross` next to
/// `<prefix>/lib/*` — even though `install.sh` splits it across
/// `/usr/local/bin` and `/usr/local/lib` while `install.ps1` keeps one
/// self-contained directory. The binary itself resolves its libraries as
/// `../lib`, so that relationship is the only rule needed here.
@internal
@immutable
final class InstallLayout {
  const InstallLayout({
    required this.binaryPath,
    required this.host,
    required this.binDir,
    required this.libDir,
  });

  /// Resolves the layout of the currently running executable.
  factory InstallLayout.resolve(
    String executable, {
    required PlatformHostInterface host,
  }) => InstallLayout.forExecutable(executable, host: host);

  /// Resolves the layout for [executable].
  ///
  /// Throws [XcrossError] when the executable is the Dart VM (a `dart run`
  /// checkout) or when the sibling `lib/` directory is missing, because a
  /// layout we do not recognise must not be half-overwritten.
  factory InstallLayout.forExecutable(
    String executable, {
    required PlatformHostInterface host,
  }) {
    final paths = host.paths.context;
    final resolved = _resolveSymlinks(executable, host);
    final name = paths.basenameWithoutExtension(resolved).toLowerCase();
    if (name == 'dart' || name == 'dartaotruntime') {
      throw XcrossError(
        'this xcross was built from a source checkout '
        '(${XcrossVersion.current}); update only works on a binary installed '
        'by install.sh or install.ps1.',
      );
    }

    final binDir = paths.dirname(resolved);
    final libDir = paths.join(paths.dirname(binDir), 'lib');
    // Merely existing is not enough: `dart compile exe -o packages/xcross/bin/`
    // in a source checkout also produces a sibling `lib/`, and that one holds
    // the package's Dart sources.
    if (!_isPayloadDirectory(libDir, host)) {
      throw XcrossError(
        'unrecognised xcross installation: expected a bundled payload directory '
        'at $libDir (next to $binDir).\n'
        'Reinstall with install.sh or install.ps1, then retry.',
      );
    }

    return InstallLayout(
      host: host,
      binaryPath: resolved,
      binDir: binDir,
      libDir: libDir,
    );
  }

  /// Absolute path of the installed executable, with symlinks resolved.
  final String binaryPath;
  final PlatformHostInterface host;

  /// Directory holding [binaryPath].
  final String binDir;

  /// Sibling directory holding the bundled payload: native libraries and
  /// OpenAppleMacrosServer.
  final String libDir;

  // studio: 050 — sibling directory of helper programs: the simulator payload
  // `libexec/sim` (P7-S-1). Optional; a bundle without it has no simulator.
  String get libexecDir =>
      host.paths.context.join(host.paths.context.dirname(binDir), 'libexec');
  static bool _isPayloadDirectory(String libDir, PlatformHostInterface host) {
    try {
      final files = host.fileSystem
          .directory(libDir)
          .listSync()
          .whereType<File>()
          .toList();
      return files.isEmpty || files.any(_isPayloadFile);
    } on FileSystemException {
      return false;
    }
  }

  /// Whether at least one bundled payload file (a native library or
  /// OpenAppleMacrosServer) remains installed.
  ///
  /// An empty library directory is still a recognised installation so
  /// `xcross update` can repair it by downloading the release again.
  bool get hasNativeLibraries {
    try {
      return host.fileSystem
          .directory(libDir)
          .listSync()
          .whereType<File>()
          .any(_isPayloadFile);
    } on FileSystemException {
      return false;
    }
  }

  static bool _isPayloadFile(File file) =>
      _payloadFile.hasMatch(p.basename(file.path));

  static final _payloadFile = RegExp(
    r'(?:\.(?:so|dll|dylib)(?:\.[0-9.]+)?|^OpenAppleMacrosServer(?:\.exe)?)$',
  );

  /// A symlinked `xcross` on PATH must update the real file, not the link.
  static String _resolveSymlinks(
    String executable,
    PlatformHostInterface host,
  ) {
    try {
      return host.fileSystem.file(executable).resolveSymbolicLinksSync();
    } on FileSystemException {
      return host.paths.context.absolute(executable);
    }
  }

  /// Whether both target directories can be written without elevation.
  bool get isWritable =>
      _isWritable(binDir) &&
      _isWritable(libDir) &&
      // studio: 050 — and libexec/, when this installation has one.
      (!host.fileSystem.directory(libexecDir).existsSync() ||
          _isWritable(libexecDir));

  bool _isWritable(String directory) {
    final probe = host.fileSystem.file(
      host.paths.context.join(directory, '.xcross-write-probe-$pid'),
    );
    try {
      probe.writeAsStringSync('');
      probe.deleteSync();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  @override
  String toString() => 'InstallLayout(bin: $binDir, lib: $libDir)';
}
