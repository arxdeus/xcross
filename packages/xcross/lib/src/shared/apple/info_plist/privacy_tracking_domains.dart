import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_pipeline.dart';

@internal
abstract final class PrivacyTrackingDomains {
  static const _key = 'NSPrivacyTrackingDomains';

  static Future<void> merge(
    InfoPlistDict plist, {
    required HostFileSystemInterface fileSystem,
    required p.Context paths,
    required String bundleDir,
  }) async {
    final manifests = <String>[];
    final pending = [bundleDir];
    while (pending.isNotEmpty) {
      final directory = fileSystem.directory(pending.removeLast());
      await for (final entry in directory.list(followLinks: false)) {
        if (entry is Directory) {
          final suffix = paths.extension(entry.path).toLowerCase();
          if (suffix != '.appex' && suffix != '.app') pending.add(entry.path);
        } else if (entry is File &&
            paths.basename(entry.path) == 'PrivacyInfo.xcprivacy') {
          manifests.add(entry.path);
        }
      }
    }

    final existing = plist[_key];
    final domains = <String>{
      if (existing is List) ...existing.whereType<String>(),
    };
    manifests.sort();
    for (final path in manifests) {
      final bytes = await fileSystem.file(path).readAsBytes();
      final values = InfoPlistPipeline.parseBytes(bytes, source: path)[_key];
      if (values is List) {
        domains.addAll(
          values
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty),
        );
      }
    }
    if (domains.isNotEmpty) plist[_key] = domains.toList();
  }
}
