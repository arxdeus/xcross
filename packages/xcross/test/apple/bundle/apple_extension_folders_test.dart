// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/bundle/apple_extension_folders.dart';

import '../support/native_test_file_system.dart';

void main() {
  test('ExtensionKit extensions go in Extensions, the rest in PlugIns', () {
    expect(
      AppleExtensionFolders.forProductType(
        'com.apple.product-type.extensionkit-extension',
      ),
      'Extensions',
    );
    for (final type in [
      'com.apple.product-type.app-extension',
      'com.apple.product-type.app-extension.messages',
      null,
    ]) {
      expect(AppleExtensionFolders.forProductType(type), 'PlugIns');
    }
  });

  test('appexPaths lists both folders, PlugIns first, sorted', () {
    final root = Directory.systemTemp.createTempSync('xcross-ext-folders-');
    addTearDown(() => root.deleteSync(recursive: true));
    final app = p.join(root.path, 'Demo.app');
    for (final dir in [
      'PlugIns/Widget.appex',
      'PlugIns/Share.appex',
      'Extensions/Report.appex',
      'Extensions/NotAnExtension',
    ]) {
      Directory(p.join(app, dir)).createSync(recursive: true);
    }

    expect(
      AppleExtensionFolders.appexPaths(
        const NativeTestFileSystem(),
        p.context,
        app,
      ),
      [
        p.join(app, 'PlugIns', 'Share.appex'),
        p.join(app, 'PlugIns', 'Widget.appex'),
        p.join(app, 'Extensions', 'Report.appex'),
      ],
    );
    expect(
      AppleExtensionFolders.appexPaths(
        const NativeTestFileSystem(),
        p.context,
        p.join(root.path, 'Empty.app'),
      ),
      isEmpty,
    );
  });
}
