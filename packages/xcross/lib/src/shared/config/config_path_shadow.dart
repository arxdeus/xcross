import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/config/config.dart';

/// Finds `environment.PATH` entries that put a `clang`, `clang++` or
/// `ld64.lld` ahead of the one `xcross flutter doctor` selects for iOS.
///
/// Child processes such as native-assets hooks run those tools from `PATH`,
/// so a Swift toolchain's `bin` listed there makes them pick its host-only
/// clang and lld even though xcross itself resolves a stock LLVM.
/// ([#148](https://github.com/arxdeus/xcross/issues/148))
@internal
final class ConfigPathShadowCheck<T extends PlatformHostInterface> {
  ConfigPathShadowCheck({
    required this.runner,
    required this.toolchain,
    required this.iosSysroot,
  });

  final ProcessRunner<T> runner;
  final DarwinToolchainResolver<T> toolchain;

  /// The iPhoneOS SDK sysroot clang is probed against, or null when no Darwin
  /// SDK is installed (the clang checks are skipped then).
  final Future<String?> Function() iosSysroot;

  /// One human-readable warning per shadowed tool, empty when none is.
  Future<List<String>> warnings(XcrossConfig config) async {
    // TODO(shadow-check lane): implement.
    return const [];
  }
}
