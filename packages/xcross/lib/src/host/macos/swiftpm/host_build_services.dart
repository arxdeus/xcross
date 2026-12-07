// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/host/shared/swiftpm/posix_host_build_services.dart';
import 'package:xcross/src/shared/swiftpm/macho_dylib_rewriter.dart';

@internal
final class MacOSSwiftPmHostBuildServices<T extends PlatformHostInterface>
    extends PosixSwiftPmHostBuildServices<T> {
  MacOSSwiftPmHostBuildServices({
    required super.target,
    required super.filesystem,
    required super.sdkIdentity,
  });
  @override
  Future<void> rewriteDylib(String path, Set<String> names) async {
    final file = filesystem.artifactFileSystem.file(path);
    final bytes = await file.readAsBytes();
    if (MachODylibRewriter.rewriteBytes(
      bytes,
      dylibName: p.basename(path),
      producedDylibNames: names,
      source: path,
    )) {
      await file.writeAsBytes(bytes, flush: true);
    }
  }
}
