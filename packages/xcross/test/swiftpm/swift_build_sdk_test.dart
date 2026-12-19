// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/composition/native_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_artifact_filesystem.dart';
import 'package:xcross/src/shared/inspect/plist_reader.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_sdk.dart';

void main() {
  test('explains how to replace an incomplete Darwin SDK', () async {
    final temp = await Directory.systemTemp.createTemp('incomplete-sdk');
    addTearDown(() => temp.delete(recursive: true));
    final sdk = p.join(
      temp.path,
      'iPhoneOS.platform',
      'Developer',
      'SDKs',
      'iPhoneOS.sdk',
    );
    await Directory(sdk).create(recursive: true);
    final host = detectPlatformHost();
    final output = p.join(temp.path, 'output');
    Future<void> check(String missing) => expectLater(
      prepareSwiftBuildSdk(
        host: host,
        artifactFileSystem: PosixSwiftPmArtifactFileSystem(host),
        iosSdk: sdk,
        outputDir: output,
        settings: const {},
      ),
      throwsA(
        isA<SwiftPmError>().having(
          (e) => e.message,
          'message',
          allOf(contains(missing), contains('xcross sdk install')),
        ),
      ),
    );
    await check('SDKSettings');
    await File(p.join(sdk, 'SDKSettings.json')).writeAsString('{}');
    await check('Info.plist');
    expect(Directory(output).existsSync(), isFalse);
  });

  for (final name in ['iPhoneOS26.5.sdk', 'iPhoneSimulator26.5.sdk']) {
    test('projects and safely reuses $name', () async {
      final temp = await Directory.systemTemp.createTemp('swift sdk ');
      addTearDown(() => temp.delete(recursive: true));
      final platform = name.replaceFirst('26.5.sdk', '.platform');
      final installed = p.join(
        temp.path,
        'Installed SDK',
        'Platforms',
        platform,
      );
      final source = p.join(installed, 'Developer', 'SDKs', name);
      final output = p.join(temp.path, 'Build directory');
      final system = p.join(source, 'System');
      await Directory(system).create(recursive: true);
      final usr = p.join(installed, 'Developer', 'usr');
      await Directory(usr).create();
      await File(
        p.join(installed, 'Info.plist'),
      ).writeAsString('platform info');
      final original = File(p.join(source, 'SDKSettings.json'));
      final input = jsonEncode({
        'Version': '26.5',
        'DefaultProperties': {'CODE_SIGNING_ALLOWED': 'YES', 'OTHER': 'keep'},
        if (name.startsWith('iPhoneOS'))
          'CustomProperties': {'OTHER': 'custom'},
      });
      await original.writeAsString(input);
      await File(p.join(source, 'SDKStatCaches')).writeAsString('content');
      final host = detectPlatformHost();
      final fs = PosixSwiftPmArtifactFileSystem(host);
      Future<String> prepare({String? path, String signing = 'NO'}) =>
          prepareSwiftBuildSdk(
            host: host,
            artifactFileSystem: fs,
            iosSdk: source,
            outputDir: path ?? output,
            settings: {
              'CODE_SIGNING_ALLOWED': signing,
              'CODE_SIGN_IDENTITY': '',
            },
          );
      final sdk = await prepare();
      final projected = p.join(output, 'Platforms', platform);
      expect(sdk, p.join(projected, 'Developer', 'SDKs', name));
      expect(
        await File(p.join(projected, 'Info.plist')).readAsString(),
        'platform info',
      );
      expect(
        await fs.isAliasTo(p.join(projected, 'Developer', 'usr'), usr),
        isTrue,
      );
      expect(p.isWithin(output, sdk), isTrue);
      expect(await fs.isAliasTo(p.join(sdk, 'System'), system), isTrue);
      expect(
        await File(p.join(sdk, 'SDKStatCaches')).readAsString(),
        'content',
      );
      final json = File(p.join(sdk, 'SDKSettings.json'));
      final plist = File(p.join(sdk, 'SDKSettings.plist'));
      final data = jsonDecode(await json.readAsString()) as Map;
      expect(readPlist(await plist.readAsBytes())?.dictionary, data);
      expect(data['Version'], '26.5');
      for (final key in ['DefaultProperties', 'CustomProperties']) {
        expect(data[key], containsPair('CODE_SIGNING_ALLOWED', 'NO'));
        expect(data[key], containsPair('CODE_SIGN_IDENTITY', ''));
      }
      expect(data['DefaultProperties'], containsPair('OTHER', 'keep'));
      if (name.startsWith('iPhoneOS')) {
        expect(data['CustomProperties'], containsPair('OTHER', 'custom'));
      }
      final modified = json.lastModifiedSync();
      expect(await prepare(), sdk);
      expect(json.lastModifiedSync(), modified);
      expect(await prepare(signing: 'YES'), sdk);
      expect(
        await json.readAsString(),
        contains('"CODE_SIGNING_ALLOWED":"YES"'),
      );
      await expectLater(
        prepare(path: p.join(system, 'unsafe')),
        throwsA(isA<FileSystemException>()),
      );
      expect(Directory(p.join(system, 'unsafe')).existsSync(), isFalse);
      await json.delete();
      await Link(json.path).create(original.path);
      await expectLater(prepare(), throwsA(isA<FileSystemException>()));
      await Directory(sdk).delete(recursive: true);
      await Link(sdk).create(source);
      await expectLater(prepare(), throwsA(isA<FileSystemException>()));
      expect(await original.readAsString(), input);
      expect(File(p.join(source, 'SDKSettings.plist')).existsSync(), isFalse);
    }, skip: Platform.isWindows ? 'POSIX symlink safety' : null);
  }
}
