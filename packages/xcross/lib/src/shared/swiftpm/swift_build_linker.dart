// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/response_arguments.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_dependency_info.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_destination.dart';

const _magic = '!<arch>\n';

/// Libraries built only so their link command can be read from the manifest.
final _linkPlan = RegExp(
  r'^lib(?:AppPackageDependencies\d*|FlutterPluginsGenerated)LinkPlan\.dylib$',
);

@internal
Future<int> runSwiftBuildLinker({
  required ProcessRunner<PlatformHostInterface> runner,
  required List<String> arguments,
  required Map<String, String> tools,
  required Future<int> Function(String, List<String>) run,
}) async {
  if (arguments.length == 1 && arguments.single == '-V') {
    runner.log.output.stdout('Apple Inc. version xcross-libtool-1.0');
    return 0;
  }
  if (arguments.length == 1 && arguments.single == '--version') {
    final code = await run(tools['ar']!, ['--version']);
    return code;
  }
  final fs = runner.host.fileSystem;
  File ioFile(String path) => fs.file(runner.host.paths.ioPath(path));
  const quote = SwiftPmResponseArguments.quoteGnuArgument;
  final args = [...arguments];
  final usesSwiftDriver =
      args.contains('-emit-library') || args.contains('-emit-executable');
  final isRelocatable = args.contains('-r');
  final hasFileList = args.contains('-filelist');
  final isStaticArchive = args.contains('-static') && hasFileList;
  final buildsArchive = !usesSwiftDriver && (isRelocatable || isStaticArchive);
  final output = _value(args, '-o');
  final dependency = _value(args, '-dependency_info');
  final inputs = <String>[];
  final forceLoadInputs = <String>{};
  Directory? scratch;
  Future<File> temporary(String name) async {
    final parent = fs.file(output ?? 'a.out').parent;
    final dir = scratch ??= await parent.createTemp('.xcross-link-');
    return fs.file(p.join(dir.path, name));
  }

  try {
    for (var i = 0; i < args.length; i++) {
      final response =
          args[i].startsWith('@') && args[i].endsWith('LinkFileList');
      if (!response) {
        if (args[i] != '-filelist') continue;
        i++;
        if (i < args.length && args[i] == '-Xlinker') i++;
        if (i >= args.length) return 1;
      }
      final path = response ? args[i].substring(1) : args[i];
      // Response files use shell quoting. File lists use one literal path per line.
      final file = ioFile(path);
      final lines = response
          ? _responseWord
                .allMatches(await file.readAsString())
                .map((m) => m[0]!)
          : await file.readAsLines();
      final remaining = <String>[];
      var changed = false;
      for (final line in lines.where((line) => line.isNotEmpty)) {
        final input = response ? _unquote(line) : line;
        inputs.add(input);
        final needsForceLoad =
            !buildsArchive &&
            input.endsWith('.o') &&
            await _isArchive(ioFile(input));
        if (needsForceLoad) {
          forceLoadInputs.add(input);
          changed = true;
        } else {
          remaining.add(line);
        }
      }
      if (changed) {
        final filtered = await temporary('$i.LinkFileList');
        await filtered.writeAsString(remaining.map((line) => '$line\n').join());
        args[i] = '${response ? '@' : ''}${filtered.path}';
      }
    }
    if (buildsArchive) {
      if (output == null || !hasFileList) return 1;
      final accessor = isRelocatable
          ? _missingBundleAccessor(args, inputs, ioFile)
          : null;
      File? accessorObject;
      if (accessor != null) {
        accessorObject = await temporary('resource_bundle_accessor.o');
        final code = await run(tools['clang']!, [
          '-target',
          accessor.target,
          '-isysroot',
          accessor.sdk,
          '-fobjc-arc',
          '-fno-modules',
          '-c',
          accessor.source,
          '-o',
          accessorObject.path,
        ]);
        if (code != 0) return code;
      }
      final list = await temporary('members.rsp');
      await list.writeAsString(
        [...inputs, ?accessorObject?.path].map(quote).join('\n'),
      );
      final fresh = await temporary('product.a');
      final code = await run(tools['ar']!, [
        'qcsL',
        '--format=darwin',
        '--rsp-quoting=posix',
        fresh.path,
        '@${list.path}',
      ]);
      if (code != 0) return code;
      await fresh.rename(ioFile(output).path);
      if (dependency != null) {
        await ioFile(dependency).writeAsBytes(
          swiftBuildDependencyInfo(
            inputs: [...inputs, ?accessor?.source],
            output: output,
          ),
        );
      }
      return 0;
    }
    // swiftc needs an input even when every archive is passed via -force_load.
    final needsPlaceholder =
        usesSwiftDriver &&
        forceLoadInputs.isNotEmpty &&
        inputs.every(forceLoadInputs.contains);
    if (needsPlaceholder) {
      final empty = await temporary('empty.o');
      await empty.writeAsString(_magic);
      args.add(empty.path);
    }
    _configureLinkerPath(
      args,
      tools['linker'],
      usesSwiftDriver: usesSwiftDriver,
    );
    // Swift Build chooses whether to strip each product. Match ld64's
    // duplicate checks only for stripped links using our LLD.
    bool hasLinkerFlag(String flag) => args.any(
      (arg) =>
          arg == flag ||
          (arg.startsWith('-Wl,') && arg.split(',').contains(flag)),
    );
    const stripDuplicates = '--dead-strip-duplicates';
    final flags = [
      if (usesSwiftDriver && !args.contains('-arch')) ...['-arch', 'arm64'],
      if (args.any((arg) => _selectsLinker(arg, tools['linker']!)) &&
          hasLinkerFlag('-dead_strip') &&
          !hasLinkerFlag(stripDuplicates))
        stripDuplicates,
      // A dylib exports every symbol, so dead stripping would keep duplicates
      // that the app's own link drops.
      if (output != null && _linkPlan.hasMatch(p.windows.basename(output)))
        '-no_exported_symbols',
      // Cross-host clang can emit only the legacy -iphoneos_version_min.
      if (!args.contains('-platform_version')) ...[
        '-platform_version',
        tools['platform']!,
        tools['minimum']!,
        tools['sdkVersion']!,
      ],
      // The host clang lacks Darwin builtins used by @available checks.
      if (tools['compilerRt'] case final runtime? when !args.contains(runtime))
        runtime,
      for (final input in forceLoadInputs) ...['-force_load', input],
    ];
    for (final flag in flags) {
      args.addAll(['-Xlinker', flag]);
    }
    return await run(tools[usesSwiftDriver ? 'swiftc' : 'clang']!, args);
  } finally {
    await scratch?.delete(recursive: true);
  }
}

// On Windows Swift Build spells the configured path with forward slashes.
bool _selectsLinker(String argument, String linker) =>
    argument.replaceAll(r'\', '/') == '--ld-path=$linker'.replaceAll(r'\', '/');

// Swift Build can select this driver wrapper as clang's linker too. Replace
// only our own wrapper, leaving an explicitly chosen linker untouched.
void _configureLinkerPath(
  List<String> args,
  String? linker, {
  required bool usesSwiftDriver,
}) {
  const prefix = '--ld-path=';
  var hasLinkerPath = false;
  for (var i = 0; i < args.length; i++) {
    if (!args[i].startsWith(prefix)) continue;
    hasLinkerPath = true;
    final name = p.windows.basename(args[i].substring(prefix.length));
    final isWrapper =
        name == swiftBuildLinkerName || name == '$swiftBuildLinkerName.exe';
    if (isWrapper) args[i] = '$prefix${linker!}';
  }
  if (!hasLinkerPath) {
    args.addAll([if (usesSwiftDriver) '-Xclang-linker', '$prefix${linker!}']);
  }
}

// Some Swift Build toolchains classify the generated .m as generic source.
// Use the original implementation only for the target whose file list omits it.
({String source, String target, String sdk})? _missingBundleAccessor(
  List<String> args,
  List<String> inputs,
  File Function(String) file,
) {
  final list = _value(args, '-filelist');
  final target = _value(args, '-target');
  final sdk = _value(args, '-isysroot');
  if (list == null ||
      target == null ||
      sdk == null ||
      !list.endsWith('.LinkFileList')) {
    return null;
  }
  final objects = p.dirname(p.dirname(list));
  if (p.basename(objects) != 'Objects-normal') return null;
  final hasAccessor = inputs.any(
    (path) => p.basename(path) == 'resource_bundle_accessor.o',
  );
  if (hasAccessor) return null;
  final base = p.join(
    p.dirname(objects),
    'DerivedSources',
    'resource_bundle_accessor',
  );
  if (!file('$base.m').existsSync() || !file('$base.h').existsSync()) {
    return null;
  }
  return (source: '$base.m', target: target, sdk: sdk);
}

String? _value(List<String> args, String key) {
  var i = args.indexOf(key) + 1;
  if (i == 0 || i >= args.length) return null;
  if (args[i] == '-Xlinker') i++;
  return i < args.length ? args[i] : null;
}

final _responseWord = RegExp(
  r'''(?:"(?:\\.|[^"\\])*"|'[^']*'|\\.|[^\s"'\\])+''',
);

String _unquote(String line) {
  if (line.length >= 2 && line.startsWith("'") && line.endsWith("'")) {
    return line.substring(1, line.length - 1);
  }
  if (line.length >= 2 && line.startsWith('"') && line.endsWith('"')) {
    return line.substring(1, line.length - 1).replaceAll(r'\"', '"');
  }
  return line.replaceAll(r'\ ', ' ');
}

Future<bool> _isArchive(File file) async {
  final handle = await file.open();
  try {
    return String.fromCharCodes(await handle.read(_magic.length)) == _magic;
  } finally {
    await handle.close();
  }
}
