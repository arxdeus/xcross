// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/compose/swift/swift_host_paths.dart';

import '../apple/support/native_test_file_system.dart';

void main() {
  const root = '/work/proj';
  final iosApp = p.join(root, 'iosApp');
  bool host(String relative) =>
      isSwiftHostSource(p.join(root, relative), hostDirectory: iosApp);

  test('accepts Swift sources of the iosApp host', () {
    expect(host('iosApp/App.swift'), isTrue);
    expect(host('iosApp/KmpSwiftApp/Views/ContentView.swift'), isTrue);
  });

  test('rejects previews, test targets and dependency checkouts', () {
    expect(host('iosApp/App/Preview Content/P.swift'), isFalse);
    expect(host('iosApp/AppTests/T.swift'), isFalse);
    expect(host('iosApp/AppUITests/U.swift'), isFalse);
    expect(host('iosApp/Pods/Lib/L.swift'), isFalse);
    expect(host('iosApp/Carthage/Build/C.swift'), isFalse);
  });

  test('rejects non-Swift files and Swift outside iosApp', () {
    expect(host('iosApp/App.kt'), isFalse);
    expect(host('shared/src/iosMain/X.swift'), isFalse);
    expect(host('App.swift'), isFalse);
    expect(host('app/iosApp/App.swift'), isFalse);
  });

  test('accepts Swift sources of a nested iosApp host (#183)', () {
    final nested = p.join(root, 'app', 'iosApp');
    expect(
      isSwiftHostSource(
        p.join(nested, 'iosApp', 'iOSApp.swift'),
        hostDirectory: nested,
      ),
      isTrue,
    );
    expect(
      isSwiftHostSource(
        p.join(nested, 'iosAppTests', 'T.swift'),
        hostDirectory: nested,
      ),
      isFalse,
    );
    expect(
      isSwiftHostSource(
        p.join(root, 'iosApp', 'X.swift'),
        hostDirectory: nested,
      ),
      isFalse,
    );
  });

  test('ignores directories above the host directory', () {
    // A project checked out under e.g. ~/IntegrationTests/ must still have
    // its host sources discovered and watched.
    const nested = '/home/me/IntegrationTests/proj';
    expect(
      isSwiftHostSource(
        p.join(nested, 'iosApp', 'App.swift'),
        hostDirectory: p.join(nested, 'iosApp'),
      ),
      isTrue,
    );
  });

  group('containsSwiftHostSource', () {
    late Directory temp;
    setUp(() {
      temp = Directory.systemTemp.createTempSync('xcross_swift_host_');
    });
    tearDown(() => temp.deleteSync(recursive: true));

    void write(String relative) =>
        File(p.join(temp.path, relative)).createSync(recursive: true);
    bool contains() =>
        containsSwiftHostSource(const NativeTestFileSystem(), temp.path);

    test('finds a host source at any depth', () {
      write('iosApp/Views/ContentView.swift');
      expect(contains(), isTrue);
    });

    test('ignores excluded and hidden directories', () {
      write('AppTests/T.swift');
      write('Pods/Lib/L.swift');
      write('App/Preview Content/P.swift');
      write('.build/runner/Generated.swift');
      write('App/main.m');
      expect(contains(), isFalse);
    });

    test('a missing directory holds no sources', () {
      expect(
        containsSwiftHostSource(
          const NativeTestFileSystem(),
          p.join(temp.path, 'missing'),
        ),
        isFalse,
      );
    });
  });
}
