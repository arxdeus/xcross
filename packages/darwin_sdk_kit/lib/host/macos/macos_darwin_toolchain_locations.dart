import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/host/shared/darwin_toolchain_locations.dart';

final class MacOSDarwinToolchainLocations
    implements DarwinToolchainLocationsInterface {
  const MacOSDarwinToolchainLocations(this.host);
  final MacOSHostInterface host;
  @override
  List<String> llvmToolDirectories() => const [];
  @override
  String get linkerInstallationHint =>
      'Install LLVM lld 19 or newer with `xcross setup`, then put ld64.lld on PATH or add its directory to `toolchains.llvm` in the xcross config.';
  @override
  String get clangInstallationHint =>
      'Install LLVM with `xcross setup`, then put clang on PATH or add its directory to `toolchains.llvm` in the xcross config.';
}
