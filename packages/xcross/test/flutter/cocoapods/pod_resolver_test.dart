// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_resolver.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_spec.dart';
import 'package:xcross/src/shared/flutter/errors.dart';

import '../../support/test_file_system.dart';

void main() {
  late Directory project;
  setUp(() async {
    project = await Directory.systemTemp.createTemp('pod-resolver-');
    addTearDown(() => project.delete(recursive: true));
  });
  Future<void> write(String relative, String text) async {
    final file = File(p.join(project.path, 'ios', relative));
    await file.parent.create(recursive: true);
    await file.writeAsString(text);
  }

  Future<List<PodInput>> resolve(Map<String, List<String>> deps) =>
      resolvePodDependencies(
        createHttpClient: http.Client.new,
        fileSystem: const IoFileSystem(longPathPrefix: true),
        projectRoot: project.path,
        cacheRoot: p.join(project.path, 'cache'),
        pods: [
          (
            root: project.path,
            spec: PodSpec(name: 'Plugin', dependencies: deps),
          ),
        ],
        pluginNames: {'Other'},
      );
  test(
    'a transitive root request adds defaults to explicit subspecs',
    () async {
      await write('Pods/Foo/Foo.podspec.json', '''
      {"name":"Foo","default_subspecs":["Core"],"subspecs":[
      {"name":"Core","source_files":"Core.m"},
      {"name":"Extra","source_files":"Extra.m"}]}''');
      await write(
        'Pods/Bar/Bar.podspec.json',
        '{"name":"Bar","dependencies":{"Foo":[]}}',
      );
      final result = await resolve({'Foo/Extra': [], 'Bar': []});
      expect(
        result.first.spec.sourceFiles,
        unorderedEquals(['Core.m', 'Extra.m']),
      );
    },
  );
  test('transitive requests validate and expand a local plugin', () async {
    const text = '''
      {"name":"Local","version":"1.2","default_subspecs":["Core"],
      "subspecs":[{"name":"Core","source_files":"Core.m"},
      {"name":"Extra","source_files":"Extra.m","dependencies":{"Leaf":[]}}]}''';
    await write('Pods/Leaf/Leaf.podspec.json', '{"name":"Leaf"}');
    Future<List<PodInput>> run(String sub, String constraint) async {
      await write(
        'Pods/Middle/Middle.podspec.json',
        '{"name":"Middle","dependencies":{"Local/$sub":["$constraint"]}}',
      );
      final resolved = await resolvePodDependencies(
        createHttpClient: http.Client.new,
        fileSystem: const IoFileSystem(longPathPrefix: true),
        projectRoot: project.path,
        cacheRoot: p.join(project.path, 'cache'),
        pods: [
          (
            root: project.path,
            spec: const PodSpec(name: 'Local', version: '1.2'),
          ),
          (
            root: project.path,
            spec: const PodSpec(name: 'Plugin', dependencies: {'Middle': []}),
          ),
        ],
        pluginNames: {},
        localSpecs: const {'Local': (text: text, path: 'Local.podspec.json')},
      );
      return resolved;
    }

    final result = await run('Extra', '~> 1.0');
    expect(result.map((pod) => pod.spec.name), contains('Leaf'));
    expect(
      result.singleWhere((pod) => pod.spec.name == 'Local').spec.sourceFiles,
      unorderedEquals(['Core.m', 'Extra.m']),
    );
    await expectLater(run('Extra', '>= 2'), throwsA(isA<XcrossError>()));
    await expectLater(run('Missing', '1.2'), throwsA(isA<FlutterBuildError>()));
  });
  test('only requested non-numeric lockfile pins fail', () async {
    await write('Podfile.lock', 'PODS:\n  - Foo/Core (1.0-beta):\n    - Bar\n');
    await write('Pods/Bar/Bar.podspec.json', '{"name":"Bar"}');
    await write('Pods/Foo/Foo.podspec.json', '{"name":"Foo","version":"1.0"}');
    expect((await resolve({'Bar': []})).single.spec.name, 'Bar');
    await expectLater(
      resolve({'Foo': []}),
      throwsA(
        isA<XcrossError>().having(
          (e) => e.toString(),
          'message',
          contains('Podfile.lock version for Foo: 1.0-beta'),
        ),
      ),
    );
  });
  test(
    'local subspecs, repeated dependencies and cycles produce only additional pods',
    () async {
      await write(
        'Pods/Local Podspecs/A.podspec.json',
        '''{"name":"A","version":"1.2.7","subspecs":[{"name":"Core","dependencies":{"B":[]}}, {"name":"Extra","source_files":"Extra.m"}, {"name":"Unused","dependencies":{"Missing":[]}}]}''',
      );
      await write('Pods/A/Core.m', '');
      await write(
        'Pods/B/B.podspec.json',
        '''{"name":"B","version":"2.0","dependencies":{"A/Extra":[],"Flutter":[],"Other":[],"Plugin":[]}}''',
      );
      final result = await resolve({
        'A/Core': ['~> 1.2.0'],
      });
      expect(result.map((e) => e.spec.name), ['A', 'B']);
      expect(result.first.spec.sourceFiles, ['Extra.m']);
      expect(result.last.root, p.join(project.path, 'ios', 'Pods', 'B'));
      await expectLater(
        resolve({
          'A/Core': ['~> 1.1.0'],
        }),
        throwsA(isA<XcrossError>()),
      );
    },
  );
  test(
    'CDN chooses latest compatible numeric release and caches GitHub sources',
    () async {
      var calls = 0;
      await http.runWithClient(
        () async {
          for (var i = 0; i < 2; i++) {
            final result = await resolve({
              'Foo': ['~> 1.2', '< 1.11'],
            });
            expect(result.single.spec.version, '1.10.0');
            expect(
              File(p.join(result.single.root, 'Foo.m')).readAsStringSync(),
              'ok',
            );
          }
        },
        () => MockClient((request) async {
          calls++;
          expect(request.followRedirects, isFalse);
          expect(request.url.scheme, 'https');
          if (request.url.path.endsWith('.txt')) {
            return http.Response('Foo/2.0/1.10.0/1.9/1.11/1.10.1-beta\n', 200);
          }
          if (request.url.path.endsWith('.json')) {
            expect(request.url.path, endsWith('/Foo/1.10.0/Foo.podspec.json'));
            return http.Response(
              '{"name":"Foo","version":"1.10.0","source":{"git":"https://github.com/x/foo.git","tag":"v1.10.0"}}',
              200,
            );
          }
          expect(
            request.url.toString(),
            'https://codeload.github.com/x/foo/zip/refs/tags/v1.10.0',
          );
          return _zip('foo-1.10.0/Foo.m');
        }),
      );
      expect(calls, 3);
    },
  );
  for (final version in [null, '1.0', '2.0']) {
    test('CDN source reuse with installed Foo version $version', () async {
      await write('Podfile.lock', 'PODS:\n  - Foo (2.0)\n');
      await write('Pods/Foo/Foo.m', 'installed');
      if (version != null) {
        await write(
          'Pods/Manifest.lock',
          'PODS:\n  - Foo/Core ($version):\n    - Flutter\n',
        );
      }
      final result = await http.runWithClient(
        () => resolve({'Foo': []}),
        () => MockClient((request) async {
          if (request.url.host == 'cdn.cocoapods.org') {
            expect(request.url.path, endsWith('/Foo/2.0/Foo.podspec.json'));
            return http.Response(
              '{"name":"Foo","version":"2.0","source":{"http":"https://example.org/foo.zip"}}',
              200,
            );
          }
          expect(version, isNot('2.0'));
          return _zip('Foo.m');
        }),
      );
      expect(result.single.spec.version, '2.0');
      expect(
        File(p.join(result.single.root, 'Foo.m')).readAsStringSync(),
        version == '2.0' ? 'installed' : 'ok',
      );
    });
  }
  test('manifest must agree with local metadata', () async {
    await write('Pods/Manifest.lock', 'PODS:\n  - Foo (1.0)\n');
    await write('Pods/Foo/Foo.podspec.json', '{"name":"Foo","version":"2.0"}');
    await expectLater(resolve({'Foo': []}), throwsA(isA<XcrossError>()));
  });
  for (final unsafe in [false, true]) {
    test(
      'lockfile skips index, rejects ${unsafe ? 'traversal' : 'downgrade redirect'}',
      () async {
        await write(
          'Podfile.lock',
          'PODS:\n  - Foo/Core (1.2.3):\n    - Flutter\n',
        );
        await http.runWithClient(
          () async {
            await expectLater(
              resolve({
                'Foo': ['~> 1.2'],
              }),
              throwsA(
                isA<XcrossError>().having(
                  (e) => e.message,
                  'reason',
                  contains(unsafe ? 'Unsafe' : 'HTTPS'),
                ),
              ),
            );
          },
          () => MockClient((request) async {
            if (request.url.host == 'cdn.cocoapods.org') {
              expect(request.url.path, endsWith('/Foo/1.2.3/Foo.podspec.json'));
              return http.Response(
                '{"name":"Foo","version":"1.2.3","source":{"http":"https://example.org/a.zip"}}',
                200,
              );
            }
            expect(request.url.scheme, 'https');
            return unsafe
                ? _zip('../escape')
                : http.Response(
                    '',
                    302,
                    headers: {'location': 'http://example.org/b.zip'},
                  );
          }),
        );
      },
    );
  }
}

http.Response _zip(String path) {
  final archive = Archive()
    ..addFile(ArchiveFile.bytes(path, utf8.encode('ok')));
  return http.Response.bytes(ZipEncoder().encode(archive), 200);
}
