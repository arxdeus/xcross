import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// Whether [path] is a Swift source of the SwiftUI host in [hostDirectory]
/// (the iOS app directory, `<root>/iosApp` or a nested `<root>/<dir>/iosApp`)
/// that discovery reads.
///
/// Discovery and `compose run --watch` must agree on this set: a `.swift`
/// file discovery ignores (Xcode previews, test targets, CocoaPods or
/// Carthage checkouts) cannot change the build, so watching it would only
/// trigger a Kotlin/Native rebuild that produces the same app.
@internal
bool isSwiftHostSource(String path, {required String hostDirectory}) {
  if (p.extension(path) != '.swift') return false;
  if (!p.isWithin(hostDirectory, path)) return false;
  return !p
      .split(p.relative(path, from: hostDirectory))
      .any(isExcludedSwiftHostSegment);
}

/// Whether [hostDirectory] holds at least one [isSwiftHostSource] file
/// outside hidden directories such as xcross's own `.build`.
@internal
bool containsSwiftHostSource(
  HostFileSystemInterface files,
  String hostDirectory,
) {
  final pending = [files.directory(hostDirectory)];
  while (pending.isNotEmpty) {
    final List<FileSystemEntity> entries;
    try {
      entries = pending.removeLast().listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    for (final entry in entries) {
      if (entry is Directory) {
        final name = p.basename(entry.path);
        if (!name.startsWith('.') && !isExcludedSwiftHostSegment(name)) {
          pending.add(entry);
        }
      } else if (entry is File &&
          isSwiftHostSource(entry.path, hostDirectory: hostDirectory)) {
        return true;
      }
    }
  }
  return false;
}

/// Path segments whose Swift files are never part of the host xcross
/// compiles: Xcode preview assets, unit and UI test targets, and third-party
/// dependency checkouts that xcross does not link.
@internal
bool isExcludedSwiftHostSegment(String segment) =>
    segment == 'Preview Content' ||
    segment == 'Pods' ||
    segment == 'Carthage' ||
    segment.endsWith('Tests');
