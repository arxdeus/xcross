// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_linker.dart';

import 'swiftpm_test_context.dart';

void main() {
  const runtime = '/Darwin SDK/libclang_rt.iossim.a';
  late Directory root;
  File file(String name) => File(p.join(root.path, name));
  setUp(() async {
    root = await Directory.systemTemp.createTemp('link test ');
    addTearDown(() => root.delete(recursive: true));
  });
  Future<int> link(
    List<String> args,
    Future<int> Function(String, List<String>) run, {
    String linker = 'ld64.lld',
  }) => runSwiftBuildLinker(
    runner: testSwiftPmRuntime().runner,
    arguments: args,
    tools: {
      'ar': 'llvm-ar',
      'clang': 'clang',
      'swiftc': 'swiftc',
      'linker': linker,
      'compilerRt': runtime,
      'platform': 'ios-simulator',
      'minimum': '17.0',
      'sdkVersion': '26.5',
    },
    run: run,
  );
  for (final swift in [false, true]) {
    final mode = swift ? '-emit-library' : '-dynamiclib';
    test('$mode defers duplicate checks for dead-stripped LLD links', () async {
      await link(
        [
          mode,
          if (swift) ...['-Xlinker', '-dead_strip'] else '-Wl,-dead_strip',
        ],
        (_, args) async {
          final index = args.indexOf('--dead-strip-duplicates');
          expect(index, greaterThan(0));
          expect(args[index - 1], '-Xlinker');
          return 0;
        },
      );
    });
    test(
      '$mode redirects a recursive linker path to the real linker',
      () async {
        final wrapper = swift
            ? '/tools/xcross-swiftbuild-link'
            : r'\\?\C:\tool dir\xcross-swiftbuild-link.exe';
        final driver = [
          '-target',
          'arm64-apple-ios17.0-simulator',
          mode,
          if (swift) '-Xclang-linker',
        ];
        final code = await link([...driver, '--ld-path=$wrapper'], (
          tool,
          args,
        ) async {
          expect(tool, swift ? 'swiftc' : 'clang');
          expect(args.take(driver.length + 1), [
            ...driver,
            '--ld-path=ld64.lld',
          ]);
          expect(args.where((a) => a.startsWith('--ld-path=')), hasLength(1));
          expect(args, isNot(contains('--dead-strip-duplicates')));
          expect(args.sublist(args.length - 2), ['-Xlinker', runtime]);
          return 0;
        });
        expect(code, 0);
      },
    );
  }
  test('recognizes its linker with either Windows path separator', () async {
    await link(
      ['-dynamiclib', '-dead_strip', '--ld-path=C:/llvm/ld64.lld.EXE'],
      (_, args) async {
        expect(args, contains('--dead-strip-duplicates'));
        return 0;
      },
      linker: r'C:\llvm\ld64.lld.EXE',
    );
  });
  test('only a link plan exports no symbols', () async {
    for (final (name, isPlan) in [
      ('libAppPackageDependenciesLinkPlan.dylib', true),
      ('libAppPackageDependencies2LinkPlan.dylib', true),
      ('libFlutterPluginsGeneratedLinkPlan.dylib', true),
      ('libAppPackageDependencies.dylib', false),
      ('libUserLinkPlan.dylib', false),
    ]) {
      await link(['-dynamiclib', '-dead_strip', '-o', file(name).path], (
        _,
        args,
      ) async {
        expect(args.contains('-no_exported_symbols'), isPlan, reason: name);
        return 0;
      });
    }
  });
  test('respects a custom linker or an existing duplicate policy', () async {
    for (final option in ['--ld-path=custom', '-Wl,--dead-strip-duplicates']) {
      await link(['-dynamiclib', '-dead_strip', option], (_, args) async {
        expect(args, contains(option));
        expect(args, isNot(contains('--dead-strip-duplicates')));
        return 0;
      });
    }
  });
  test(
    'an executable with a runtime argument does not link it twice',
    () async {
      final code = await link(['-emit-executable', '-Xlinker', runtime], (
        _,
        args,
      ) async {
        expect(args.where((a) => a == runtime), hasLength(1));
        return 0;
      });
      expect(code, 0);
    },
  );
  for (final mode in ['-r', '-static']) {
    test(
      '$mode flattens with fresh qcsL output and emits dependency records',
      () async {
        final list = file('Mod.LinkFileList');
        final output = file('Mód.o');
        final dep = file('dependency_info.dat');
        const windows = r'C:\obj dir\Nested.o';
        await list.writeAsString('a b.o\r\n$windows\r\n');
        await output.writeAsString('stale');
        final code = await link(
          [
            '-target',
            'arm64-apple-ios17.0-simulator',
            mode,
            '-filelist',
            list.path,
            if (mode == '-r') '-Xlinker',
            '-dependency_info',
            if (mode == '-r') '-Xlinker',
            dep.path,
            '-o',
            output.path,
          ],
          (tool, args) async {
            expect(tool, 'llvm-ar');
            expect(args, isNot(contains(runtime)));
            expect(args.take(3), [
              'qcsL',
              '--format=darwin',
              '--rsp-quoting=posix',
            ]);
            final fresh = File(args[3]);
            expect(fresh.existsSync(), isFalse);
            expect(await File(args.last.substring(1)).readAsLines(), [
              '"a b.o"',
              r'"C:\\obj dir\\Nested.o"',
            ]);
            await fresh.writeAsString('new');
            return 0;
          },
        );
        expect(code, 0);
        expect(await output.readAsString(), 'new');
        expect(
          await dep.readAsBytes(),
          utf8.encode(
            '\x00xcross\x00\x10a b.o\x00\x10$windows\x00\x40${output.path}\x00',
          ),
        );
      },
    );
  }
  test('failed archive preserves existing output and cleans staging', () async {
    final output = await file('old.o').writeAsString('old');
    final list = await file('list').writeAsString('missing.o');
    expect(
      await link(['-r', '-filelist', list.path, '-o', output.path], (
        _,
        args,
      ) async {
        await File(args[3]).writeAsString('partial');
        return 7;
      }),
      7,
    );
    expect(await output.readAsString(), 'old');
    expect(await root.list().length, 2);
  });
  group('Objective-C resource accessor', () {
    final listPath = p.join('Objects-normal', 'arm64', 'Mod.LinkFileList');
    final source = p.join('DerivedSources', 'resource_bundle_accessor.m');
    const target = 'arm64-apple-ios17.0-simulator';
    List<String> command(String mode) => [
      '-target',
      target,
      '-isysroot',
      '/Darwin SDK',
      mode,
      '-filelist',
      file(listPath).path,
      '-dependency_info',
      file('dep.dat').path,
      '-o',
      file('Mod.o').path,
    ];
    setUp(() async {
      await file(source).create(recursive: true);
      await file(p.setExtension(source, '.h')).create();
      await file(listPath).create(recursive: true);
      await file(listPath).writeAsString('source.o\n');
    });
    test(
      'compiles the omitted source for the link target and tracks it',
      () async {
        final calls = <String>[];
        final code = await link(command('-r'), (tool, args) async {
          calls.add(tool);
          if (tool == 'clang') {
            expect(
              args,
              containsAllInOrder([
                '-target',
                target,
                '-isysroot',
                '/Darwin SDK',
                '-c',
                file(source).path,
              ]),
            );
            await File(args.last).writeAsString('accessor');
          } else {
            final members = await File(args.last.substring(1)).readAsLines();
            expect(members, hasLength(2));
            expect(members.last, endsWith('resource_bundle_accessor.o"'));
            await File(args[3]).writeAsString('archive');
          }
          return 0;
        });
        expect(code, 0);
        expect(calls, ['clang', 'llvm-ar']);
        final deps = utf8.decode(await file('dep.dat').readAsBytes());
        expect(deps, contains('\x10${file(source).path}\x00'));
        expect(deps, isNot(contains('.xcross-link-')));
      },
    );
    test(
      'does not recompile a listed accessor or add it to a product',
      () async {
        for (final mode in ['-static', '-r']) {
          if (mode == '-r') {
            await file(listPath).writeAsString('resource_bundle_accessor.o\n');
          }
          final code = await link(command(mode), (tool, args) async {
            expect(tool, 'llvm-ar');
            await File(args[3]).writeAsString('archive');
            return 0;
          });
          expect(code, 0);
        }
      },
    );
    test('propagates compiler failures before replacing the product', () async {
      await file('Mod.o').writeAsString('previous');
      final code = await link(command('-r'), (tool, _) async {
        expect(tool, 'clang');
        return 9;
      });
      expect(code, 9);
      expect(await file('Mod.o').readAsString(), 'previous');
    });
  });
  for (final mode in ['-emit-library', '-emit-executable', '-dynamiclib']) {
    test('$mode loads only archive objects once', () async {
      final swift = mode != '-dynamiclib';
      final pure = mode == '-emit-library';
      final archive = await file('Nested.o').writeAsString('!<arch>\ncontents');
      final third = await file('Third.a').writeAsString('!<arch>\n');
      final raw = await file('plain.o').writeAsString('plain');
      final list = file('Mod.LinkFileList');
      final entry = swift ? '"${archive.path}"' : archive.path;
      final rest = pure
          ? ''
          : swift
          ? '"${third.path}"\n"${raw.path}"\n'
          : '${third.path}\n${raw.path}\n';
      final contents = '$entry\n$entry\n$rest';
      await list.writeAsString(
        swift ? contents.replaceAll('\n', ' ') : contents,
      );
      expect(
        await link(
          [
            mode,
            if (swift) '@${list.path}' else ...['-filelist', list.path],
            if (pure) ...[
              '-Xclang-linker',
              '--ld-path=custom',
              '-Xlinker',
              '-arch',
              '-Xlinker',
              'arm64',
            ],
            '-o',
            file('out').path,
          ],
          (tool, args) async {
            expect(tool, swift ? 'swiftc' : 'clang');
            expect(args, isNot(contains('-all_load')));
            expect(args.where((a) => a == '-force_load'), hasLength(1));
            expect(args.sublist(args.length - 4), [
              '-Xlinker',
              '-force_load',
              '-Xlinker',
              archive.path,
            ]);
            expect(args.where((a) => a.startsWith('--ld-path=')), [
              if (pure) '--ld-path=custom' else '--ld-path=ld64.lld',
            ]);
            final filtered = File(swift ? args[1].substring(1) : args[2]);
            expect(await filtered.readAsString(), rest);
            if (swift) expect(args.where((a) => a == '-arch'), hasLength(1));
            final platform = args.indexOf('-platform_version');
            expect(platform, greaterThan(0));
            expect(args.sublist(platform - 1, platform + 7), [
              '-Xlinker',
              '-platform_version',
              '-Xlinker',
              'ios-simulator',
              '-Xlinker',
              '17.0',
              '-Xlinker',
              '26.5',
            ]);
            if (pure) {
              expect(
                await File(
                  args.firstWhere((a) => a.endsWith('empty.o')),
                ).readAsString(),
                '!<arch>\n',
              );
            }
            return 0;
          },
        ),
        0,
      );
      expect(
        await list.readAsString(),
        swift ? contents.replaceAll('\n', ' ') : contents,
      );
    });
  }
}
