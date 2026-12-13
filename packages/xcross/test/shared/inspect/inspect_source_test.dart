// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/inspect/inspect_failure.dart';
import 'package:xcross/src/shared/inspect/inspect_report.dart';
import 'package:xcross/src/shared/inspect/inspect_source.dart';

import '../../support/fixture_builder.dart';
import '../../support/test_file_system.dart';

void main() {
  late Directory temp;
  const fs = IoFileSystem();

  setUp(() => temp = Directory.systemTemp.createTempSync('inspect_source_'));
  tearDown(() => temp.deleteSync(recursive: true));

  Matcher failsWith(String code) =>
      throwsA(isA<InspectFailure>().having((f) => f.code, 'code', code));

  String writeFile(String name, List<int> bytes) {
    final file = File('${temp.path}/$name')..writeAsBytesSync(bytes);
    return file.path;
  }

  test('reads an IPA: bundle path, sorted entries, hash and size', () {
    for (final compress in [false, true]) {
      final path = unsignedV209().writeIpa(temp, 'app.ipa', compress: compress);
      final source = InspectSource.open(fs, path);
      try {
        expect(source.kind, InputKind.ipa);
        expect(source.name, 'app.ipa');
        expect(source.bundlePath, 'Payload/Runner.app');
        expect(source.files, contains('Frameworks/App.framework/App'));
        expect(source.files, [...source.files]..sort());
        expect(source.hasDirectory('Frameworks/App.framework'), isTrue);
        expect(source.hasFile('Info.plist'), isTrue);
        expect(source.sizeBytes, File(path).lengthSync());
        expect(source.sha256Hex, matches(RegExp(r'^[0-9a-f]{64}$')));
        expect(source.read('Runner'), unsignedV209().files['Runner']);
        expect(source.read('missing'), isNull);
      } finally {
        source.close();
      }
    }
  });

  test(r'reads a .app directory, also through a \\?\ long path', () {
    final path = adhocPush().writeApp(temp, directoryName: 'My.app');
    for (final longPaths in [false, true]) {
      final source = InspectSource.open(
        IoFileSystem(longPathPrefix: longPaths),
        path,
      );
      expect(source.kind, InputKind.app);
      expect(source.name, 'My.app');
      expect(source.bundlePath, '.');
      expect(source.sizeBytes, isNull);
      expect(source.sha256Hex, isNull);
      expect(source.files, contains('_CodeSignature/CodeResources'));
      expect(source.hasDirectory('_CodeSignature'), isTrue);
      expect(source.sizeOf('LaunchImage.png'), fakePng.length);
      expect(source.read('LaunchImage.png'), fakePng);
      source.close();
    }
  });

  test('fatal errors use stable codes', () {
    expect(
      () => InspectSource.open(fs, '${temp.path}/missing.ipa'),
      failsWith('inspect.input_not_found'),
    );
    expect(
      () => InspectSource.open(fs, writeFile('notes.txt', [1, 2])),
      failsWith('inspect.unsupported_input'),
    );
    expect(
      () => InspectSource.open(fs, writeFile('bad.ipa', [1, 2, 3, 4])),
      failsWith('inspect.corrupt_archive'),
    );
    expect(
      () => InspectSource.open(
        fs,
        writeFile(
          'empty.ipa',
          encodeZip({
            'Payload/readme.txt': Uint8List.fromList([1]),
          }),
        ),
      ),
      failsWith('inspect.no_app'),
    );
    expect(
      () => InspectSource.open(
        fs,
        writeFile(
          'two.ipa',
          encodeZip({
            'Payload/A.app/Info.plist': Uint8List.fromList([1]),
            'Payload/B.app/Info.plist': Uint8List.fromList([1]),
          }),
        ),
      ),
      failsWith('inspect.multiple_apps'),
    );
    final directory = Directory('${temp.path}/folder')..createSync();
    expect(
      () => InspectSource.open(fs, directory.path),
      failsWith('inspect.unsupported_input'),
    );
  });

  test(
    'symlinks inside a .app directory are skipped and listed',
    () {
      final path = adhocPush().writeApp(temp, directoryName: 'Link.app');
      Link('$path/Alias.png').createSync('$path/LaunchImage.png');
      final source = InspectSource.open(fs, path);
      expect(source.skippedSymlinks, ['Alias.png']);
      expect(source.hasFile('Alias.png'), isFalse);
    },
    skip: Platform.isWindows
        ? 'creating symlinks on Windows needs Developer Mode or admin rights'
        : false,
  );

  test('basenameOf handles both separators and trailing separators', () {
    expect(basenameOf(r'C:\a\b\App.ipa'), 'App.ipa');
    expect(basenameOf('/a/b/Runner.app/'), 'Runner.app');
    expect(basenameOf('Runner.app'), 'Runner.app');
  });

  test('enforces bounded zip inflation cap', () {
    final compressible = Uint8List(64 * 1024); // compresses to a few hundred B
    final path = writeFile(
      'bomb.ipa',
      encodeZip({
        'Payload/Runner.app/Info.plist': compressible,
      }, compress: true),
    );
    final source = InspectSource.open(fs, path, maxEntryBytes: 1024);
    try {
      expect(() => source.read('Info.plist'), throwsFormatException);
    } finally {
      source.close();
    }

    // Verify stream-level guard even if archive metadata lies about size.
    final stream = BoundedOutputMemoryStream(16);
    stream.writeBytes(Uint8List.fromList([1, 2, 3, 4]));
    expect(() => stream.writeBackReference(4, 13), throwsFormatException);
    expect(() => stream.reserve(17), throwsFormatException);
  });

  test('rejects unsafe zip entry paths and normalizes dot segments', () {
    for (final badPath in [
      'Payload/Runner.app/../Other.app/Info.plist',
      'Payload/Runner.app/C:foo',
      '/Payload/Runner.app/Info.plist',
    ]) {
      final path = writeFile(
        'bad_${badPath.hashCode}.ipa',
        encodeZip({
          badPath: Uint8List.fromList([1]),
        }),
      );
      expect(
        () => InspectSource.open(fs, path),
        failsWith('inspect.corrupt_archive'),
        reason: 'should reject $badPath',
      );
    }

    // ZipEncoder normalizes `\` to `/`, so patch raw zip header bytes to test
    // an archive that literally stores a backslash in the entry name.
    final backslashZip = Uint8List.fromList(
      encodeZip({
        'Payload/Runner.app/bad_bs_name': Uint8List.fromList([1]),
      }),
    );
    const placeholder = 'bad_bs_name';
    for (var i = 0; i <= backslashZip.length - placeholder.length; i++) {
      var match = true;
      for (var j = 0; j < placeholder.length; j++) {
        if (backslashZip[i + j] != placeholder.codeUnitAt(j)) {
          match = false;
          break;
        }
      }
      if (match) backslashZip[i + 3] = 0x5c; // `\`
    }
    final backslashPath = writeFile('bad_backslash.ipa', backslashZip);
    expect(
      () => InspectSource.open(fs, backslashPath),
      failsWith('inspect.corrupt_archive'),
      reason: 'should reject literal backslash in zip entry name',
    );

    final dottedPath = writeFile(
      'dotted.ipa',
      encodeZip({
        'Payload/Runner.APP/./Info.plist': Uint8List.fromList([1, 2, 3]),
      }),
    );
    final source = InspectSource.open(fs, dottedPath);
    try {
      expect(source.bundlePath, 'Payload/Runner.APP');
      expect(source.files, ['Info.plist']);
      expect(source.read('Info.plist'), Uint8List.fromList([1, 2, 3]));
    } finally {
      source.close();
    }
  });

  test('symlinks inside an IPA are skipped and listed', () {
    final archive = Archive()
      ..add(
        ArchiveFile.noCompress(
          'Payload/Runner.app/Info.plist',
          1,
          Uint8List.fromList([1]),
        ),
      )
      ..add(
        ArchiveFile.symlink('Payload/Runner.app/Alias.png', 'LaunchImage.png'),
      );
    final path = writeFile(
      'symlink.ipa',
      ZipEncoder().encodeBytes(archive, modified: fixedTime),
    );
    final source = InspectSource.open(fs, path);
    try {
      expect(source.skippedSymlinks, ['Alias.png']);
      expect(source.hasFile('Alias.png'), isFalse);
      expect(source.read('Alias.png'), isNull);
    } finally {
      source.close();
    }
  });

  test('wraps FileSystemException into InspectFailure', () {
    final throwingFs = ThrowingFileSystem();
    expect(
      () => InspectSource.open(throwingFs, '/locked/app.ipa'),
      failsWith('inspect.input_not_found'),
    );
  });
}

@internal
final class ThrowingFileSystem implements HostFileSystemInterface {
  @override
  File file(String path) => ThrowingFile(path);

  @override
  Directory directory(String path) => ThrowingDirectory(path);

  @override
  Link link(String path) => throw UnimplementedError();

  @override
  void makeExecutable(String path) {}

  @override
  void setPermissions(String path, int mode) {}

  @override
  Future<void> createArchiveLink(String destination, String target) =>
      throw UnimplementedError();
}

@internal
final class ThrowingFile implements File {
  ThrowingFile(this.path);

  @override
  final String path;

  @override
  bool existsSync() => throw const FileSystemException('permission denied');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

@internal
final class ThrowingDirectory implements Directory {
  ThrowingDirectory(this.path);

  @override
  final String path;

  @override
  bool existsSync() => throw const FileSystemException('permission denied');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
