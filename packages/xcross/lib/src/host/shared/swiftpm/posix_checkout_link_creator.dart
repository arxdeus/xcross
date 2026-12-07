// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:meta/meta.dart';
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/checkout_link_creator.dart';

@internal
final class PosixSwiftPmCheckoutLinkCreator
    implements SwiftPmCheckoutLinkCreator {
  const PosixSwiftPmCheckoutLinkCreator(this.fileSystem);
  final SwiftPmArtifactFileSystem fileSystem;
  @override
  void create(String link, String target) =>
      fileSystem.link(link).createSync(target);
}
