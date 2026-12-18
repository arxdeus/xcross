// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';
import 'package:xcross/src/shared/dartnative/dartnative_project_checks.dart';

import 'runtime_fixture.dart';

void main() {
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('dn doctor ');
    addTearDown(() => root.deleteSync(recursive: true));
  });
  Future<List<DoctorCheck>> examine() =>
      dartNativeProjectChecks(dnRuntime(root.path), root.path);
  void write(String name, String content) {
    File(p.join(root.path, name))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  const spec =
      'name: app\ndependencies:\n  dartnative: any\n  dartnative_ios: any\n';
  void app() {
    write('pubspec.yaml', spec);
    write(p.join('lib', 'main.dart'), 'void main() {}');
    write(p.join('ios', 'Podfile'), '');
  }

  void packages() => write(
    p.join('.dart_tool', 'package_config.json'),
    '{"configVersion":2,"packages":[{"name":"dartnative_ios","rootUri":"../binding/"}]}',
  );
  void manifest(String path) => write(
    '.dn-plugins-dependencies',
    '{"plugins":{"ios":[{"name":"dartnative_ios","path":"$path"}]}}',
  );

  test('outside a project only warns', () async {
    expect((await examine()).single.status, DoctorStatus.warning);
    expect(root.listSync(), isEmpty);
  });
  test('rejects Flutter projects', () async {
    write('pubspec.yaml', 'name: app\ndependencies:\n  flutter: any');
    expect((await examine()).single.status, DoctorStatus.failure);
  });
  test('does not echo invalid YAML', () async {
    write('pubspec.yaml', 'name: [secret');
    final check = (await examine()).single;
    expect(check.status, DoctorStatus.failure);
    expect(check.message, isNot(contains('secret')));
  });
  test('requires a Podfile but allows a custom entry point', () async {
    write('pubspec.yaml', spec);
    final checks = await examine();
    final entry = checks.singleWhere((c) => c.name == 'Entrypoint');
    expect(entry.status, DoctorStatus.warning);
    expect(entry.message, contains('--target'));
    expect(
      checks.singleWhere((c) => c.status == DoctorStatus.failure).name,
      'Podfile',
    );
  });
  test('unresolved packages warn without a binding failure', () async {
    app();
    final checks = await examine();
    expect(checks.worst, DoctorStatus.warning);
    expect(checks.last.message, contains('dn pub get'));
    expect(Directory(p.join(root.path, '.dart_tool')).existsSync(), isFalse);
  });
  test('invalid generated files do not leak parser excerpts', () async {
    app();
    write(p.join('.dart_tool', 'package_config.json'), 'secret');
    for (var i = 0; i < 2; i++) {
      final check = (await examine()).last;
      expect(check.status, DoctorStatus.failure);
      expect(check.message, contains('dn pub get'));
      expect(check.message, isNot(contains('secret')));
      packages();
      write('.dn-plugins-dependencies', 'secret');
    }
  });
  test('requires a current binding and leaves the project intact', () async {
    app();
    packages();
    manifest('old');
    final stale = (await examine()).last;
    expect(stale.status, DoctorStatus.failure);
    expect(stale.message, contains('dn pub get'));
    manifest('binding');
    Map<String, String> snapshot() => {
      for (final file in root.listSync(recursive: true).whereType<File>())
        file.path: file.readAsStringSync(),
    };
    final before = snapshot();
    expect((await examine()).worst, DoctorStatus.success);
    expect(snapshot(), before);
  });
}
