// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/swiftpm/response_arguments.dart';

/// Response-file tokenization syntax expected by a native tool on Windows.
@internal
enum ResponseFileQuoting { gnu, windows }

const int _maxCommandLineLength = 32767;
const String _responseCacheDirectoryName = '.xcross-response';
const int _digestPrefixLength = 24;
const List<String> _executableExtensions = ['.exe', '.cmd', '.bat', '.com'];
const Set<String> _gnuLinkerAndCompilerTools = {
  'ld64.lld',
  'ld64',
  'ld.lld',
  'wasm-ld',
  'gcc',
  'g++',
};
const Map<String, ResponseFileQuoting> _rspQuotingFlags = {
  '--rsp-quoting=posix': ResponseFileQuoting.gnu,
  '--rsp-quoting=windows': ResponseFileQuoting.windows,
};
const Map<String, ResponseFileQuoting> _rspQuotingValues = {
  'posix': ResponseFileQuoting.gnu,
  'windows': ResponseFileQuoting.windows,
};

/// Windows [CommandLineSpiller] that moves long tool invocations into
/// content-addressed `@file` response files under `<scratch>/.xcross-response/`.
@internal
final class WindowsCommandLineSpiller implements CommandLineSpiller {
  WindowsCommandLineSpiller(
    WindowsHostInterface host, {
    int threshold = defaultThreshold,
  }) : this.forFileSystem(
         fileSystem: host.fileSystem,
         paths: host.paths.context,
         threshold: threshold,
       );

  const WindowsCommandLineSpiller.forFileSystem({
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    this.threshold = defaultThreshold,
  }) : assert(threshold >= 0, 'threshold must be non-negative'),
       _fileSystem = fileSystem,
       _paths = paths;

  /// Default UTF-16 command-line length threshold, leaving headroom below the
  /// 32,767-unit Win32 `CreateProcessW` limit for the executable and driver
  /// sub-invocations.
  static const int defaultThreshold = 28000;

  final HostFileSystemInterface _fileSystem;
  final p.Context _paths;

  /// Command lines at or above this UTF-16 length spill into a response file.
  final int threshold;

  /// Estimates the UTF-16 command-line length of [arguments] when quoted for
  /// Windows `CreateProcessW`, including the terminating NUL unit.
  static int estimateCommandLineLength(List<String> arguments) {
    if (arguments.isEmpty) return 0;
    // (N - 1) separating spaces plus 1 trailing NUL equals arguments.length.
    var total = arguments.length;
    for (final argument in arguments) {
      total += SwiftPmResponseArguments.quoteWindowsArgument(argument).length;
    }
    return total;
  }

  @override
  Future<List<String>> spillIfNeeded(
    List<String> arguments, {
    required String scratchDirectory,
    required String toolName,
  }) async {
    if (arguments.isEmpty || estimateCommandLineLength(arguments) < threshold) {
      return arguments;
    }

    final toolKey = _toolKey(toolName);
    final partition = _partitionArguments(toolKey, arguments);
    if (partition.spilled.isEmpty) {
      return arguments;
    }

    final quote = switch (partition.quoting) {
      ResponseFileQuoting.gnu => SwiftPmResponseArguments.quoteGnuArgument,
      ResponseFileQuoting.windows =>
        SwiftPmResponseArguments.quoteWindowsArgument,
    };
    final content = partition.spilled.map(quote).join('\n');
    final digest = sha256.convert(utf8.encode(content)).toString();
    final safeTool = _sanitizeToolName(toolName);
    final fileName =
        '$safeTool-${digest.substring(0, _digestPrefixLength)}.rsp';
    final rawPath = _paths.join(
      scratchDirectory,
      _responseCacheDirectoryName,
      fileName,
    );
    final rspPath = _paths.normalize(
      _paths.isAbsolute(rawPath) ? rawPath : _paths.absolute(rawPath),
    );
    final result = [...partition.kept, '@$rspPath'];
    if (estimateCommandLineLength(result) >= _maxCommandLineLength) {
      throw XcrossError(
        'Response-file path for $safeTool exceeds Windows command-line limit: '
        '$rspPath',
      );
    }

    final file = _fileSystem.file(rspPath);
    await file.parent.create(recursive: true);
    final isCached = file.existsSync() && await file.readAsString() == content;
    if (!isCached) {
      await file.writeAsString(content);
    }
    return result;
  }

  static String _toolKey(String toolName) {
    final base = p.windows.basename(toolName.trim()).toLowerCase();
    for (final extension in _executableExtensions) {
      if (base.endsWith(extension)) {
        return base.substring(0, base.length - extension.length);
      }
    }
    return base;
  }

  static String _sanitizeToolName(String toolName) {
    final base = p.windows
        .basename(toolName.trim())
        .replaceAll(RegExp('[^A-Za-z0-9._+-]'), '_');
    if (base.isEmpty || base == '.' || base == '..') return 'tool';
    return base;
  }

  static bool _isGnuTool(String toolKey) {
    if (toolKey == 'clang-cl' || toolKey.startsWith('clang-cl-')) {
      return false;
    }
    if (toolKey == 'clang' ||
        toolKey == 'clang++' ||
        toolKey.startsWith('clang-') ||
        toolKey.startsWith('clang++-') ||
        toolKey.endsWith('-clang') ||
        toolKey.endsWith('-clang++')) {
      return true;
    }
    return _gnuLinkerAndCompilerTools.contains(toolKey);
  }

  static ({
    List<String> kept,
    List<String> spilled,
    ResponseFileQuoting quoting,
  })
  _partitionArguments(String toolKey, List<String> arguments) {
    final kept = <String>[];
    final spilled = <String>[];
    ResponseFileQuoting? explicitQuoting;
    var driverModeCl = false;

    for (var i = 0; i < arguments.length; i++) {
      final arg = arguments[i];
      if (_rspQuotingFlags[arg] case final mode?) {
        kept.add(arg);
        explicitQuoting = mode;
        continue;
      }
      if (arg == '--rsp-quoting' && i + 1 < arguments.length) {
        final next = arguments[i + 1];
        if (_rspQuotingValues[next] case final mode?) {
          kept.add(arg);
          kept.add(next);
          explicitQuoting = mode;
          i++;
          continue;
        }
      }
      if (arg == '--driver-mode=cl') {
        kept.add(arg);
        driverModeCl = true;
        continue;
      }
      spilled.add(arg);
    }

    final quoting =
        explicitQuoting ??
        (driverModeCl
            ? ResponseFileQuoting.windows
            : _isGnuTool(toolKey)
            ? ResponseFileQuoting.gnu
            : ResponseFileQuoting.windows);

    return (kept: kept, spilled: spilled, quoting: quoting);
  }
}
