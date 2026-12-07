// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/config/config.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/setup/setup_manifest.dart';
import 'package:xcross/src/shared/setup/setup_result.dart';

void main() {
  const yaml = '''
managers:
  - name: brew
    hosts: [macos]
    detect: [brew]
    script: brew.sh
  - name: apt
    hosts: [linux]
    detect: [apt-get, sudo]
    script: apt.sh
  - name: winget
    hosts: [windows]
    detect: [winget]
    script: winget.ps1
  - name: direct
    hosts: [windows]
    fallback: true
    script: https://example.com/direct.ps1
''';

  group('SetupManifest', () {
    final manifest = SetupManifest.parse(
      yaml,
      source: 'https://example.com/x/setup/managers.yaml',
    );

    test('parses entries in file order and filters by host', () {
      expect(manifest.managers.map((m) => m.name), [
        'brew',
        'apt',
        'winget',
        'direct',
      ]);
      expect(manifest.forHost('windows').map((m) => m.name), [
        'winget',
        'direct',
      ]);
      expect(manifest.forHost('linux').single.detect, ['apt-get', 'sudo']);
    });

    test('requires every detect executable', () async {
      expect(
        await manifest.available('linux', (e) async => e == 'apt-get'),
        isEmpty,
      );
      expect(
        (await manifest.available('linux', (_) async => true)).single.name,
        'apt',
      );
    });

    test('offers fallbacks only when nothing else is available', () async {
      expect(
        (await manifest.available(
          'windows',
          (_) async => true,
        )).map((m) => m.name),
        ['winget'],
      );
      expect(
        (await manifest.available(
          'windows',
          (_) async => false,
        )).map((m) => m.name),
        ['direct'],
      );
    });

    test('resolves scripts relative to a remote manifest', () {
      final context = p.Context(style: p.Style.posix);
      expect(
        manifest.scriptSource(manifest.managers.first, context),
        'https://example.com/x/setup/brew.sh',
      );
      expect(
        manifest.scriptSource(manifest.managers.last, context),
        'https://example.com/direct.ps1',
      );
    });

    test('keeps scripts of a remote manifest remote', () {
      final context = p.Context(style: p.Style.windows);
      SetupManifest remote(String script) => SetupManifest(
        source: 'https://example.com/x/setup/managers.yaml',
        managers: [
          SetupManager(name: 'a', hosts: const ['windows'], script: script),
        ],
      );
      expect(
        remote(
          '/a.ps1',
        ).scriptSource(remote('/a.ps1').managers.single, context),
        'https://example.com/a.ps1',
      );
      expect(
        remote(
          r'sub\a.ps1',
        ).scriptSource(remote(r'sub\a.ps1').managers.single, context),
        'https://example.com/x/setup/sub/a.ps1',
      );
      for (final bad in [r'C:\evil.ps1', 'file:///etc/evil.sh']) {
        final manifest = remote(bad);
        expect(
          () => manifest.scriptSource(manifest.managers.single, context),
          throwsA(isA<XcrossError>()),
        );
      }
    });

    test('resolves scripts relative to a local manifest', () {
      final context = p.Context(style: p.Style.posix);
      final local = SetupManifest.parse(yaml, source: '/etc/xc/managers.yaml');
      expect(
        local.scriptSource(local.managers.first, context),
        '/etc/xc/brew.sh',
      );
      const absolute = SetupManifest(
        source: '/etc/xc/managers.yaml',
        managers: [
          SetupManager(name: 'a', hosts: ['linux'], script: '/opt/a.sh'),
        ],
      );
      expect(
        absolute.scriptSource(absolute.managers.single, context),
        '/opt/a.sh',
      );
    });

    test('allows one name on different hosts', () {
      final parsed = SetupManifest.parse(
        'managers:\n  - {name: a, hosts: [linux], script: a.sh}\n'
        '  - {name: a, hosts: [macos], script: b.sh}\n',
        source: '/m.yaml',
      );
      expect(parsed.managers, hasLength(2));
    });

    test('parses interpreter', () {
      final parsed = SetupManifest.parse(
        'managers:\n  - name: a\n    hosts: [linux]\n    script: a.py\n'
        '    interpreter: [python3, -u]\n',
        source: '/m.yaml',
      );
      expect(parsed.managers.single.interpreter, ['python3', '-u']);
      expect(manifest.managers.first.interpreter, isNull);
    });

    test('rejects malformed manifests', () {
      for (final bad in [
        'nope: 1',
        'managers: [1]',
        'managers:\n  - name: a\n',
        'managers:\n  - name: a\n    script: a.sh\n    fallback: yes-ish\n',
        'managers:\n  - name: a\n    script: a.sh\n    detect: a\n',
        'managers:\n  - name: a\n    script: a.sh\n    interpreter: bash\n',
        'managers:\n  - name: a\n    script: a.sh\n    interpreter: []\n',
        'managers: [{name: a, hosts: [linux], script: a.sh}, '
                '{name: a, hosts: [macos, linux], script: b.sh}]'
            .trim(),
      ]) {
        expect(
          () => SetupManifest.parse(bad, source: 'm.yaml'),
          throwsA(isA<XcrossError>()),
          reason: bad,
        );
      }
    });
  });

  group('SetupResult', () {
    test('parses llvm (repeatable) and swift, ignoring unknown keys', () {
      final unknown = <String>[];
      final result = SetupResult.parse(
        'llvm=/a\r\nllvm=/b\nllvm=/a\nswift=/s1\nswift=/s2\nfoo=bar\n\n',
        onUnknown: unknown.add,
      );
      expect(result.llvm, ['/a', '/b']);
      expect(result.swift, '/s2');
      expect(unknown, ['foo=bar']);
    });

    test('appends llvm, sets swift and reports changes', () {
      final applied = const SetupResult(
        llvm: ['/a', '/b'],
        swift: '/s',
      ).applyTo(const XcrossConfigToolchains(llvm: ['/a'], swift: '/old'));
      expect(applied.toolchains.llvm, ['/a', '/b']);
      expect(applied.toolchains.swift, '/s');
      expect(applied.changes, hasLength(2));
      expect(
        const SetupResult(
          llvm: ['/a'],
        ).applyTo(const XcrossConfigToolchains(llvm: ['/a'])).changes,
        isEmpty,
      );
    });
  });
}
