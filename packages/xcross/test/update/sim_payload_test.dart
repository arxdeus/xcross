// studio: 050 — the simulator inside the engine bundle (P7-S-1, P7-S-10):
// its manifest check, the release payload with libexec/sim, the bundle step,
// and the folder swap of the updater. Runs on the host's own paths (Windows
// and POSIX).
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/download/download.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process_models.dart';
import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/windows/update/windows_update_policy.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/sim/sim_locator.dart';
import 'package:xcross/src/shared/update/install_layout.dart';
import 'package:xcross/src/shared/update/internal/file_swap.dart';
import 'package:xcross/src/shared/update/internal/release_payload.dart';
import 'package:xcross/src/shared/update/self_update.dart';
import 'package:xcross/src/shared/update/sim_payload.dart';
import 'package:xcross/src/shared/update/update_host_policy.dart';

import '../../tool/build_xcross.dart';
import '../host_operations_fixtures.dart';

PlatformHostInterface _host() =>
    Platform.isWindows ? WindowsHost() : LinuxHost();

/// A payload as the simulator's payload step makes it: two programs, a guest
/// library, a licence and the manifest.
const _files = {
  'sim-window2.exe': 'window',
  'engine/build/engrun.exe': 'engine',
  'engine/guestroot/usr/lib/libSystem.B.dylib': 'guest',
  'licenses/README.md': 'notices',
};

String _manifest(Map<String, String> files, {String version = 'test-1'}) =>
    jsonEncode({
      'format': 1,
      'name': 'xcross-simulator',
      'version': version,
      'files': [
        for (final MapEntry(:key, :value) in files.entries)
          {
            'path': key,
            'size': utf8.encode(value).length,
            'sha256': sha256.convert(utf8.encode(value)).toString(),
          },
      ],
    });

void _write(String root, Map<String, String> files, {String? manifest}) {
  for (final MapEntry(:key, :value) in files.entries) {
    File(p.joinAll([root, ...key.split('/')]))
      ..createSync(recursive: true)
      ..writeAsStringSync(value);
  }
  File(
    p.join(root, SimPayload.manifestName),
  ).writeAsStringSync(manifest ?? _manifest(files));
}

List<int> _zip(Map<String, String> entries) {
  final archive = Archive();
  for (final MapEntry(:key, :value) in entries.entries) {
    archive.add(ArchiveFile.bytes(key, utf8.encode(value)));
  }
  return ZipEncoder().encodeBytes(archive);
}

Map<String, String> _bundleEntries({
  Map<String, String> sim = _files,
  String? manifest,
}) => {
  'bin/xcross.exe': 'binary',
  'lib/sysv_abi_bridge.dll': 'library',
  for (final MapEntry(:key, :value) in sim.entries) 'libexec/sim/$key': value,
  'libexec/sim/${SimPayload.manifestName}': manifest ?? _manifest(sim),
};

/// Folder operations on the real file system, with a switch that makes
/// Windows' "a running program keeps its folder" happen on any host.
@internal
final class FixtureTreeOperations
    implements FileSwapOperations, TreeSwapOperations {
  String? busy;

  @override
  Future<bool> exists(String path) async => File(path).existsSync();
  @override
  Future<void> copy(String source, String target) async =>
      File(source).copySync(target);
  @override
  Future<void> move(String source, String target) async =>
      File(source).renameSync(target);
  @override
  Future<void> delete(String path) async => File(path).deleteSync();
  @override
  Future<bool> treeExists(String path) async => Directory(path).existsSync();
  @override
  Future<void> copyTree(String source, String target) async {
    for (final entity in Directory(source).listSync(recursive: true)) {
      final destination = p.join(target, p.relative(entity.path, from: source));
      if (entity is File) {
        File(destination).parent.createSync(recursive: true);
        entity.copySync(destination);
      }
    }
    Directory(target).createSync(recursive: true);
  }

  @override
  Future<void> moveTree(String source, String target) async {
    if (source == busy) {
      throw FileSystemException(
        'Access is denied',
        source,
        const OSError('Access is denied', 5),
      );
    }
    Directory(source).renameSync(target);
  }

  @override
  Future<void> deleteTree(String path) async =>
      Directory(path).deleteSync(recursive: true);
}

void main() {
  late Directory sandbox;

  setUp(() => sandbox = Directory.systemTemp.createTempSync('xcross-sim-'));
  tearDown(() => sandbox.deleteSync(recursive: true));

  _selfUpdateOnWindows();

  group('manifest check', () {
    test('P7-S-10 a payload that matches its manifest has no problems', () {
      final host = _host();
      _write(sandbox.path, _files);
      expect(
        SimPayload.problems(host.fileSystem, host.paths.context, sandbox.path),
        isEmpty,
      );
      final manifest = SimPayload.verify(
        host.fileSystem,
        host.paths.context,
        sandbox.path,
        label: 'test',
      );
      expect(manifest.version, 'test-1');
      expect(manifest.files, hasLength(4));
    });

    test('P7-S-10 a changed byte, a missing file and an unlisted file are '
        'each named', () {
      final host = _host();
      _write(sandbox.path, _files);
      File(
        p.join(sandbox.path, 'engine', 'build', 'engrun.exe'),
      ).writeAsStringSync('enginE');
      File(
        p.joinAll([
          sandbox.path,
          'engine',
          'guestroot',
          'usr',
          'lib',
          'libSystem.B.dylib',
        ]),
      ).deleteSync();
      File(
          p.joinAll([
            sandbox.path,
            'engine',
            'guestroot',
            'xsim',
            'Demo.app',
            'App',
          ]),
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('test app');
      final problems = SimPayload.problems(
        host.fileSystem,
        host.paths.context,
        sandbox.path,
      );
      expect(problems, [
        'SHA-256 of engine/build/engrun.exe does not match the manifest',
        'missing engine/guestroot/usr/lib/libSystem.B.dylib',
        'engine/guestroot/xsim/Demo.app/App is not in the manifest',
      ]);
      expect(
        () => SimPayload.verify(
          host.fileSystem,
          host.paths.context,
          sandbox.path,
          label: 'xcross-windows-x64.zip',
        ),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            startsWith(
              'the simulator payload of xcross-windows-x64.zip is damaged',
            ),
          ),
        ),
      );
    });

    test('a payload without a manifest, or without the two programs, is '
        'refused', () {
      final host = _host();
      for (final name in _files.keys) {
        File(p.joinAll([sandbox.path, ...name.split('/')]))
          ..createSync(recursive: true)
          ..writeAsStringSync('x');
      }
      expect(
        SimPayload.problems(host.fileSystem, host.paths.context, sandbox.path),
        ['the simulator payload has no sim-manifest.json'],
      );
      final noEngine = Map.of(_files)..remove('engine/build/engrun.exe');
      _write(sandbox.path, noEngine);
      File(p.join(sandbox.path, 'engine', 'build', 'engrun.exe')).deleteSync();
      expect(
        SimPayload.problems(host.fileSystem, host.paths.context, sandbox.path),
        ['the manifest lacks engine/build/engrun.exe'],
      );
    });

    test('a manifest that names a path outside the folder, twice, or with a '
        'bad digest is refused', () {
      String entry(String path, {String digest = ''}) => jsonEncode({
        'format': 1,
        'files': [
          {
            'path': path,
            'size': 1,
            'sha256': digest.isEmpty ? 'a' * 64 : digest,
          },
        ],
      });
      for (final bad in [
        '../evil.exe',
        r'C:\evil.exe',
        '/etc/passwd',
        'a/../../b',
      ]) {
        expect(
          () => SimPayload.parse(entry(bad)),
          throwsA(
            isA<XcrossError>().having(
              (e) => e.message,
              'message',
              contains('unsafe path'),
            ),
          ),
          reason: bad,
        );
      }
      expect(
        () => SimPayload.parse(entry('a.exe', digest: 'xyz')),
        throwsA(isA<XcrossError>()),
      );
      expect(
        () => SimPayload.parse(
          jsonEncode({
            'format': 1,
            'files': [
              {'path': 'a', 'size': 1, 'sha256': 'a' * 64},
              {'path': 'A', 'size': 1, 'sha256': 'a' * 64},
            ],
          }),
        ),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('more than once'),
          ),
        ),
      );
      expect(() => SimPayload.parse('<html>'), throwsA(isA<XcrossError>()));
      expect(
        () => SimPayload.parse('{"format":2,"files":[]}'),
        throwsA(isA<XcrossError>()),
      );
    });
  });

  group('release payload', () {
    Future<void> extract(List<int> bytes) => ReleasePayload(_host()).extract(
      bytes: bytes,
      asset: 'xcross-windows-x64.zip',
      destination: sandbox.path,
      executableName: 'xcross.exe',
    );

    test('P7-S-1 a release zip with libexec/sim unpacks it and checks it '
        'against its manifest', () async {
      await extract(_zip(_bundleEntries()));
      expect(
        File(
          p.join(
            sandbox.path,
            'libexec',
            'sim',
            'engine',
            'build',
            'engrun.exe',
          ),
        ).readAsStringSync(),
        'engine',
      );
    });

    test('P7-S-1 a release zip without libexec has no simulator and is still '
        'a usable bundle', () async {
      await extract(
        _zip({'bin/xcross.exe': 'binary', 'lib/sysv_abi_bridge.dll': 'lib'}),
      );
      expect(Directory(p.join(sandbox.path, 'libexec')).existsSync(), isFalse);
    });

    test('a release whose simulator file does not match its checksum is '
        'refused before anything is installed', () async {
      final sim = Map.of(_files);
      final manifest = _manifest(sim);
      sim['engine/guestroot/usr/lib/libSystem.B.dylib'] = 'tampered';
      await expectLater(
        extract(_zip(_bundleEntries(sim: sim, manifest: manifest))),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('xcross-windows-x64.zip is damaged'),
              contains('libSystem.B.dylib'),
            ),
          ),
        ),
      );
    });

    test('a release with a simulator file the manifest does not list, or a '
        'libexec entry beside sim/, is refused', () async {
      final entries = _bundleEntries()
        ..['libexec/sim/engine/guestroot/xsim/tests/libxg_test.dylib'] = 't';
      await expectLater(
        extract(_zip(entries)),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('libxg_test.dylib is not in the manifest'),
          ),
        ),
      );
      sandbox
        ..deleteSync(recursive: true)
        ..createSync();
      await expectLater(
        extract(_zip(_bundleEntries()..['libexec/other/tool.exe'] = 'x')),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('something other than sim/'),
          ),
        ),
      );
    });
  });

  group('bundle step', () {
    test('T-M2-215 build_xcross puts a checked payload at libexec/sim and its '
        'licences in THIRD_PARTY_LICENSES/simulator', () async {
      final payload = p.join(sandbox.path, 'payload');
      final bundle = p.join(sandbox.path, 'bundle');
      _write(payload, _files);
      // An old simulator of an earlier build goes.
      File(p.join(bundle, 'libexec', 'sim', 'old.txt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('old');
      final manifest = await bundleSimPayload(
        host: _host(),
        payload: payload,
        bundleRoot: bundle,
        output: fixtureSink(),
      );
      expect(manifest.version, 'test-1');
      expect(
        File(p.join(bundle, 'libexec', 'sim', 'sim-window2.exe')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(bundle, 'libexec', 'sim', 'old.txt')).existsSync(),
        isFalse,
      );
      expect(
        File(
          p.join(bundle, 'THIRD_PARTY_LICENSES', 'simulator', 'README.md'),
        ).readAsStringSync(),
        'notices',
      );
      final host = _host();
      expect(
        SimPayload.problems(
          host.fileSystem,
          host.paths.context,
          p.join(bundle, 'libexec', 'sim'),
        ),
        isEmpty,
      );
      // The CLI of that bundle finds it with no head named.
      final install = SimLocator(
        fileSystem: host.fileSystem,
        paths: host.paths.context,
        environment: const {},
        executable: p.join(bundle, 'bin', 'xcross.exe'),
        supported: true,
      ).locate();
      expect(install.layout, 'bundle');
      expect(
        install.window,
        p.join(bundle, 'libexec', 'sim', 'sim-window2.exe'),
      );
    });

    test('a payload that does not match its manifest is not bundled', () async {
      final payload = p.join(sandbox.path, 'payload');
      final bundle = p.join(sandbox.path, 'bundle');
      _write(payload, _files);
      File(p.join(payload, 'sim-window2.exe')).writeAsStringSync('wINDOW');
      await expectLater(
        bundleSimPayload(
          host: _host(),
          payload: payload,
          bundleRoot: bundle,
          output: fixtureSink(),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('SHA-256 of sim-window2.exe'),
          ),
        ),
      );
      expect(Directory(p.join(bundle, 'libexec')).existsSync(), isFalse);
    });
  });

  group('folder swap of the updater', () {
    late String libexec;
    late String target;
    late String incoming;

    setUp(() {
      libexec = p.join(sandbox.path, 'libexec');
      target = p.join(libexec, 'sim');
      incoming = p.join(sandbox.path, 'new-sim');
      _write(target, {'sim-window2.exe': 'old window', 'old.txt': 'old'});
      _write(incoming, _files);
    });

    test('P7-S-10 the installed simulator is replaced as a whole and the old '
        'one goes', () async {
      final swap = FileSwap(
        operations: FixtureTreeOperations(),
        log: fixtureLog(),
      );
      await swap.replaceTree(source: incoming, target: target);
      expect(
        File(p.join(target, 'sim-window2.exe')).readAsStringSync(),
        'window',
      );
      expect(File(p.join(target, 'old.txt')).existsSync(), isFalse);
      await swap.discardBackups();
      expect(Directory(libexec).listSync().map((e) => p.basename(e.path)), [
        'sim',
      ]);
    });

    test('a rollback puts the old simulator back', () async {
      final swap = FileSwap(
        operations: FixtureTreeOperations(),
        log: fixtureLog(),
      );
      await swap.replaceTree(source: incoming, target: target);
      await swap.rollback();
      expect(
        File(p.join(target, 'sim-window2.exe')).readAsStringSync(),
        'old window',
      );
      expect(File(p.join(target, 'old.txt')).existsSync(), isTrue);
    });

    test('a running simulator stops the update with a plain sentence and '
        'leaves it untouched', () async {
      final trees = FixtureTreeOperations()..busy = target;
      final swap = FileSwap(operations: trees, log: fixtureLog());
      await expectLater(
        swap.replaceTree(source: incoming, target: target),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('is in use'),
              contains('Close the simulator window'),
            ),
          ),
        ),
      );
      expect(
        File(p.join(target, 'sim-window2.exe')).readAsStringSync(),
        'old window',
      );
      expect(Directory(libexec).listSync().map((e) => p.basename(e.path)), [
        'sim',
      ], reason: 'the staged copy is removed again');
    });

    test('a release without a simulator removes the old one; a rollback '
        'restores it', () async {
      final swap = FileSwap(
        operations: FixtureTreeOperations(),
        log: fixtureLog(),
      );
      await swap.removeTree(target);
      expect(Directory(target).existsSync(), isFalse);
      await swap.rollback();
      expect(File(p.join(target, 'old.txt')).existsSync(), isTrue);
    });

    test(
      'hosts without folder operations refuse a simulator payload',
      () async {
        final swap = FileSwap(
          operations: FixtureFileOnlyOperations(),
          log: fixtureLog(),
        );
        expect(swap.supportsTrees, isFalse);
        await expectLater(
          swap.replaceTree(source: incoming, target: target),
          throwsA(isA<XcrossError>()),
        );
      },
    );

    test('the sweep leaves a fresh parked folder (an update may still need '
        "it) and other tools' folders alone", () {
      final fresh = Directory(p.join(libexec, '.sim.old-456'))..createSync();
      final other = Directory(p.join(libexec, '.tool.old-789'))..createSync();
      StaleBackupCleaner(
        fileSystem: _host().fileSystem,
        paths: _host().paths.context,
      ).sweepTrees([libexec, p.join(sandbox.path, 'no-libexec-here')]);
      expect(fresh.existsSync(), isTrue, reason: 'younger than ten minutes');
      expect(other.existsSync(), isTrue, reason: 'not a simulator folder');
      expect(Directory(target).existsSync(), isTrue);
    });

    test(
      'P7-S-10 Windows: the real operations swap the folder, and Windows '
      'refuses while a file inside is open',
      testOn: 'windows',
      () async {
        final host = WindowsHost();
        final swap = FileSwap(
          operations: WindowsFileSwapOperations(host),
          log: fixtureLog(),
        );
        final held = File(p.join(target, 'old.txt')).openSync();
        try {
          await expectLater(
            swap.replaceTree(source: incoming, target: target),
            throwsA(
              isA<XcrossError>().having(
                (e) => e.message,
                'message',
                contains('is in use'),
              ),
            ),
          );
        } finally {
          held.closeSync();
        }
        await swap.replaceTree(source: incoming, target: target);
        await swap.discardBackups();
        expect(
          SimPayload.problems(host.fileSystem, host.paths.context, target),
          isEmpty,
        );
      },
    );
  });
}

/// `xcross update` on Windows with real files (P7-S-10): the bundle's pinned
/// simulator replaces the installed one with the executable and libraries.
void _selfUpdateOnWindows() {
  group('self update (Windows)', testOn: 'windows', () {
    late Directory root;
    late Directory prefix;
    late Directory bundle;
    late InstallLayout layout;

    SelfUpdate updater({int verifyExit = 0}) {
      final host = WindowsHost();
      final runner = fixtureRunner(host, log: fixtureLog());
      return SelfUpdate(
        host: host,
        runner: runner,
        policy: WindowsUpdatePolicy(host, FixturePrivileges()),
        downloader: Downloader(
          createClient: () => throw StateError('unexpected download'),
          log: runner.log,
        ),
        verifyProcess:
            ({
              required executable,
              required arguments,
              required environment,
              required timeout,
            }) async => CapturedProcess(
              verifyExit,
              'xcross 1.2.3 (unreleased build)\n',
              '',
            ),
      );
    }

    void put(Directory base, Map<String, String> files) {
      for (final MapEntry(:key, :value) in files.entries) {
        File(p.joinAll([base.path, ...key.split('/')]))
          ..createSync(recursive: true)
          ..writeAsStringSync(value);
      }
    }

    setUp(() {
      root = Directory.systemTemp.createTempSync('xcross-sim-update-');
      prefix = Directory(p.join(root.path, 'install'));
      bundle = Directory(p.join(root.path, 'bundle'));
      put(prefix, {
        'bin/xcross.exe': 'old xcross',
        'bin/xcrun.exe': 'old xcrun',
        'lib/sysv_abi_bridge.dll': 'old library',
      });
      _write(p.join(prefix.path, 'libexec', 'sim'), {
        'sim-window2.exe': 'old window',
        'engine/build/engrun.exe': 'old engine',
      });
      put(bundle, {
        'bin/xcross.exe': 'new xcross',
        'bin/xcrun.exe': 'new xcrun',
        'lib/sysv_abi_bridge.dll': 'new library',
      });
      layout = InstallLayout(
        host: WindowsHost(),
        binaryPath: p.join(prefix.path, 'bin', 'xcross.exe'),
        binDir: p.join(prefix.path, 'bin'),
        libDir: p.join(prefix.path, 'lib'),
      );
    });
    tearDown(() => root.deleteSync(recursive: true));

    String read(String relative) => File(
      p.joinAll([prefix.path, ...relative.split('/')]),
    ).readAsStringSync();

    test('P7-S-10 the release simulator replaces the installed one', () async {
      _write(p.join(bundle.path, 'libexec', 'sim'), _files);
      await updater().installBundle(
        bundleRoot: bundle,
        layout: layout,
        label: 'fixture',
      );
      expect(read('bin/xcross.exe'), 'new xcross');
      expect(read('libexec/sim/sim-window2.exe'), 'window');
      final host = WindowsHost();
      expect(
        SimPayload.problems(
          host.fileSystem,
          host.paths.context,
          p.join(layout.libexecDir, 'sim'),
        ),
        isEmpty,
      );
    });

    test('a failed verification restores the old simulator with the old '
        'executable', () async {
      _write(p.join(bundle.path, 'libexec', 'sim'), _files);
      await expectLater(
        updater(
          verifyExit: 37,
        ).installBundle(bundleRoot: bundle, layout: layout, label: 'fixture'),
        throwsA(isA<XcrossError>()),
      );
      expect(read('bin/xcross.exe'), 'old xcross');
      expect(read('libexec/sim/sim-window2.exe'), 'old window');
    });

    test(
      'a running simulator stops the update before any file changed',
      () async {
        _write(p.join(bundle.path, 'libexec', 'sim'), _files);
        final held = File(
          p.join(prefix.path, 'libexec', 'sim', 'sim-window2.exe'),
        ).openSync();
        try {
          await expectLater(
            updater().installBundle(
              bundleRoot: bundle,
              layout: layout,
              label: 'fixture',
            ),
            throwsA(
              isA<XcrossError>().having(
                (e) => e.message,
                'message',
                contains('Close the simulator window'),
              ),
            ),
          );
        } finally {
          held.closeSync();
        }
        expect(read('bin/xcross.exe'), 'old xcross');
        expect(read('lib/sysv_abi_bridge.dll'), 'old library');
        expect(read('libexec/sim/sim-window2.exe'), 'old window');
      },
    );

    test('a release without a simulator removes the old one (it would not '
        'match the new engine)', () async {
      await updater().installBundle(
        bundleRoot: bundle,
        layout: layout,
        label: 'fixture',
      );
      expect(read('bin/xcross.exe'), 'new xcross');
      expect(Directory(p.join(layout.libexecDir, 'sim')).existsSync(), isFalse);
    });
  });
}

@internal
final class FixtureFileOnlyOperations implements FileSwapOperations {
  @override
  Future<bool> exists(String path) async => File(path).existsSync();
  @override
  Future<void> copy(String source, String target) async {}
  @override
  Future<void> move(String source, String target) async {}
  @override
  Future<void> delete(String path) async {}
}
