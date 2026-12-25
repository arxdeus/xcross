// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/tool/mach_o_slices.dart';
import 'package:xcross/src/shared/tool/tool_alias_operation.dart';

import '../apple/asset_catalog/car/assets_car_writer_test.dart';
import '../log_fixture.dart';
import 'runtime_fixture.dart';

void main() {
  void versionProbes(String tool, Map<String, String> marker) {
    for (final (windows, probe) in const [
      (true, ['--version']),
      (true, ['--version', '--output-format', 'xml1']),
      (false, ['--version', '--output-format', 'xml1']),
    ]) {
      final name = windows ? '$tool.exe' : tool;
      test('$name $probe reports its basename in the version plist', () async {
        final runner = windows ? windowsAliasRunner() : testRuntime().runner;
        final code = await ToolAliasOperation(runner).run(
          probe,
          executablePath: windows ? 'C:\\bin\\$name' : '/bin/xcross',
          environment: windows ? const {} : marker,
        );
        expect(code, 0);
        final output = runner.log.output as TestLogOutput;
        expect(
          PropertyListSerialization.propertyListWithString(
            output.messages.single,
          ),
          {
            'com.apple.$name.version': {
              'bundle-version': '1',
              'short-bundle-version': '1.0',
            },
          },
        );
      });
    }
  }

  group('Swift Build ibtool', () {
    const marker = {'XCROSS_SWIFT_BUILD_IBTOOL': '1'};
    versionProbes('xcross-ibtool', marker);

    const options = [
      '--module',
      'google_mobile_ads',
      '--minimum-deployment-target',
      '13.0',
    ];
    test('rejects missing compile settings and non-XIB commands', () async {
      for (final args in [
        ['--compile', 'View.nib', 'View.xib'],
        [...options, '--compile', 'View.nib', 'View.storyboard'],
        [...options, '--compile', 'View.txt', 'View.xib'],
      ]) {
        final runner = testRuntime().runner;
        expect(
          await ToolAliasOperation(
            runner,
          ).run(args, executablePath: '/bin/xcross', environment: marker),
          1,
        );
        expect(
          (runner.log.output as TestLogOutput).messages.single,
          contains('Unsupported Interface Builder command'),
        );
      }
    });

    test(
      'POSIX shim compiles a byte-identical NIB and partial plist',
      testOn: '!windows',
      () async {
        final temp = Directory.systemTemp.createTempSync('xcross ibtool ');
        addTearDown(() => temp.deleteSync(recursive: true));
        final fixture = p.join(
          'test',
          'apple',
          'interface_builder',
          'fixtures',
          'GADTSmallTemplateView',
        );
        final nib = File(p.join(temp.path, 'Resources', 'View.nib'));
        final partial = File(p.join(temp.path, 'Build', 'Partial.plist'));
        final code = await ToolAliasOperation(testRuntime().runner).run(
          [
            ...options,
            '--output-partial-info-plist',
            partial.path,
            '--compile',
            nib.path,
            '$fixture.xib',
          ],
          executablePath: '/bin/xcross',
          environment: marker,
        );
        expect(code, 0);
        expect(
          nib.readAsBytesSync(),
          orderedEquals(File('$fixture.nib').readAsBytesSync()),
        );
        expect(
          PropertyListSerialization.propertyListWithString(
            partial.readAsStringSync(),
          ),
          <String, Object>{},
        );
      },
    );
  });

  group('Swift Build actool', () {
    const marker = {'XCROSS_SWIFT_BUILD_ACTOOL': '1'};
    versionProbes('xcross-actool', marker);

    Future<int?> compile(List<String> args) =>
        ToolAliasOperation(
          Platform.isWindows ? windowsAliasRunner() : testRuntime().runner,
        ).run(
          args,
          executablePath: Platform.isWindows
              ? r'C:\bin\xcross-actool.exe'
              : '/bin/xcross',
          environment: Platform.isWindows ? const {} : marker,
        );

    String catalog(String root, String name) {
      final path = p.join(root, '$name.xcassets');
      File(p.join(path, '$name.colorset', 'Contents.json'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('''
{"colors":[{"idiom":"universal","color":{"color-space":"srgb",
"components":{"red":"0.2","green":"0.4","blue":"0.6","alpha":"1"}}}]}
''');
      return path;
    }

    const target = ['--minimum-deployment-target', '15.0'];
    test(
      'merges catalogs into a variant car and writes both sidecars',
      () async {
        final temp = Directory.systemTemp.createTempSync('xcross actool ');
        addTearDown(() => temp.deleteSync(recursive: true));
        final output = p.join(temp.path, 'assetcatalog_output', 'thinned');
        final dependencies = File(
          p.join(temp.path, 'assetcatalog_dependencies_thinned'),
        );
        final partial = File(
          p.join(temp.path, 'assetcatalog_generated_info.plist_thinned'),
        );
        final options = [
          '--compile',
          output,
          '--output-format',
          'human-readable-text',
          '--notices',
          '--warnings',
          '--export-dependency-info',
          dependencies.path,
          '--output-partial-info-plist',
          partial.path,
          '--target-device',
          'iphone',
          '--target-device',
          'ipad',
          ...target,
          '--platform',
          'iphoneos',
        ];
        Future<BomTestReader> build(List<String> inputs) async {
          expect(await compile([...inputs, ...options]), 0);
          final file = File(p.join(output, 'Assets.car'));
          expect(
            PropertyListSerialization.propertyListWithString(
              partial.readAsStringSync(),
            ),
            <String, Object>{},
          );
          // ld64 records are an opcode and a NUL-terminated UTF-8 string.
          final bytes = dependencies.readAsBytesSync();
          expect(bytes.first, 0);
          final versionEnd = bytes.indexOf(0, 1);
          expect(versionEnd, greaterThan(1));
          expect(bytes.skip(versionEnd + 1), [
            for (final input in inputs) ...[0x10, ...utf8.encode(input), 0],
            0x40,
            ...utf8.encode(file.path),
            0,
          ]);
          return BomTestReader(file.readAsBytesSync());
        }

        final car = await build([
          catalog(temp.path, 'Background'),
          catalog(temp.path, 'Tint'),
        ]);
        expect(
          [
            for (final (key, _) in car.tree('FACETKEYS'))
              String.fromCharCodes(key),
          ],
          ['Background', 'Tint'],
        );
        expect(car.tree('RENDITIONS'), hasLength(2));
        expect(
          String.fromCharCodes(car.variable('EXTENDED_METADATA'), 260, 264),
          '15.0',
        );

        // Swift Build reuses this directory and links everything left in it.
        final empty = Directory(p.join(temp.path, 'Empty.xcassets'))
          ..createSync();
        final rebuilt = await build([empty.path]);
        expect(rebuilt.tree('FACETKEYS'), isEmpty);
        expect(rebuilt.tree('RENDITIONS'), isEmpty);
      },
    );

    test(
      'rejects missing catalogs, compile settings and input directories',
      () async {
        final temp = Directory.systemTemp.createTempSync('xcross actool ');
        addTearDown(() => temp.deleteSync(recursive: true));
        final input = catalog(temp.path, 'Tint');
        final output = ['--compile', p.join(temp.path, 'thinned')];
        for (final args in [
          [...output, ...target],
          [input, ...target],
          [input, ...output],
          [input, p.join(temp.path, 'Missing.xcassets'), ...output, ...target],
        ]) {
          expect(await compile(args), 1, reason: args.join(' '));
        }
      },
    );
  });

  test('Mach-O slice parser rejects truncated and out-of-range data', () {
    expect(arm64SliceRange(Uint8List(3)), isNull);
    final bytes = Uint8List(28);
    final header = ByteData.sublistView(bytes);
    header.setUint32(0, 0xcafebabe);
    header.setUint32(4, 2);
    expect(arm64SliceRange(bytes), isNull);
    header.setUint32(4, 1);
    header.setUint32(8, 0x0100000c);
    header.setUint32(16, 100);
    header.setUint32(20, 8);
    expect(arm64SliceRange(bytes), isNull);
  });

  test(
    'dispatches a prepared Windows alias through its trusted mapping',
    () async {
      String? executable;
      List<String>? forwarded;

      final code = await ToolAliasOperation(windowsAliasRunner()).run(
        ['-dead_strip', 'path with spaces'],
        executablePath: r'C:\prepared\bin\ld.exe',
        environment: const {
          'XCROSS_APPLE_TOOL_LD': r'C:\LLVM\bin\ld64.lld.exe',
        },
        run: (target, arguments) async {
          executable = target;
          forwarded = arguments;
          return 7;
        },
      );

      expect(code, 7);
      expect(executable, r'C:\LLVM\bin\ld64.lld.exe');
      expect(forwarded, ['-dead_strip', 'path with spaces']);
    },
  );

  test(
    testOn: '!windows',
    'dispatches native asset aliases through sidecar mappings',
    () async {
      final temp = Directory.systemTemp.createTempSync('xcross_tool_alias_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final alias = File(p.join(temp.path, 'cc.exe'))
        ..writeAsStringSync('alias');
      File('${alias.path}.path').writeAsStringSync(r'C:\LLVM\clang.exe');
      File(
        '${alias.path}.args',
      ).writeAsStringSync(r'["-isysroot","C:\\SDK","-Wl,-arch,arm64"]');

      String? executable;
      List<String>? forwarded;
      final code = await ToolAliasOperation(windowsAliasRunner()).run(
        ['--target=aarch64-apple-ios', '--version'],
        executablePath: alias.path,
        environment: const {},
        run: (target, arguments) async {
          executable = target;
          forwarded = arguments;
          return 0;
        },
      );

      expect(code, 0);
      expect(executable, r'C:\LLVM\clang.exe');
      expect(forwarded, [
        '-isysroot',
        r'C:\SDK',
        '-Wl,-arch,arm64',
        '--target=aarch64-apple-ios',
        '--version',
      ]);
    },
  );

  test(
    testOn: '!windows',
    'plutil replaces MinimumOSVersion for Flutter assemble',
    () async {
      final temp = Directory.systemTemp.createTempSync('xcross_plutil_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final plist = File(p.join(temp.path, 'Info.plist'))
        ..writeAsStringSync('''
<plist><dict>
<key>MinimumOSVersion</key>
<string>12.0</string>
</dict></plist>
''');

      expect(
        await ToolAliasOperation(windowsAliasRunner()).run([
          '-replace',
          'MinimumOSVersion',
          '-string',
          '15.0',
          plist.path,
        ], executablePath: p.join(temp.path, 'plutil')),
        0,
      );
      expect(plist.readAsStringSync(), contains('<string>15.0</string>'));
    },
  );

  test('plutil adds MinimumOSVersion to a plist that lacks it, as Flutter '
      "assemble's AppFrameworkInfo.plist does", () {
    const plist = '''
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>App</string>
	<key>Nested</key>
	<dict>
		<key>A</key>
		<string>b</string>
	</dict>
</dict>
</plist>
''';
    final updated = ToolAliasOperation.replaceMinimumOsVersion(plist, '15.0')!;
    expect(
      updated,
      endsWith(
        '\t</dict>\n\t<key>MinimumOSVersion</key>\n\t<string>15.0</string>\n'
        '</dict>\n</plist>\n',
      ),
    );
    expect(
      ToolAliasOperation.replaceMinimumOsVersion(updated, '16.0'),
      updated.replaceFirst('<string>15.0</string>', '<string>16.0</string>'),
    );
    expect(
      ToolAliasOperation.replaceMinimumOsVersion('bplist00', '15.0'),
      isNull,
    );
  });

  test(
    testOn: '!windows',
    'a POSIX plutil shim reaches the alias through the marker argument, '
    'whatever the executable is called',
    () async {
      final temp = Directory.systemTemp.createTempSync('xcross_plutil_marker_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final plist = File(p.join(temp.path, 'Info.plist'))
        ..writeAsStringSync('<plist><dict>\n</dict></plist>\n');

      expect(
        await ToolAliasOperation(windowsAliasRunner()).run([
          ToolAliasOperation.plutilAliasMarker,
          '-replace',
          'MinimumOSVersion',
          '-string',
          '15.0',
          plist.path,
        ], executablePath: '/bundle/bin/xcross'),
        0,
      );
      expect(plist.readAsStringSync(), contains('<string>15.0</string>'));
    },
  );

  test('does not intercept the normal xcross executable', () async {
    expect(
      await ToolAliasOperation(windowsAliasRunner()).run(
        const [],
        executablePath: '/bundle/bin/xcross',
        environment: const {},
        run: (_, _) async => fail('must not run'),
      ),
      isNull,
    );
  });

  test(
    testOn: '!windows',
    'runs dsymutil normally when the mapped executable exists',
    () async {
      final temp = Directory.systemTemp.createTempSync('xcross_dsymutil_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final dsymutil = File(p.join(temp.path, 'dsymutil.exe'))
        ..writeAsStringSync('fake');
      var invoked = false;

      final code = await ToolAliasOperation(windowsAliasRunner()).run(
        ['framework/Binary', '-o', 'framework.dSYM'],
        executablePath: r'C:\prepared\bin\dsymutil.exe',
        environment: {'XCROSS_APPLE_TOOL_DSYMUTIL': dsymutil.path},
        run: (target, arguments) async {
          invoked = true;
          return 0;
        },
      );

      expect(code, 0);
      expect(invoked, isTrue);
    },
  );

  test('no-ops dsymutil instead of failing the build when the mapped '
      'executable does not exist', () async {
    // The swift.org Windows LLVM installer's LLVM/bin ships ld64.lld.exe
    // and llvm-strip.exe but no dsymutil.exe (confirmed against a real
    // CI run). Kotlin/Native's MacOSBasedLinker calls dsymutil
    // unconditionally after every framework link and fails the whole
    // compile on a nonzero exit, so a missing dsymutil must not crash
    // Process.start — it should degrade to a silent success instead.
    final code = await ToolAliasOperation(windowsAliasRunner()).run(
      ['framework/Binary', '-o', 'framework.dSYM'],
      executablePath: r'C:\prepared\bin\dsymutil.exe',
      environment: const {
        'XCROSS_APPLE_TOOL_DSYMUTIL': r'C:\Program Files\LLVM\bin\dsymutil.exe',
      },
      run: (_, _) async => fail('must not run a nonexistent executable'),
    );

    expect(code, 0);
  });

  test(
    testOn: '!windows',
    'falls back to llvm-ar when llvm-libtool-darwin is missing',
    () async {
      final temp = Directory.systemTemp.createTempSync('xcross_libtool_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final ar = File(p.join(temp.path, 'llvm-ar'))..writeAsStringSync('');
      final list = File(p.join(temp.path, 'libraries'))
        ..writeAsStringSync('a.a\nb.a\n');
      String? executable;
      List<String>? forwarded;

      final code = await ToolAliasOperation(testRuntime().runner).run(
        [
          '-D',
          '-static',
          '-o',
          p.join(temp.path, 'Out'),
          '-arch_only',
          'arm64',
          'main.o',
          '-filelist',
          list.path,
        ],
        executablePath: '/prepared/bin/libtool',
        environment: {
          'XCROSS_APPLE_TOOL_LIBTOOL': p.join(temp.path, 'llvm-libtool-darwin'),
        },
        run: (target, arguments) async {
          executable = target;
          forwarded = arguments;
          return 0;
        },
      );

      expect(code, 0);
      expect(executable, ar.path);
      expect(forwarded, [
        'qLsD',
        '--format=darwin',
        p.join(temp.path, 'Out'),
        'main.o',
        'a.a',
        'b.a',
      ]);
    },
  );

  test(
    testOn: '!windows',
    'passes the arm64 slice of a universal archive to llvm-ar',
    () {
      final temp = Directory.systemTemp.createTempSync('xcross_libtool_fat_');
      addTearDown(() => temp.deleteSync(recursive: true));
      final slice = [0x21, 0x3c, 0x61, 0x72, 0x63, 0x68, 0x3e, 0x0a];
      final header = ByteData(28)
        ..setUint32(0, 0xcafebabe)
        ..setUint32(4, 1)
        ..setUint32(8, 0x0100000c)
        ..setUint32(16, 28)
        ..setUint32(20, slice.length);
      final fat = File(p.join(temp.path, 'libfat.a'))
        ..writeAsBytesSync([...header.buffer.asUint8List(), ...slice]);
      final output = p.join(temp.path, 'Out');

      final args = ToolAliasOperation(
        testRuntime().runner,
      ).libtoolAsArArguments(['-static', '-o', output, fat.path])!;

      expect(args.take(3), ['qLsD', '--format=darwin', output]);
      expect(File(args.last).readAsBytesSync(), slice);
    },
  );
}

@internal
ProcessRunner<WindowsHostInterface> windowsAliasRunner() {
  final fixture = testRuntime();
  return ProcessRunner<WindowsHostInterface>(
    WindowsHost(
      fileSystem: Platform.isWindows ? null : fixture.host.fileSystem,
    ),
    log: fixture.log,
    stdinStream: const Stream.empty(),
    stdoutSink: testByteSink(),
    stderrSink: testByteSink(),
  );
}
