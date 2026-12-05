import 'package:meta/meta.dart';
import 'package:xcross/src/shared/config/config.dart';

/// Toolchain directories a setup script reported through the file named by
/// `XCROSS_SETUP_RESULT`, one `key=value` per line.
@internal
final class SetupResult {
  const SetupResult({this.llvm = const [], this.swift});

  factory SetupResult.parse(
    String contents, {
    void Function(String line)? onUnknown,
  }) {
    final llvm = <String>[];
    String? swift;
    for (final raw in contents.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final separator = line.indexOf('=');
      final key = separator < 0 ? line : line.substring(0, separator).trim();
      final value = separator < 0 ? '' : line.substring(separator + 1).trim();
      switch (key) {
        case 'llvm' when value.isNotEmpty:
          if (!llvm.contains(value)) llvm.add(value);
        case 'swift' when value.isNotEmpty:
          swift = value;
        default:
          onUnknown?.call(line);
      }
    }
    return SetupResult(llvm: List.unmodifiable(llvm), swift: swift);
  }

  static const environmentVariable = 'XCROSS_SETUP_RESULT';

  final List<String> llvm;
  final String? swift;

  bool get isEmpty => llvm.isEmpty && swift == null;

  /// [toolchains] with this result applied (llvm appended, swift replaced),
  /// and a description of each change.
  ({XcrossConfigToolchains toolchains, List<String> changes}) applyTo(
    XcrossConfigToolchains toolchains,
  ) {
    final changes = <String>[];
    final merged = [...toolchains.llvm];
    for (final directory in llvm) {
      if (merged.contains(directory)) continue;
      merged.add(directory);
      changes.add('toolchains.llvm += $directory');
    }
    final newSwift = swift ?? toolchains.swift;
    if (newSwift != toolchains.swift) {
      changes.add('toolchains.swift = $newSwift');
    }
    return (
      toolchains: XcrossConfigToolchains(swift: newSwift, llvm: merged),
      changes: changes,
    );
  }
}
