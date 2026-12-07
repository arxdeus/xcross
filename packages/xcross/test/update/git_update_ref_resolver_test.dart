// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/update/git_update_ref_resolver.dart';

import '../host_operations_fixtures.dart';

void main() {
  group('GitUpdateRefResolver.resolve', () {
    for (final ref in [
      'refs/heads/release-*',
      'refs/tags/v?',
      'refs/tags/v[12]',
      'release-*',
      'v?',
      'v[12]',
    ]) {
      test('rejects wildcard ref $ref before remote lookup', () async {
        final runner = FixtureFakeGitRunner([]);
        final resolver = GitUpdateRefResolver(
          runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
          run: runner.run,
        );

        await expectLater(
          () => resolver.resolve(ref),
          throwsA(
            isA<XcrossError>().having(
              (error) => error.message,
              'message',
              allOf(contains('wildcard'), contains('concrete')),
            ),
          ),
        );
        expect(runner.calls, isEmpty);
      });
    }

    test(
      'classifies an exact tag before a branch with the same shorthand',
      () async {
        final runner = FixtureFakeGitRunner([
          FixtureGitCall(
            arguments: const [
              'ls-remote',
              'https://github.com/arxdeus/xcross.git',
              'refs/tags/release',
              'refs/tags/release^{}',
            ],
            result: _result(
              stdout:
                  '1111111111111111111111111111111111111111\trefs/tags/release\n',
            ),
          ),
        ]);
        final resolver = GitUpdateRefResolver(
          runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
          run: runner.run,
        );

        final resolved = await resolver.resolve('release');

        expect(resolved.kind, GitUpdateRefKind.tag);
        expect(resolved.displayName, 'release');
        expect(resolved.fetchRef, 'refs/tags/release');
        expect(resolved.commitSha, '1111111111111111111111111111111111111111');
        expect(runner.calls, hasLength(1));
      },
    );

    test('classifies a full tag ref and uses the peeled commit sha', () async {
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/tags/v1.2.3',
            'refs/tags/v1.2.3^{}',
          ],
          result: _result(
            stdout:
                'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\trefs/tags/v1.2.3\n'
                'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\trefs/tags/v1.2.3^{}\n',
          ),
        ),
      ]);
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
      );

      final resolved = await resolver.resolve('refs/tags/v1.2.3');

      expect(resolved.kind, GitUpdateRefKind.tag);
      expect(resolved.displayName, 'v1.2.3');
      expect(resolved.fetchRef, 'refs/tags/v1.2.3');
      expect(resolved.commitSha, 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb');
    });

    test('ignores unrelated peeled rows when resolving an exact tag', () async {
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/tags/v1.2.3',
            'refs/tags/v1.2.3^{}',
          ],
          result: _result(
            stdout:
                'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\trefs/tags/v1.2.3\n'
                'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\trefs/tags/unrelated^{}\n',
          ),
        ),
      ]);
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
      );

      final resolved = await resolver.resolve('refs/tags/v1.2.3');

      expect(resolved.commitSha, 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');
    });

    test('classifies a branch after the exact tag probe misses', () async {
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/tags/main',
            'refs/tags/main^{}',
          ],
          result: _result(exitCode: 2, stderr: 'no tag'),
        ),
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/main',
          ],
          result: _result(
            stdout:
                '2222222222222222222222222222222222222222\trefs/heads/main\n',
          ),
        ),
      ]);
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
      );

      final resolved = await resolver.resolve('main');

      expect(resolved.kind, GitUpdateRefKind.branch);
      expect(resolved.displayName, 'main');
      expect(resolved.fetchRef, 'refs/heads/main');
      expect(resolved.commitSha, '2222222222222222222222222222222222222222');
      expect(
        runner.calls,
        equals([
          [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/tags/main',
            'refs/tags/main^{}',
          ],
          [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/main',
          ],
        ]),
      );
    });

    test('classifies a full branch ref', () async {
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/stable',
          ],
          result: _result(
            stdout:
                '3333333333333333333333333333333333333333\trefs/heads/stable\n',
          ),
        ),
      ]);
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
      );

      final resolved = await resolver.resolve('refs/heads/stable');

      expect(resolved.kind, GitUpdateRefKind.branch);
      expect(resolved.displayName, 'stable');
      expect(resolved.fetchRef, 'refs/heads/stable');
      expect(resolved.commitSha, '3333333333333333333333333333333333333333');
    });

    test('does not accept unrelated ls-remote rows for a full branch', () async {
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/stable',
          ],
          result: _result(
            stdout:
                '3333333333333333333333333333333333333333\trefs/heads/main\n'
                '4444444444444444444444444444444444444444\trefs/heads/other\n',
          ),
        ),
      ]);
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
      );

      await expectLater(
        () => resolver.resolve('refs/heads/stable'),
        throwsA(isA<XcrossError>()),
      );
    });

    test('rejects a non-40-hex sha in an exact remote row', () async {
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/stable',
          ],
          result: _result(stdout: 'not-a-full-sha\trefs/heads/stable\n'),
        ),
      ]);
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
      );

      await expectLater(
        () => resolver.resolve('refs/heads/stable'),
        throwsA(isA<XcrossError>()),
      );
    });

    test('hex-looking branch names still win before commit fallback', () async {
      const shortHex = 'deadbeef';
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/tags/$shortHex',
            'refs/tags/$shortHex^{}',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/$shortHex',
          ],
          result: _result(
            stdout:
                'dddddddddddddddddddddddddddddddddddddddd\trefs/heads/$shortHex\n',
          ),
        ),
      ]);
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
      );

      final resolved = await resolver.resolve(shortHex);

      expect(resolved.kind, GitUpdateRefKind.branch);
      expect(resolved.displayName, shortHex);
      expect(resolved.commitSha, 'dddddddddddddddddddddddddddddddddddddddd');
    });

    test('rejects an unresolved abbreviated hex sha before temp fetch', () async {
      const shortSha = '85e325f';
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/tags/$shortSha',
            'refs/tags/$shortSha^{}',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/$shortSha',
          ],
          result: _result(exitCode: 2),
        ),
      ]);
      var tempDirectoryRequests = 0;
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
        createTempDirectory: (_) async {
          tempDirectoryRequests++;
          return Directory('/tmp/must-not-be-created');
        },
      );

      await expectLater(
        () => resolver.resolve(shortSha),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            'failed to resolve update ref "$shortSha": abbreviated commit '
                'SHAs are not supported; provide the full 40-character commit SHA',
          ),
        ),
      );
      expect(tempDirectoryRequests, 0);
      expect(runner.calls, hasLength(2));
    });

    test(
      'resolves a commit sha through a temporary fetch and rev-parse',
      () async {
        const sha = '4444444444444444444444444444444444444444';
        final runner = FixtureFakeGitRunner([
          FixtureGitCall(
            arguments: const [
              'ls-remote',
              'https://github.com/arxdeus/xcross.git',
              'refs/tags/$sha',
              'refs/tags/$sha^{}',
            ],
            result: _result(exitCode: 2),
          ),
          FixtureGitCall(
            arguments: const [
              'ls-remote',
              'https://github.com/arxdeus/xcross.git',
              'refs/heads/$sha',
            ],
            result: _result(exitCode: 2),
          ),
          FixtureGitCall(
            arguments: const ['init'],
            workingDirectory: '/tmp/fake-xcross-update-1',
            result: _result(),
          ),
          FixtureGitCall(
            arguments: const [
              'fetch',
              '--depth=1',
              'https://github.com/arxdeus/xcross.git',
              sha,
            ],
            workingDirectory: '/tmp/fake-xcross-update-1',
            result: _result(),
          ),
          FixtureGitCall(
            arguments: const ['rev-parse', 'FETCH_HEAD'],
            workingDirectory: '/tmp/fake-xcross-update-1',
            result: _result(stdout: '$sha\n'),
          ),
        ]);
        final tempDirs = FixtureFakeTempDirectories([
          Directory('/tmp/fake-xcross-update-1'),
        ]);
        final deleted = <String>[];
        final resolver = GitUpdateRefResolver(
          runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
          run: runner.run,
          createTempDirectory: tempDirs.create,
          deleteDirectory: (directory) async => deleted.add(directory.path),
        );

        final resolved = await resolver.resolve(sha);

        expect(resolved.kind, GitUpdateRefKind.commit);
        expect(resolved.displayName, sha);
        expect(resolved.fetchRef, sha);
        expect(resolved.commitSha, sha);
        expect(tempDirs.prefixes, ['xcross-update-ref-']);
        expect(deleted, ['/tmp/fake-xcross-update-1']);
      },
    );

    test('rejects a fetched commit that is not a full 40-hex sha', () async {
      const sha = '4444444444444444444444444444444444444444';
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/tags/$sha',
            'refs/tags/$sha^{}',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/$sha',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const ['init'],
          workingDirectory: '/tmp/fake-xcross-update-invalid-sha',
          result: _result(),
        ),
        FixtureGitCall(
          arguments: const [
            'fetch',
            '--depth=1',
            'https://github.com/arxdeus/xcross.git',
            sha,
          ],
          workingDirectory: '/tmp/fake-xcross-update-invalid-sha',
          result: _result(),
        ),
        FixtureGitCall(
          arguments: const ['rev-parse', 'FETCH_HEAD'],
          workingDirectory: '/tmp/fake-xcross-update-invalid-sha',
          result: _result(stdout: '4444444\n'),
        ),
      ]);
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
        createTempDirectory: (_) async =>
            Directory('/tmp/fake-xcross-update-invalid-sha'),
        deleteDirectory: (_) async {},
      );

      await expectLater(
        () => resolver.resolve(sha),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            contains('full 40-character commit SHA'),
          ),
        ),
      );
    });

    test('cleanup failure does not replace a successful resolution', () async {
      const sha = '6666666666666666666666666666666666666666';
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/tags/$sha',
            'refs/tags/$sha^{}',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/$sha',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const ['init'],
          workingDirectory: '/tmp/fake-xcross-update-cleanup-success',
          result: _result(),
        ),
        FixtureGitCall(
          arguments: const [
            'fetch',
            '--depth=1',
            'https://github.com/arxdeus/xcross.git',
            sha,
          ],
          workingDirectory: '/tmp/fake-xcross-update-cleanup-success',
          result: _result(),
        ),
        FixtureGitCall(
          arguments: const ['rev-parse', 'FETCH_HEAD'],
          workingDirectory: '/tmp/fake-xcross-update-cleanup-success',
          result: _result(stdout: '$sha\n'),
        ),
      ]);
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
        createTempDirectory: (_) async =>
            Directory('/tmp/fake-xcross-update-cleanup-success'),
        deleteDirectory: (_) async => throw StateError('cleanup failed'),
      );

      final resolved = await resolver.resolve(sha);

      expect(resolved.commitSha, sha);
    });

    test('treats any other fetchable ref as a commit kind', () async {
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/tags/pull/12/head',
            'refs/tags/pull/12/head^{}',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/pull/12/head',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const ['init'],
          workingDirectory: '/tmp/fake-xcross-update-2',
          result: _result(),
        ),
        FixtureGitCall(
          arguments: const [
            'fetch',
            '--depth=1',
            'https://github.com/arxdeus/xcross.git',
            'pull/12/head',
          ],
          workingDirectory: '/tmp/fake-xcross-update-2',
          result: _result(),
        ),
        FixtureGitCall(
          arguments: const ['rev-parse', 'FETCH_HEAD'],
          workingDirectory: '/tmp/fake-xcross-update-2',
          result: _result(stdout: '5555555555555555555555555555555555555555\n'),
        ),
      ]);
      final tempDirs = FixtureFakeTempDirectories([
        Directory('/tmp/fake-xcross-update-2'),
      ]);
      final deleted = <String>[];
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
        createTempDirectory: tempDirs.create,
        deleteDirectory: (directory) async => deleted.add(directory.path),
      );

      final resolved = await resolver.resolve('pull/12/head');

      expect(resolved.kind, GitUpdateRefKind.commit);
      expect(resolved.displayName, 'pull/12/head');
      expect(resolved.fetchRef, 'pull/12/head');
      expect(resolved.commitSha, '5555555555555555555555555555555555555555');
      expect(deleted, ['/tmp/fake-xcross-update-2']);
    });

    test('deletes the temporary directory when fallback fetch fails', () async {
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/tags/missing',
            'refs/tags/missing^{}',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/missing',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const ['init'],
          workingDirectory: '/tmp/fake-xcross-update-3',
          result: _result(),
        ),
        FixtureGitCall(
          arguments: const [
            'fetch',
            '--depth=1',
            'https://github.com/arxdeus/xcross.git',
            'missing',
          ],
          workingDirectory: '/tmp/fake-xcross-update-3',
          result: _result(
            exitCode: 128,
            stderr: 'fatal: could not find remote ref missing',
          ),
        ),
      ]);
      final tempDirs = FixtureFakeTempDirectories([
        Directory('/tmp/fake-xcross-update-3'),
      ]);
      final deleted = <String>[];
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
        createTempDirectory: tempDirs.create,
        deleteDirectory: (directory) async => deleted.add(directory.path),
      );

      await expectLater(
        () => resolver.resolve('missing'),
        throwsA(
          isA<XcrossError>().having(
            (e) => e.message,
            'message',
            contains('fatal: could not find remote ref missing'),
          ),
        ),
      );
      expect(deleted, ['/tmp/fake-xcross-update-3']);
    });

    test('cleanup failure does not replace the original fetch error', () async {
      final runner = FixtureFakeGitRunner([
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/tags/missing',
            'refs/tags/missing^{}',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const [
            'ls-remote',
            'https://github.com/arxdeus/xcross.git',
            'refs/heads/missing',
          ],
          result: _result(exitCode: 2),
        ),
        FixtureGitCall(
          arguments: const ['init'],
          workingDirectory: '/tmp/fake-xcross-update-cleanup-error',
          result: _result(),
        ),
        FixtureGitCall(
          arguments: const [
            'fetch',
            '--depth=1',
            'https://github.com/arxdeus/xcross.git',
            'missing',
          ],
          workingDirectory: '/tmp/fake-xcross-update-cleanup-error',
          result: _result(exitCode: 128, stderr: 'original fetch failed'),
        ),
      ]);
      final resolver = GitUpdateRefResolver(
        runner: fixtureRunner(LinuxHost(), log: fixtureLog()),
        run: runner.run,
        createTempDirectory: (_) async =>
            Directory('/tmp/fake-xcross-update-cleanup-error'),
        deleteDirectory: (_) async => throw StateError('cleanup failed'),
      );

      await expectLater(
        () => resolver.resolve('missing'),
        throwsA(
          isA<XcrossError>().having(
            (error) => error.message,
            'message',
            contains('original fetch failed'),
          ),
        ),
      );
    });
  });
}

ProcessResult _result({
  int exitCode = 0,
  String stdout = '',
  String stderr = '',
}) => ProcessResult(1, exitCode, stdout, stderr);

@internal
final class FixtureFakeGitRunner {
  FixtureFakeGitRunner(this._calls);

  final List<FixtureGitCall> _calls;
  final calls = <List<String>>[];

  Future<ProcessResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
  }) async {
    expect(executable, 'git');
    final index = calls.length;
    if (index >= _calls.length) {
      fail('unexpected git call: $arguments @ $workingDirectory');
    }
    final call = _calls[index];
    calls.add(arguments);
    expect(arguments, call.arguments);
    expect(workingDirectory, call.workingDirectory);
    return call.result;
  }
}

@internal
final class FixtureGitCall {
  const FixtureGitCall({
    required this.arguments,
    required this.result,
    this.workingDirectory,
  });

  final List<String> arguments;
  final ProcessResult result;
  final String? workingDirectory;
}

@internal
final class FixtureFakeTempDirectories {
  FixtureFakeTempDirectories(this._directories);

  final List<Directory> _directories;
  final prefixes = <String>[];

  Future<Directory> create(String prefix) async {
    prefixes.add(prefix);
    if (_directories.isEmpty) fail('unexpected temp directory request');
    return _directories.removeAt(0);
  }
}
