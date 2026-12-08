// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build_settings/build_setting_expander.dart';

void main() {
  group('expandBuildSettings', () {
    test(r'expands $(X) and ${X} recursively', () {
      expect(
        expandBuildSettings(r'$(A).${B}', {'A': r'$(C)', 'B': 'b', 'C': 'c'}),
        'c.b',
      );
    });

    test('unknown settings expand to nothing and are reported', () {
      final unknown = <String>[];
      expect(
        expandBuildSettings(
          r'a$(X)b${Y}c$()d$(inherited)',
          const {},
          onUnknown: unknown.add,
        ),
        'abcd',
      );
      expect(unknown, ['X', 'Y']);
    });

    test('preserveUnknown keeps unknown references verbatim', () {
      expect(
        expandBuildSettings(r'$(A)$(X:lower)', {
          'A': 'a',
        }, preserveUnknown: true),
        r'a$(X:lower)',
      );
    });

    test('resolves nested references in names', () {
      expect(
        expandBuildSettings(r'$(ID_$(CONFIGURATION))', {
          'CONFIGURATION': 'Debug',
          'ID_Debug': 'dbg',
        }),
        'dbg',
      );
    });

    test('applies modifiers, chained and with default=', () {
      final settings = {'N': 'My.App_x', 'E': '', 'P': '/a/b/c.txt'};
      String e(String v) => expandBuildSettings(v, settings);
      expect(e(r'$(N:rfc1034identifier)'), 'My-App-x');
      expect(e(r'$(N:c99extidentifier)'), 'My_App_x');
      expect(e(r'$(N:lower)'), 'my.app_x');
      expect(e(r'$(N:upper)'), 'MY.APP_X');
      expect(e(r'$(N:rfc1034identifier:lower)'), 'my-app-x');
      expect(e(r'$(E:default=fallback)'), 'fallback');
      expect(e(r'$(N:default=fallback)'), 'My.App_x');
      expect(e(r'$(MISSING:default=$(N:upper))'), 'MY.APP_X');
      expect(e(r'$(P:file)'), 'c.txt');
      expect(e(r'$(P:base)'), 'c');
      expect(e(r'$(P:suffix)'), '.txt');
      expect(e(r'$(P:dir)'), '/a/b/');
    });

    test('leaves stray dollars and unterminated references alone', () {
      expect(expandBuildSettings(r'$5 $X $(OPEN', const {}), r'$5 $X $(OPEN');
    });

    test('throws on reference cycles', () {
      expect(
        () => expandBuildSettings(r'$(A)', {'A': r'$(B)', 'B': r'$(A)'}),
        throwsFormatException,
      );
    });
  });
}
