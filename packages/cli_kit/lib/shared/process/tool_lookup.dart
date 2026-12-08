// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process_models.dart';

abstract interface class ProcessToolLookupInterface<
  T extends PlatformHostInterface
> {
  T get host;
  ProcessConfiguration? get configuration;
  Map<String, String> get effectiveEnvironment;
  String resolveExecutable(String executable);
  String hostExecutableName(String name, {String extension = '.exe'});
  String? environmentValue(Map<String, String> environment, String name);
  String? resolvedExecutableName(String path);
  Future<String?> which(
    String name, {
    Map<String, String>? environment,
    bool Function(String)? accept,
    Iterable<String> extraDirectories = const [],
    bool useConfiguration = true,
  });
  Future<List<String>> whichAll(
    String name, {
    Map<String, String>? environment,
    bool Function(String)? accept,
    Iterable<String> extraDirectories = const [],
    bool useConfiguration = true,
  });
  Future<String> locateTool(
    String name, {
    Iterable<String> extraDirectories = const [],
  });
}

final class ProcessToolLookup<T extends PlatformHostInterface>
    implements ProcessToolLookupInterface<T> {
  ProcessToolLookup(this.host, {this.configuration})
    : _configuredTools = _normalizeTools(
        host.paths,
        configuration?.normalizedTools ?? const {},
      );

  final Map<String, String> _configuredTools;

  static Map<String, String> _normalizeTools(
    HostPathsInterface paths,
    Map<String, String> tools,
  ) {
    final normalized = <String, String>{};
    for (final entry in tools.entries) {
      final key = paths.toolNameKey(entry.key);
      if (normalized.containsKey(key)) {
        throw ArgumentError('Conflicting configured tool aliases: $key');
      }
      normalized[key] = entry.value;
    }
    return Map.unmodifiable(normalized);
  }

  @override
  final T host;
  @override
  final ProcessConfiguration? configuration;
  @override
  Map<String, String> get effectiveEnvironment =>
      configuration?.effectiveChildEnvironment ?? host.environment.values;
  @override
  String resolveExecutable(String executable) {
    final configured = configuration;
    if (configured == null || host.paths.context.isAbsolute(executable)) {
      return executable;
    }
    final override = _configuredTools[host.paths.toolNameKey(executable)];
    return override ?? _toolchainOverride(executable, configured) ?? executable;
  }

  @override
  String hostExecutableName(String name, {String extension = '.exe'}) =>
      host.paths.executableName(name, extension: extension);

  @override
  String? resolvedExecutableName(String path) => _resolvedName(path);

  @override
  Future<String?> which(
    String name, {
    Map<String, String>? environment,
    bool Function(String path)? accept,
    Iterable<String> extraDirectories = const [],
    bool useConfiguration = true,
  }) async => (await whichAll(
    name,
    environment: environment,
    accept: accept,
    extraDirectories: extraDirectories,
    useConfiguration: useConfiguration,
  )).firstOrNull;

  @override
  Future<List<String>> whichAll(
    String name, {
    Map<String, String>? environment,
    bool Function(String path)? accept,
    Iterable<String> extraDirectories = const [],
    bool useConfiguration = true,
  }) async {
    final configured = useConfiguration ? configuration : null;
    final env = configured == null
        ? environment ?? effectiveEnvironment
        : host.environment.overlay(
            effectiveEnvironment,
            environment ?? const {},
          );
    final names = host.environment.executableCandidates(name, env);
    final override = _configuredToolOverride(
      configured == null ? null : _configuredTools,
      names,
    );
    if (override != null && (accept == null || accept(override))) {
      return [override];
    }
    final toolchain = configured == null
        ? null
        : _toolchainOverride(name, configured, accept: accept);

    final found = <String>[?toolchain];
    final seen = <String>{};
    final searchPath = environmentValue(env, 'PATH') ?? '';
    final directories = [
      ...host.environment.splitPathList(searchPath),
      ...extraDirectories,
    ];
    if (toolchain != null) {
      seen.add(host.paths.pathKey(toolchain));
    }
    final swiftTool = _toolchainExecutable(name)?.toolchain == 'swift';
    for (final dir in directories) {
      if (dir.isEmpty) continue;
      for (final candidateName in names) {
        final candidate = host.paths.context.join(dir, candidateName);
        final absoluteCandidate = host.paths.context.normalize(
          host.paths.context.absolute(candidate),
        );
        final candidateKey = host.paths.pathKey(absoluteCandidate);
        if (!seen.add(candidateKey)) {
          continue;
        }

        final resolved = swiftTool && _isSwiftProxy(candidate)
            ? await _swiftToolchainTool(
                    _driverBeside(candidate) ?? candidate,
                    candidateName,
                    env,
                  ) ??
                  candidate
            : candidate;
        if (resolved != candidate && !seen.add(host.paths.pathKey(resolved))) {
          continue;
        }
        if (_isAcceptedTool(resolved, accept)) {
          found.add(resolved);
        }
      }
    }
    if (found.isEmpty && swiftTool && host.paths.toolNameKey(name) != 'swift') {
      final swifts = <String>[];
      for (final dir in directories) {
        if (dir.isEmpty) continue;
        for (final swiftName in host.environment.executableCandidates(
          'swift',
          env,
        )) {
          final swift = host.paths.context.join(dir, swiftName);
          if (host.fileSystem.file(swift).existsSync()) swifts.add(swift);
        }
      }
      for (final swift in swifts) {
        for (final candidateName in names) {
          final tool = await _swiftToolchainTool(swift, candidateName, env);
          if (tool != null && _isAcceptedTool(tool, accept)) {
            return [tool];
          }
        }
      }
    }
    return found;
  }

  final Map<String, Future<String?>> _swiftToolchains = {};

  Future<String?> _swiftToolchainTool(
    String swift,
    String name,
    Map<String, String> environment,
  ) async {
    final toolchain = await (_swiftToolchains[host.paths.pathKey(swift)] ??=
        _swiftToolchainLocation(swift, environment));
    if (toolchain == null) return null;
    final tool = host.paths.context.join(toolchain, 'usr', 'bin', name);
    return host.fileSystem.file(tool).existsSync() ? tool : null;
  }

  Future<String?> _swiftToolchainLocation(
    String swift,
    Map<String, String> environment,
  ) async {
    try {
      final process = await host.processes.start(
        swift,
        const ['-print-target-info'],
        environment: environment,
        includeParentEnvironment: false,
      );
      unawaited(process.stdin.close().catchError((Object _) {}));
      final output = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final errors = process.stderr.drain<void>();
      final int code;
      try {
        code = await process.exitCode.timeout(_swiftDriverTimeout);
      } on TimeoutException {
        process.kill();
        return null;
      }
      await errors;
      if (code != 0) return null;
      final text = await output;
      final start = text.indexOf('{');
      if (start < 0) return null;
      final Object? info = jsonDecode(text.substring(start));
      if (info case {'paths': {'runtimeResourcePath': final String resource}}) {
        final paths = host.paths.context;
        if (!paths.isAbsolute(resource)) return null;
        final toolchain = paths.dirname(
          paths.dirname(paths.dirname(paths.normalize(resource))),
        );
        return host.fileSystem.directory(toolchain).existsSync()
            ? toolchain
            : null;
      }
      return null;
    } on Object {
      return null;
    }
  }

  static const _swiftDriverTimeout = Duration(seconds: 30);

  String? _resolvedName(String path) {
    try {
      final target = host.fileSystem.file(path).resolveSymbolicLinksSync();
      return host.paths.toolNameKey(host.paths.context.basename(target));
    } on FileSystemException {
      return null;
    }
  }

  bool _isSwiftProxy(String path) {
    final resolved = _resolvedName(path);
    return resolved != null &&
        !_swiftExecutables.contains(resolved) &&
        resolved != 'swift-driver';
  }

  String? _driverBeside(String path) {
    final swift = host.paths.context.join(
      host.paths.context.dirname(path),
      hostExecutableName('swift'),
    );
    return host.fileSystem.file(swift).existsSync() ? swift : null;
  }

  static const _swiftExecutables = {
    'swift',
    'swiftc',
    'swift-package',
    'swift-build',
    'swift-frontend',
  };
  static const _llvmExecutables = {'clang', 'clang++', 'ld64.lld', 'dsymutil'};

  String? _toolchainOverride(
    String name,
    ProcessConfiguration configuration, {
    bool Function(String path)? accept,
  }) {
    final executable = _toolchainExecutable(name);
    if (executable == null) return null;

    final directories =
        configuration.toolchainDirectories[executable.toolchain];
    if (directories == null) return null;

    final candidates = host.environment.executableCandidates(
      executable.basename,
      configuration.effectiveChildEnvironment,
    );
    return _firstAcceptedTool(directories, candidates, accept);
  }

  ({String toolchain, String basename})? _toolchainExecutable(String name) {
    final normalized = host.paths.toolNameKey(name);
    if (_swiftExecutables.contains(normalized)) {
      return (toolchain: 'swift', basename: normalized);
    }
    if (normalized == 'cc') {
      return (toolchain: 'llvm', basename: 'clang');
    }
    final isLlvmTool =
        _llvmExecutables.contains(normalized) || normalized.startsWith('llvm-');
    if (isLlvmTool) {
      return (toolchain: 'llvm', basename: normalized);
    }
    return null;
  }

  String? _firstAcceptedTool(
    Iterable<String> directories,
    Iterable<String> candidates,
    bool Function(String path)? accept,
  ) {
    for (final directory in directories) {
      for (final candidate in candidates) {
        final path = host.paths.context.join(directory, candidate);
        if (_isAcceptedTool(path, accept)) {
          return path;
        }
      }
    }
    return null;
  }

  bool _isAcceptedTool(String path, bool Function(String path)? accept) =>
      (host.fileSystem.file(path).existsSync() || _isWindowsAppAlias(path)) &&
      (accept == null || accept(path));

  // studio: 009 — Windows app execution aliases (winget.exe and friends in
  // %LOCALAPPDATA%\Microsoft\WindowsApps) are reparse points that Dart sees
  // as links it cannot follow, so File.existsSync() is false and the tool
  // looked missing ("winget is not installed on this host" from
  // `xcross setup`). Only links directly in a `WindowsApps` folder count, so
  // dangling links elsewhere still fail. The python/python3 aliases are
  // skipped: without a Store Python they are redirect stubs that open the
  // Microsoft Store.
  bool _isWindowsAppAlias(String path) {
    final context = host.paths.context;
    final parts = context.split(context.dirname(path));
    if (parts.isEmpty || parts.last.toLowerCase() != 'windowsapps') {
      return false;
    }
    final name = context.basenameWithoutExtension(path).toLowerCase();
    if (name == 'python' || name == 'python3') return false;
    return host.fileSystem.link(path).existsSync();
  }

  String? _configuredToolOverride(
    Map<String, String>? tools,
    Iterable<String> candidateNames,
  ) {
    if (tools == null) return null;
    for (final candidate in candidateNames) {
      final override = tools[host.paths.toolNameKey(candidate)];
      if (override != null) return override;
    }
    return null;
  }

  @override
  String? environmentValue(Map<String, String> env, String name) =>
      host.environment.lookup(env, name);

  @override
  Future<String> locateTool(
    String name, {
    Iterable<String> extraDirectories = const [],
  }) async {
    final found = await which(name, extraDirectories: extraDirectories);
    if (found != null) return found;
    final fallback = await host.processes.findOnShellPath(
      name,
      environment: effectiveEnvironment,
      includeParentEnvironment: false,
    );
    if (fallback != null) return fallback;
    throw CliError("Could not find '$name' in PATH.");
  }
}
