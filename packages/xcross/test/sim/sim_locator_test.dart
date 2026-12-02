// studio: 050 — the development locator of the simulator (T-M2-061): a head
// named by --sim-home or XCROSS_SIM_HOME, then the planned bundle place.
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/sim/sim_locator.dart';

void main() {
  late Directory root;
  final files = IoTestFileSystem();

  setUp(() => root = Directory.systemTemp.createTempSync('sim_locator_'));
  tearDown(() => root.deleteSync(recursive: true));

  /// [relative] written with backslashes, on any host.
  String at(String relative) => p.joinAll([root.path, ...relative.split(r'\')]);

  void touch(String relative) => File(at(relative))
    ..createSync(recursive: true)
    ..writeAsStringSync('x');

  SimLocator locator({
    Map<String, String> environment = const {},
    String? option,
    bool supported = true,
    String? executable,
  }) => SimLocator(
    fileSystem: files,
    paths: p.context,
    environment: environment,
    executable: executable ?? at(r'xcross\bin\xcross.exe'),
    supported: supported,
    homeOption: option,
  );

  test('T-M2-061 a prototype head named by XCROSS_SIM_HOME is found '
      '(shell, target, release layout)', () {
    touch(r'head\shell\target\release\sim-window2.exe');
    touch(r'head\engine\build\engrun.exe');
    final install = locator(
      environment: {'XCROSS_SIM_HOME': p.join(root.path, 'head')},
    ).locate();
    expect(install.layout, 'prototype');
    expect(install.window, at(r'head\shell\target\release\sim-window2.exe'));
  });

  test('T-M2-061 --sim-home wins over XCROSS_SIM_HOME; a flat copy works '
      'too', () {
    touch(r'flat\sim-window2.exe');
    touch(r'flat\engine\build\engrun.exe');
    final install = locator(
      environment: {'XCROSS_SIM_HOME': p.join(root.path, 'nothing')},
      option: p.join(root.path, 'flat'),
    ).locate();
    expect(install.window, at(r'flat\sim-window2.exe'));
  });

  test('T-M2-061 a head without the engine program is refused with one '
      'sentence and one action', () {
    touch(r'head\shell\target\release\sim-window2.exe');
    expect(
      () => locator(option: p.join(root.path, 'head')).locate(),
      throwsA(
        isA<SimUnavailable>()
            .having((e) => e.code, 'code', 'sim.not_installed')
            .having((e) => e.action, 'action', contains('engrun.exe')),
      ),
    );
  });

  test('T-M2-061 the bundle place libexec/sim is looked at when nothing is '
      'named; an engine without it says so', () {
    expect(
      () => locator().locate(),
      throwsA(
        isA<SimUnavailable>().having(
          (e) => e.sentence,
          'sentence',
          'This engine does not have the simulator inside it yet.',
        ),
      ),
    );
    touch(r'xcross\libexec\sim\sim-window2.exe');
    touch(r'xcross\libexec\sim\engine\build\engrun.exe');
    final install = locator().locate();
    expect(install.layout, 'bundle');
    expect(install.home, at(r'xcross\libexec\sim'));
  });

  test('a host other than Windows gets a plain refusal', () {
    expect(
      () => locator(supported: false).locate(),
      throwsA(
        isA<SimUnavailable>().having(
          (e) => e.message,
          'message',
          '[sim.host_unsupported] The simulator runs on Windows for now.\n'
              'hint: Use a Windows PC, or run on a connected iPhone without '
              '--sim.',
        ),
      ),
    );
  });

  test('the data folder: option, then XCROSS_SIM_DATA, then the cache', () {
    final cache = p.join(root.path, 'cache');
    expect(
      locator().dataFolder(cacheRoot: cache),
      p.join(cache, 'xcross', 'sim'),
    );
    expect(
      locator(
        environment: {'XCROSS_SIM_DATA': p.join(root.path, 'd1')},
      ).dataFolder(cacheRoot: cache),
      p.join(root.path, 'd1'),
    );
    expect(
      locator(
        environment: {'XCROSS_SIM_DATA': p.join(root.path, 'd1')},
      ).dataFolder(cacheRoot: cache, option: p.join(root.path, 'd2')),
      p.join(root.path, 'd2'),
    );
    expect(
      locator(environment: {'XCROSS_SIM_BACKGROUND': '1'}).background,
      isTrue,
    );
    expect(locator().background, isFalse);
  });
}

/// The real file system of this PC (the temporary folder of the test).
@internal
final class IoTestFileSystem implements HostFileSystemInterface {
  @override
  File file(String path) => File(path);

  @override
  Directory directory(String path) => Directory(path);

  @override
  Link link(String path) => Link(path);

  @override
  void makeExecutable(String path) {}

  @override
  void setPermissions(String path, int mode) {}

  @override
  Future<void> createArchiveLink(String destination, String target) async {}
}
