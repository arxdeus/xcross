// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

// Tests for the `--anisette-url` / `XCROSS_ANISETTE_URL` sign-in mode
// selection on `xcross auth`: URL validation and flag/env precedence.
import 'dart:async';
import 'dart:io';

import 'package:apple_developer_kit/shared/grandslam/anisette/omnisette_provider.dart';
import 'package:apple_developer_kit/shared/grandslam/grandslam_response.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/cli/basic/auth_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';

import 'auth_fixture.dart';

void main() {
  group('omnisetteUrlChoice', () {
    test('defaults to the public Omnisette Mac server', () {
      expect(
        AuthCommand.omnisetteUrlChoice(flagValue: null, flagParsed: false),
        kDefaultOmnisetteUrl,
      );
    });

    test('empty flag value is rejected', () {
      expect(
        () => AuthCommand.omnisetteUrlChoice(flagValue: '', flagParsed: true),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            contains('--anisette-url requires a non-empty URL'),
          ),
        ),
      );
    });

    test('non-http(s) URLs are rejected', () {
      for (final url in ['ftp://example.test', 'example.test', 'file:///x']) {
        expect(
          () =>
              AuthCommand.omnisetteUrlChoice(flagValue: url, flagParsed: true),
          throwsA(
            isA<XcrossError>().having(
              (error) => error.message,
              'message',
              contains('http(s) URL of an omnisette-server'),
            ),
          ),
          reason: url,
        );
      }
    });

    test('accepts a self-hosted http URL and trims whitespace', () {
      expect(
        AuthCommand.omnisetteUrlChoice(
          flagValue: '  http://localhost:8080  ',
          flagParsed: true,
        ),
        'http://localhost:8080',
      );
    });

    test('the environment variable selects the remote path', () {
      expect(
        AuthCommand.omnisetteUrlChoice(
          flagValue: null,
          flagParsed: false,
          environmentValue: 'https://omnisette.example.test',
        ),
        'https://omnisette.example.test',
      );
    });

    test('the flag wins over the environment variable', () {
      expect(
        AuthCommand.omnisetteUrlChoice(
          flagValue: 'https://flag.example.test',
          flagParsed: true,
          environmentValue: 'https://env.example.test',
        ),
        'https://flag.example.test',
      );
    });
  });

  test('auth no longer accepts --adi-library-dir', () {
    expect(
      authFixture().argParser.options.keys,
      isNot(contains('adi-library-dir')),
    );
  });

  group('appleIdLoginFailureMessage', () {
    const docs = 'https://xcross.sh/docs/authentication/#remote-anisette';

    test('unreachable remote suggests trying another server', () {
      final message = AuthCommand.appleIdLoginFailureMessage(
        const SocketException('Connection refused'),
        anisetteUrl: 'https://mac-ani.example.test',
      );
      expect(message, contains('unreachable'));
      expect(message, contains(docs));
      expect(message, contains('--anisette-url'));
    });

    test('timeout on remote is treated as unreachable', () {
      final message = AuthCommand.appleIdLoginFailureMessage(
        TimeoutException('slow'),
        anisetteUrl: 'https://mac-ani.example.test',
      );
      expect(message, contains('unreachable'));
    });

    test('refused device identities suggest signing in again', () {
      final message = AuthCommand.appleIdLoginFailureMessage(
        const GrandSlamOperationError(-29004, 'environment mismatch'),
        anisetteUrl: 'https://mac-ani.example.test',
      );
      expect(message, contains('GrandSlam error -29004'));
      expect(message, contains('Sign in again'));
      expect(message, contains('--anisette-url'));
    });

    test('non-connectivity remote failure stays short', () {
      final message = AuthCommand.appleIdLoginFailureMessage(
        Exception('bad password'),
        anisetteUrl: 'https://mac-ani.example.test',
      );
      expect(message, 'Apple ID login failed: Exception: bad password');
    });
  });
}
