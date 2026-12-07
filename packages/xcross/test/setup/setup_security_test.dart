// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:xcross/src/host/shared/setup/posix_setup_script.dart';
import 'package:xcross/src/shared/config/config.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/setup/setup_result.dart';
import 'package:xcross/src/shared/setup/setup_script.dart';

import '../host_operations_fixtures.dart';

void main() {
  group('remoteSetupScriptUri', () {
    test('accepts https and loopback http only', () {
      expect(XcrossConfig.remoteSetupScriptUri('https://a.b/s.sh'), isNotNull);
      expect(XcrossConfig.remoteSetupScriptUri('http://a.b/s.sh'), isNull);
      expect(
        XcrossConfig.remoteSetupScriptUri('http://127.0.0.1:8/s.sh'),
        isNotNull,
      );
      expect(XcrossConfig.remoteSetupScriptUri('file:///etc/passwd'), isNull);
    });
  });

  group('SetupResult.parse', () {
    test('ignores relative and control-character paths', () {
      final ignored = <String>[];
      final result = SetupResult.parse(
        'llvm=relative/bin\nllvm=/ok/bin\nswift=/a\tb\nllvm=C:\\llvm\\bin\n',
        onUnknown: ignored.add,
      );
      expect(result.llvm, ['/ok/bin', r'C:\llvm\bin']);
      expect(result.swift, isNull);
      expect(ignored, hasLength(2));
    });
  });

  group('download redirects', () {
    late Directory temporary;

    setUp(() => temporary = Directory.systemTemp.createTempSync('xcross-dl-'));
    tearDown(() => temporary.deleteSync(recursive: true));

    SetupScriptManager manager(MockClientHandler handler) {
      final PlatformHostInterface host = Platform.isWindows
          ? WindowsHost(environment: {'LOCALAPPDATA': temporary.path})
          : LinuxHost(
              environment: {
                'XDG_CACHE_HOME': temporary.path,
                'HOME': temporary.path,
              },
            );
      return SetupScriptManager(
        host: host,
        createHttpClient: () => MockClient(handler),
        runner: fixtureRunner(host, log: fixtureLog()),
        policy: PosixSetupScript(host),
        source: 'https://a.example/setup.sh',
      );
    }

    test('follows https redirects', () async {
      final requested = <Uri>[];
      final script = await manager((request) async {
        requested.add(request.url);
        return request.url.host == 'a.example'
            ? http.Response(
                '',
                302,
                headers: {'location': 'https://b.example/s.sh'},
              )
            : http.Response('echo ok', 200);
      }).refresh();
      expect(requested.map((uri) => uri.host), ['a.example', 'b.example']);
      expect(script!.readAsStringSync(), 'echo ok');
    });

    test('refuses redirects to plain http', () async {
      await expectLater(
        manager(
          (request) async => http.Response(
            '',
            301,
            headers: {'location': 'http://b.example/s.sh'},
          ),
        ).refresh(),
        throwsA(isA<XcrossError>()),
      );
    });

    test('stops redirect loops', () async {
      await expectLater(
        manager(
          (request) async => http.Response(
            '',
            307,
            headers: {'location': 'https://a.example/setup.sh'},
          ),
        ).refresh(),
        throwsA(isA<XcrossError>()),
      );
    });
  });
}
