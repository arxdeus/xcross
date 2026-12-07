// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/checkout_attributes.dart';
import 'package:xcross/src/shared/swiftpm/checkout_containment.dart';
import 'package:xcross/src/shared/swiftpm/checkout_link_creator.dart';
import 'package:xcross/src/shared/swiftpm/checkout_link_policy.dart';
import 'package:xcross/src/shared/swiftpm/checkout_stamp.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/process_policy.dart';

@internal
final class SwiftPmCheckoutLinks<T extends PlatformHostInterface> {
  const SwiftPmCheckoutLinks({
    required this.runner,
    required this.fileSystem,
    required this.stamps,
    required this.attributes,
    required this.linkCreator,
    required this.policy,
  });
  final ProcessRunner<T> runner;
  final SwiftPmArtifactFileSystem fileSystem;
  final SwiftPmCheckoutStampValidator stamps;
  final SwiftPmCheckoutAttributes attributes;
  final SwiftPmCheckoutLinkCreator linkCreator;
  final SwiftPmCheckoutGitPolicy policy;
  static const _stampKindSymlink = 'symlink';
  Future<bool> materializeAsSymlinks(
    String root,
    Map<String, String> links,
    Map<String, String> targets,
    Map<String, String> resolved,
    String git,
    List<Map<String, Object?>> records,
  ) async {
    final containment = SwiftPmCheckoutContainment(fileSystem);
    for (final link in links.keys) {
      containment.validateDestination(root, link);
      containment.validateLinkTarget(
        root,
        link,
        targets[link]!,
        indexedTargets: targets,
      );
      containment.validateTarget(root, resolved[link]!);
    }
    String linkText(String link) => policy.linkText(targets[link]!);
    bool intact(String link) =>
        stamps.linkIntact(link, _stampKindSymlink, linkText(link));

    final pending = [
      for (final link in links.keys)
        if (!intact(link)) link,
    ];
    for (final link in links.keys) {
      records.add({
        'path': link,
        'kind': _stampKindSymlink,
        'target': linkText(link),
        'directory': fileSystem.directory(resolved[link]!).existsSync()
            ? true
            : fileSystem.file(resolved[link]!).existsSync()
            ? false
            : null,
      });
    }
    if (pending.isEmpty) return false;

    final checkout = await runner.start(git, [
      '-c',
      'core.symlinks=true',
      ...SwiftPmProcessPolicy.checkoutLineEndingArguments,
      ...policy.checkoutArguments,
      '-C',
      root,
      'checkout',
      '--force',
      '--pathspec-from-file=-',
      '--pathspec-file-nul',
      '--',
    ]);
    final stderrFuture = checkout.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final outputFuture = checkout.stdout.drain<void>();
    checkout.stdin.write(
      pending.map((link) => p.relative(link, from: root)).join('\u0000'),
    );
    await checkout.stdin.close();
    final stderr = await stderrFuture;
    await outputFuture;
    if (await checkout.exitCode != 0) {
      throw SwiftPmError(
        'Could not restore symlinks in SwiftPM checkout $root: $stderr',
      );
    }

    for (final link in pending) {
      if (intact(link)) continue;
      final type = fileSystem.typeSync(link, followLinks: false);
      if (type == FileSystemEntityType.link ||
          (type != FileSystemEntityType.notFound &&
              await fileSystem.isLinkOrReparsePoint(link))) {
        await fileSystem.deleteAlias(link);
      } else if (type == FileSystemEntityType.directory) {
        fileSystem.directory(link).deleteSync(recursive: true);
      } else if (type != FileSystemEntityType.notFound) {
        await attributes.clear(link);
        fileSystem.file(link).deleteSync();
      }
      linkCreator.create(link, linkText(link));
      if (!intact(link)) {
        throw SwiftPmError(
          'Could not create symlink in SwiftPM checkout: $link -> '
          '${linkText(link)}',
        );
      }
    }
    return true;
  }
}
