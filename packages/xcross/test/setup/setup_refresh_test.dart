// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/shared/setup/posix_setup_script.dart';
import 'package:xcross/src/host/windows/setup/windows_setup_script.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/setup/setup_refresh.dart';
import 'package:xcross/src/shared/setup/setup_script.dart';

import '../host_operations_fixtures.dart';

void main() {
  const manifestUrl = 'https://example.test/setup/managers.yaml';
  const manifest = '''
managers:
  - name: apt
    hosts: [linux]
    detect: [apt-get]
    script: apt.sh
  - name: dnf
    hosts: [linux]
    detect: [dnf]
    script: dnf.sh
  - name: brew
    hosts: [macos]
    detect: [brew]
    script: brew.sh
''';

  late Directory temporary;
  late PlatformHostInterface host;
  late Map<String, String> remote;
  late List<String> downloaded;
  late List<String> printed;

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('xcross-setup-refresh-');
    final environment = {
      'XDG_CACHE_HOME': temporary.path,
      'LOCALAPPDATA': temporary.path,
      'HOME': temporary.path,
    };
    host = Platform.isWindows
        ? WindowsHost(environment: environment)
        : LinuxHost(environment: environment);
    remote = {
      manifestUrl: manifest,
      'https://example.test/setup/apt.sh': 'echo apt',
      'https://example.test/setup/dnf.sh': 'echo dnf',
      'https://example.test/setup/brew.sh': 'echo brew',
    };
    downloaded = [];
    printed = [];
  });
  tearDown(() => temporary.deleteSync(recursive: true));

  Future<void> refresh({String? setupScript}) => runZoned(
    () => refreshSetupScripts(
      setupScript: setupScript,
      manifestSource: manifestUrl,
      hostName: 'linux',
      context: host.paths.context,
      scripts: (source, {kind = 'setup script'}) => SetupScriptManager(
        host: host,
        createHttpClient: () => throw StateError('unexpected HTTP'),
        runner: fixtureRunner(host, log: fixtureLog()),
        policy: Platform.isWindows
            ? WindowsSetupScript(host, fixtureRunner(host, log: fixtureLog()))
            : PosixSetupScript(host),
        source: source,
        kind: kind,
        download: (uri) async {
          downloaded.add(uri.toString());
          final body = remote[uri.toString()];
          if (body == null) throw XcrossError('offline: $uri');
          return utf8.encode(body);
        },
      ),
      log: fixtureLog(),
    ),
    zoneSpecification: ZoneSpecification(
      print: (_, _, _, line) => printed.add(line),
    ),
  );

  test('refreshes the manifest and every script for the host OS', () async {
    await refresh();
    expect(downloaded, [
      manifestUrl,
      'https://example.test/setup/apt.sh',
      'https://example.test/setup/dnf.sh',
    ]);
  });

  test('a failing script is reported and the rest still refresh', () async {
    remote.remove('https://example.test/setup/apt.sh');
    await refresh();
    expect(downloaded.last, 'https://example.test/setup/dnf.sh');
    expect(printed.join('\n'), contains('Could not refresh apt'));
  });

  test('an unreachable manifest falls back to its cached copy', () async {
    await refresh();
    remote.remove(manifestUrl);
    downloaded.clear();
    await refresh();
    expect(downloaded, contains('https://example.test/setup/dnf.sh'));
  });

  test('an unreachable manifest without a cache fails', () {
    remote.remove(manifestUrl);
    expect(refresh(), throwsA(isA<XcrossError>()));
  });

  test('a configured setup script replaces the manifest', () async {
    await refresh(setupScript: 'https://example.test/setup/apt.sh');
    expect(downloaded, ['https://example.test/setup/apt.sh']);
  });

  test('a local setup script is left alone', () async {
    await refresh(setupScript: p.join(temporary.path, 'mine.sh'));
    expect(downloaded, isEmpty);
  });
}
