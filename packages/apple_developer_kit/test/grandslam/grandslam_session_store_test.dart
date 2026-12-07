// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:apple_developer_kit/shared/errors/errors.dart';
import 'package:apple_developer_kit/shared/grandslam/app_token_exchange.dart';
import 'package:apple_developer_kit/shared/grandslam/grandslam_session_store.dart';
import 'package:apple_developer_kit/shared/secure/local_cipher.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/host_services.dart';
import '../support/mapped_apple_fixture.dart';

void main() {
  test(
    'mapped filesystem migrates, seals, reloads and clears without native bypass',
    () async {
      final fixture = MappedAppleFixture();
      addTearDown(fixture.dispose);
      final path = fixture.path('session.json');
      final cipher = LocalCipher(
        hostServices: fixture.services,
        keyFilePath: fixture.path('local.key'),
        machineId: 'mapped-machine',
      );
      final store = GrandSlamSessionStore(
        hostServices: fixture.services,
        path: path,
        cipher: cipher,
      );
      expect(await store.load(), isNull);
      final session = GrandSlamSession(
        username: 'mapped@example.test',
        teamId: 'TEAM',
        token: DeveloperServicesLoginToken(
          adsid: '123',
          token: 'secret',
          expiry: DateTime.utc(2030),
        ),
      );
      fixture.fileSystem
          .file(path)
          .writeAsStringSync(jsonEncode(session.toJson()));
      expect((await store.load())!.token.token, 'secret');
      final sealed = fixture.fileSystem.file(path).readAsStringSync();
      expect(LocalCipher.isSealed(sealed), isTrue);
      expect(sealed, isNot(contains('secret')));
      expect(File(path).existsSync(), isFalse);
      expect((await store.load())!.username, session.username);
      final reopened = GrandSlamSessionStore(
        hostServices: fixture.services,
        path: path,
        cipher: LocalCipher(
          hostServices: fixture.services,
          keyFilePath: fixture.path('local.key'),
          machineId: 'mapped-machine',
        ),
      );
      expect((await reopened.load())!.token.token, 'secret');
      await reopened.clear();
      expect(await store.load(), isNull);
      expect(fixture.fileSystem.file(path).existsSync(), isFalse);
      expect(fixture.permissions.hardened, hasLength(3));
    },
  );

  late Directory tempDir;
  late String sessionPath;

  // Pinned so tests never touch the developer's real config directory and
  // never depend on the host having a readable machine id.
  LocalCipher cipher() => LocalCipher(
    keyFilePath: p.join(tempDir.path, 'local.key'),
    machineId: 'test-machine',
    hostServices: testHostServices,
  );

  GrandSlamSessionStore store() => GrandSlamSessionStore(
    path: sessionPath,
    cipher: cipher(),
    hostServices: testHostServices,
  );

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('xcross_grandslam_session');
    sessionPath = p.join(tempDir.path, 'grandslam-session.json');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('save/load round-trips the Developer Services session', () async {
    final session = GrandSlamSession(
      username: 'User@Example.com',
      teamId: 'TEAM123',
      token: DeveloperServicesLoginToken(
        adsid: '123456789',
        token: 'developer-token',
        expiry: DateTime.fromMillisecondsSinceEpoch(1893456000000, isUtc: true),
      ),
    );

    await store().save(session);
    final loaded = await store().load();

    expect(loaded, isNotNull);
    expect(loaded!.username, session.username);
    expect(loaded.teamId, session.teamId);
    expect(loaded.token.adsid, session.token.adsid);
    expect(loaded.token.token, session.token.token);
    expect(loaded.token.expiry, session.token.expiry);
    expect(loaded.isExpired, isFalse);
    if (!Platform.isWindows) {
      expect(
        FileStat.statSync(sessionPath).modeString(),
        endsWith('rw-------'),
      );
    }
  });

  test('loads a legacy session that still names an ADI directory', () async {
    await File(sessionPath).writeAsString(
      jsonEncode({
        'username': 'legacy@example.com',
        'adsid': '1',
        'token': 'token',
        'expiryMs': DateTime.now()
            .toUtc()
            .add(const Duration(days: 1))
            .millisecondsSinceEpoch,
        'teamId': 'TEAM123',
        'adiLibraryDirectory': tempDir.absolute.path,
      }),
    );

    final loaded = await store().load();
    expect(loaded?.anisetteProvider, kLegacyAdiProviderId);
  });

  test('keeps a stored legacy android-adi provider id', () async {
    await File(sessionPath).writeAsString(
      jsonEncode({
        'username': 'legacy@example.com',
        'adsid': '1',
        'token': 'token',
        'expiryMs': DateTime.now()
            .toUtc()
            .add(const Duration(days: 1))
            .millisecondsSinceEpoch,
        'teamId': 'TEAM123',
        'anisetteProvider': 'android-adi',
      }),
    );

    final loaded = await store().load();
    expect(loaded?.anisetteProvider, kLegacyAdiProviderId);
  });

  test('ignores an empty legacy ADI directory marker', () {
    final session = GrandSlamSession.fromJson({
      'username': 'omni@example.com',
      'adsid': '1',
      'token': 'token',
      'expiryMs': DateTime.now()
          .toUtc()
          .add(const Duration(days: 1))
          .millisecondsSinceEpoch,
      'teamId': 'TEAM123',
      'adiLibraryDirectory': '',
    });
    expect(session.anisetteProvider, isNull);
  });

  test('round-trips the anisette backend for both providers', () async {
    await store().save(
      GrandSlamSession(
        username: 'local@example.com',
        teamId: 'TEAM123',
        anisetteProvider: 'android-adi',
        token: DeveloperServicesLoginToken(
          adsid: '1',
          token: 'token',
          expiry: DateTime.now().toUtc().add(const Duration(days: 1)),
        ),
      ),
    );

    final local = await store().load();
    expect(local?.anisetteProvider, 'android-adi');
    expect(local?.anisetteUrl, isNull);

    await store().save(
      GrandSlamSession(
        username: 'remote@example.com',
        teamId: 'TEAM123',
        anisetteProvider: 'mac-omnisette',
        anisetteUrl: 'https://omnisette.example.test',
        token: DeveloperServicesLoginToken(
          adsid: '1',
          token: 'token',
          expiry: DateTime.now().toUtc().add(const Duration(days: 1)),
        ),
      ),
    );

    final remote = await store().load();
    expect(remote?.anisetteProvider, 'mac-omnisette');
    expect(remote?.anisetteUrl, 'https://omnisette.example.test');
  });

  test('invalid JSON errors do not echo persisted token material', () async {
    await File(sessionPath).writeAsString('{"token":"secret-token",BROKEN');

    await expectLater(
      store().load(),
      throwsA(
        isA<AppleError>().having(
          (error) => error.toString(),
          'message',
          isNot(contains('secret-token')),
        ),
      ),
    );
  });

  test('load returns null when absent, clear deletes the file', () async {
    expect(await store().load(), isNull);

    await store().save(
      GrandSlamSession(
        username: 'user@example.com',
        teamId: 'TEAM123',
        token: DeveloperServicesLoginToken(
          adsid: '1',
          token: 'token',
          expiry: DateTime.now().toUtc().add(const Duration(days: 1)),
        ),
      ),
    );
    expect(File(sessionPath).existsSync(), isTrue);

    await store().clear();
    expect(File(sessionPath).existsSync(), isFalse);
    expect(await store().load(), isNull);
  });

  test('the token never reaches disk in cleartext', () async {
    await store().save(
      GrandSlamSession(
        username: 'user@example.com',
        teamId: 'TEAM123',
        token: DeveloperServicesLoginToken(
          adsid: '123456789',
          token: 'super-secret-token',
          expiry: DateTime.now().toUtc().add(const Duration(days: 1)),
        ),
      ),
    );

    final onDisk = File(sessionPath).readAsStringSync();
    expect(onDisk, isNot(contains('super-secret-token')));
    expect(onDisk, isNot(contains('user@example.com')));
    expect(onDisk, isNot(contains('123456789')));
    expect(LocalCipher.isSealed(onDisk), isTrue);
  });

  test('a session sealed on another machine is refused', () async {
    await store().save(
      GrandSlamSession(
        username: 'user@example.com',
        teamId: 'TEAM123',
        token: DeveloperServicesLoginToken(
          adsid: '1',
          token: 'token',
          expiry: DateTime.now().toUtc().add(const Duration(days: 1)),
        ),
      ),
    );

    final elsewhere = GrandSlamSessionStore(
      path: sessionPath,
      cipher: LocalCipher(
        keyFilePath: p.join(tempDir.path, 'local.key'),
        machineId: 'a-different-machine',
        hostServices: testHostServices,
      ),
      hostServices: testHostServices,
    );
    await expectLater(elsewhere.load(), throwsA(isA<LocalCipherError>()));
  });

  test('a legacy cleartext session is read once, then resealed', () async {
    await File(sessionPath).writeAsString(
      '{"username":"user@example.com","adsid":"1","token":"legacy-token",'
      '"expiryMs":1893456000000,"teamId":"TEAM123"}',
    );

    final loaded = await store().load();
    expect(loaded?.token.token, 'legacy-token');

    final onDisk = File(sessionPath).readAsStringSync();
    expect(LocalCipher.isSealed(onDisk), isTrue);
    expect(onDisk, isNot(contains('legacy-token')));
    expect((await store().load())?.token.token, 'legacy-token');
  });

  test('isExpired delegates to the persisted token expiry', () {
    final session = GrandSlamSession(
      username: 'user@example.com',
      teamId: 'TEAM123',
      token: DeveloperServicesLoginToken(
        adsid: '1',
        token: 'token',
        expiry: DateTime.now().toUtc().subtract(const Duration(seconds: 1)),
      ),
    );

    expect(session.isExpired, isTrue);
  });
}
