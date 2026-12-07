// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:apple_developer_kit/shared/http/apple_http_client.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:http/io_client.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';

void main() {
  test(
    'uses selected context and transport lazily without native HTTP fallback',
    () {
      HttpOverrides.runZoned(
        () {
          final events = <String>[];
          final context = SecurityContext();
          final transport = RecordingHttpClient();
          final factory = AppleHttpClientFactory(
            createSecurityContext: () {
              events.add('context');
              return context;
            },
            createHttpClient: (selected) {
              events.add('transport');
              expect(selected, same(context));
              return transport;
            },
          );
          expect(events, isEmpty);
          final client = factory.createClient();
          expect(client, isA<IOClient>());
          expect(events, ['context', 'transport']);
          expect(transport.closeForces, isEmpty);
          client.close();
          client.close();
          expect(transport.closeForces, [true]);
        },
        createHttpClient: (_) =>
            throw StateError('Unexpected native HTTP client'),
      );
    },
  );

  test('creates independent selected contexts and transports per client', () {
    final contexts = <SecurityContext>[];
    final transports = <RecordingHttpClient>[];
    final factory = AppleHttpClientFactory(
      createSecurityContext: () {
        final context = SecurityContext();
        contexts.add(context);
        return context;
      },
      createHttpClient: (context) {
        expect(context, same(contexts.last));
        final transport = RecordingHttpClient();
        transports.add(transport);
        return transport;
      },
    );
    final first = factory.createClient();
    final second = factory.createClient();
    expect(contexts, hasLength(2));
    expect(contexts.first, isNot(same(contexts.last)));
    first.close();
    expect(transports.first.closeForces, [true]);
    expect(transports.last.closeForces, isEmpty);
    second.close();
    expect(transports.last.closeForces, [true]);
  });

  test('installs published Apple root without acquiring transport', () {
    final context = SecurityContext();
    final factory = AppleHttpClientFactory(
      createSecurityContext: () => context,
      createHttpClient: (_) => throw StateError('Unexpected transport'),
    );
    expect(factory.createSecurityContext(), same(context));
  });

  test('pins Apple Root CA and Apple Root CA - G3', () {
    String sha256Of(String pem) {
      final body = pem
          .split('\n')
          .where((line) => line.isNotEmpty && !line.startsWith('-----'))
          .join();
      return crypto.sha256.convert(base64.decode(body)).toString();
    }

    expect(AppleHttpClientFactory.trustedRootPems.map(sha256Of), [
      'b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024',
      '63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179',
    ]);
  });

  test('propagates selected context failure without acquiring transport', () {
    final error = StateError('Context creation failed');
    final factory = AppleHttpClientFactory(
      createSecurityContext: () => throw error,
      createHttpClient: (_) => throw StateError('Unexpected transport'),
    );
    expect(factory.createClient, throwsA(same(error)));
  });

  test('propagates selected transport failure with exact context', () {
    final error = StateError('Transport creation failed');
    final context = SecurityContext();
    final factory = AppleHttpClientFactory(
      createSecurityContext: () => context,
      createHttpClient: (selected) {
        expect(selected, same(context));
        throw error;
      },
    );
    expect(factory.createClient, throwsA(same(error)));
  });
}

@internal
final class RecordingHttpClient implements HttpClient {
  final List<bool> closeForces = [];

  @override
  void close({bool force = false}) => closeForces.add(force);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected HTTP operation: ${invocation.memberName}');
}
