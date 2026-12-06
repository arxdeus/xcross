@TestOn('!windows')
library;

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/host/shared/darwin_toolchain_locations.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/config/config.dart';
import 'package:xcross/src/shared/config/config_path_shadow.dart';

import '../log_fixture.dart';

void main() {
  late Directory root;
  late String stock;
  late String swift;

  setUp(() {
    root = Directory.systemTemp.createTempSync('xcross-path-shadow-');
    stock = p.join(root.path, 'stock');
    swift = p.join(root.path, 'swift');
    Directory(stock).createSync();
    Directory(swift).createSync();
  });
  tearDown(() => root.deleteSync(recursive: true));

  void tool(String dir, String name) {
    final file = File(p.join(dir, name))
      ..writeAsStringSync('#!/bin/sh\nexit 0\n');
    Process.runSync('chmod', ['+x', file.path]);
  }

  ConfigPathShadowCheck<LinuxHost> check({String? sysroot = '/sdk'}) {
    final host = LinuxHost(
      currentDirectory: root.path,
      environment: {'HOME': root.path, 'PATH': stock},
    );
    final runner = ProcessRunner(
      host,
      log: testLog(),
      stdinStream: const Stream.empty(),
      stdoutSink: testByteSink(),
      stderrSink: testByteSink(),
    );
    return ConfigPathShadowCheck(
      runner: runner,
      toolchain: DarwinToolchainResolver(runner, const ShadowLocations()),
      iosSysroot: () async => sysroot,
    );
  }

  XcrossConfig config(List<String> path) =>
      XcrossConfig(environment: {'PATH': path});

  void all(String dir) {
    for (final name in ['clang', 'clang++', 'ld64.lld']) {
      tool(dir, name);
    }
  }

  test('no PATH override yields no warnings', () async {
    all(stock);
    expect(await check().warnings(XcrossConfig()), isEmpty);
  });

  test('override dir shadowing the selected tools warns per tool', () async {
    all(stock);
    all(swift);
    final warnings = await check().warnings(config([swift]));
    expect(warnings, hasLength(3));
    expect(
      warnings.first,
      'environment.PATH entry $swift puts ${p.join(swift, 'clang')} ahead of '
      '${p.join(stock, 'clang')}, the clang `xcross flutter doctor` selects '
      'for iOS. Native-assets hooks and other child processes that run '
      '`clang` from PATH will use ${p.join(swift, 'clang')}. Remove $swift '
      'from environment.PATH unless that clang can target iOS.',
    );
    expect(warnings[1], contains(p.join(stock, 'clang++')));
    expect(warnings[2], contains(p.join(stock, 'ld64.lld')));
  });

  test('override dir holding the selected tools is fine', () async {
    all(stock);
    expect(await check().warnings(config([stock])), isEmpty);
  });

  test('tools found outside the override dirs are ignored', () async {
    all(stock);
    tool(swift, 'swift');
    expect(await check().warnings(config([swift])), isEmpty);
  });

  test('resolver failures skip the tool', () async {
    all(swift);
    expect(await check().warnings(config([swift])), isEmpty);
  });

  test('missing sysroot skips clang but still checks ld64.lld', () async {
    all(stock);
    all(swift);
    final warnings = await check(sysroot: null).warnings(config([swift]));
    expect(warnings, hasLength(1));
    expect(warnings.single, contains('the ld64.lld `xcross flutter doctor`'));
  });
}

@internal
final class ShadowLocations implements DarwinToolchainLocationsInterface {
  const ShadowLocations();
  @override
  List<String> llvmToolDirectories() => const [];
  @override
  String get clangInstallationHint => 'install clang';
  @override
  String get linkerInstallationHint => 'install lld';
}
