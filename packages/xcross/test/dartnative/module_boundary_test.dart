// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:isolate';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

const _pipeline = {
  'composition/cli/flutter_build_command.dart',
  'composition/cli/flutter_command.dart',
  'composition/cli/flutter_install_command.dart',
  'composition/cli/flutter_run_command.dart',
  'shared/flutter/build/flutter_packer.dart',
  'shared/flutter/build/flutter_pack_operation.dart',
  'shared/flutter/flutter_kernel_compiler.dart',
  'shared/flutter/flutter_artifact_compiler.dart',
  'shared/flutter/flutter_artifact_linker.dart',
  'shared/flutter/flutter_bundle_assembler.dart',
};

bool _inModule(String path) =>
    path.startsWith('shared/dartnative/') ||
    path == 'composition/cli/dartnative_command.dart';

Iterable<String> _dependencies(File file) sync* {
  final unit = parseString(
    content: file.readAsStringSync(),
    throwIfDiagnostics: false,
  ).unit;
  for (final directive in unit.directives) {
    final literals = [
      if (directive is UriBasedDirective) directive.uri,
      if (directive is NamespaceDirective)
        for (final arm in directive.configurations) arm.uri,
      if (directive is PartOfDirective) ?directive.uri,
    ];
    for (final literal in literals) {
      final value = literal.stringValue;
      if (value == null) continue;
      final uri = file.uri.resolve(value);
      final target = uri.scheme == 'package'
          ? Isolate.resolvePackageUriSync(uri)
          : uri;
      if (target != null) yield target.toString();
    }
  }
}

void main() {
  test(
    'only the runner wires in DartNative and DartNative avoids the Flutter pipeline',
    () {
      final root = Isolate.resolvePackageUriSync(
        Uri.parse('package:xcross/src/'),
      )!;
      final prefix = root.toString();
      final imports = <String, List<String>>{};
      for (final file in Directory.fromUri(
        root,
      ).listSync(recursive: true).whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        final source = file.uri.toString().substring(prefix.length);
        imports[source] = [
          for (final uri in _dependencies(file))
            if (uri.startsWith(prefix)) uri.substring(prefix.length),
        ];
        if (!_inModule(source) && source != 'composition/cli/runner.dart') {
          expect(imports[source]!.where(_inModule), isEmpty, reason: source);
        }
      }
      // A shared helper must not smuggle the Flutter pipeline back in.
      final pending = imports.keys.where(_inModule).toList();
      final seen = <String>{};
      while (pending.isNotEmpty) {
        final source = pending.removeLast();
        if (!seen.add(source)) continue;
        for (final target in imports[source] ?? const <String>[]) {
          expect(
            _pipeline,
            isNot(contains(target)),
            reason: '$source -> $target',
          );
          pending.add(target);
        }
      }
    },
  );
}
