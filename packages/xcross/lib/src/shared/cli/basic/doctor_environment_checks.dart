// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:apple_developer_kit/host/shared/apple_host_services.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_client.dart';
import 'package:apple_developer_kit/shared/appstoreconnect/asc_config.dart';
import 'package:apple_developer_kit/shared/grandslam/grandslam_session_store.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:dart_mobile_device/shared/diagnostics/device_probe.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk_repository.dart';
import 'package:darwin_sdk_kit/shared/toolchain/darwin_toolchain_resolver.dart';
import 'package:darwin_sdk_kit/target/shared/ios_build_platform.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/cli/basic/doctor_models.dart';
import 'package:xcross/src/shared/cocoapods/pod_install.dart';
import 'package:xcross/src/shared/sdk/xcode_swift_requirement.dart';
import 'package:xcross/src/shared/toolchain/path_linker_guard.dart';

@internal
final class DoctorEnvironmentChecks<T extends PlatformHostInterface> {
  DoctorEnvironmentChecks({
    required this.hostPlatform,
    required this.buildPlatform,
    required this.appleHostServices,
    required this.runner,
    required this.repository,
    required this.toolchain,
    required this.deviceDiagnostics,
    required this.sdkMismatch,
    required this.sdkToolchainIdentity,
    required this.createAppleHttpClient,
    this.minimumSwift,
    this.swiftInstallGuidance,
    this.swiftEnvironmentChecks,
    this.configuredPath = const [],
    this.llvmPathHint,
  });
  final http.Client Function() createAppleHttpClient;
  final T hostPlatform;
  final IosBuildPlatformInterface buildPlatform;
  final AppleHostServices appleHostServices;
  final ProcessRunner<T> runner;
  final DarwinSdkRepository<T> repository;
  final DarwinToolchainResolver<T> toolchain;
  final DeviceDiagnostics deviceDiagnostics;
  final Future<String?> Function(String bundle) sdkMismatch;
  final Future<Map<String, String>> Function() sdkToolchainIdentity;
  final Future<List<DoctorCheck>> Function()? swiftEnvironmentChecks;
  final (int, int)? minimumSwift;
  final String? swiftInstallGuidance;
  final List<String> configuredPath;
  final String? llvmPathHint;

  static const _requiredTools = ['swift', 'clang++'];
  static const _llvmProbeTimeout = Duration(seconds: 5);

  DoctorCheck hostSupport() =>
      DoctorCheck.success('Host', '${hostPlatform.name} is supported.');

  /// The shared Swift and iOS environment: the Swift toolchain that
  /// drives SwiftPM, its host environment, and the iOS compiler, linker and
  /// SDK it builds against.
  Future<List<DoctorCheck>> iosToolchain() async {
    final checks = <DoctorCheck>[hostSupport()];
    for (final tool in _requiredTools) {
      checks.add(await _tool(tool));
    }
    if (await swiftBelowHostMinimum() case final problem?) {
      checks.add(DoctorCheck.failure('Swift version', problem));
    }
    checks.addAll(await _swiftEnvironment());
    checks.add(await _iosClang());
    checks.add(await iosLinker());
    checks.addAll(await configuredPathLinkers());
    checks.add(await darwinSdk());
    return checks;
  }

  Future<List<DoctorCheck>> _swiftEnvironment() async {
    final run = swiftEnvironmentChecks;
    if (run == null) return const [];
    try {
      return await run();
    } on Object catch (error) {
      return [DoctorCheck.failure('Swift environment', '$error')];
    }
  }

  Future<List<DoctorCheck>> cocoaPods() async => [
    await _optionalTool('Ruby', 'ruby'),
    await _optionalTool('CocoaPods', 'pod'),
  ];

  Future<DoctorCheck> _optionalTool(String label, String command) async {
    try {
      final path = await findRubyCommand(
        runner,
        command,
        useConfiguration: false,
      );
      if (path != null) return DoctorCheck.success(label, 'Found', path: path);
    } on Object catch (error) {
      return DoctorCheck.warning(label, 'Could not check `$command`: $error');
    }
    return DoctorCheck.warning(
      label,
      '`$command` not found on PATH. Only needed for projects using CocoaPods.',
    );
  }

  Future<DoctorCheck> _tool(String name) async {
    final path = await runner.which(
      name,
      extraDirectories: toolchain.llvmToolDirs(),
    );
    return path == null
        ? DoctorCheck.failure(
            name,
            'Not found. Run `xcross setup` after installing Swift.',
          )
        : DoctorCheck.success(name, 'Found', path: path);
  }

  /// Use the canonical executable SwiftPM will put in its toolset, not the
  /// PATH entry, which could be a symlink to a version-manager dispatcher.
  Future<DoctorCheck> swiftPmLibrarian(Future<String> Function() resolve) =>
      _llvmTool('SwiftPM archiver', resolve);

  Future<DoctorCheck> llvmLipo(Future<String?> Function() resolve) =>
      _llvmTool('llvm-lipo', resolve);

  Future<DoctorCheck> llvmStrip() => _llvmTool(
    'llvm-strip',
    () => toolchain.locateLlvmTool('llvm-strip'),
    missingWarning:
        'App.framework keeps its local symbols in profile and '
        'release builds.',
  );

  String get _llvmHint =>
      llvmPathHint ??
      'Run `xcross setup` or put the LLVM bin directory before '
          'version-manager shims on PATH.';

  Future<DoctorCheck> _llvmTool(
    String name,
    Future<String?> Function() resolve, {
    String? missingWarning,
  }) async {
    String? path;
    DoctorCheck problem(String message) =>
        DoctorCheck.failure(name, '$message $_llvmHint', path: path);

    try {
      path = await resolve();
      if (path == null) {
        return missingWarning == null
            ? problem('Not found.')
            : DoctorCheck.warning(
                name,
                'Not found. $missingWarning $_llvmHint',
              );
      }
      final result = await runner.run(path, const [
        '--version',
      ], timeout: _llvmProbeTimeout);
      final version = RegExp(
        r'\bLLVM version[^\r\n]*',
        caseSensitive: false,
      ).firstMatch('${result.stdout}\n${result.stderr}')?.group(0);
      if (result.exitCode != 0 || version == null) {
        final basename = hostPlatform.paths.context.basenameWithoutExtension(
          path,
        );
        if (basename == 'swiftly') {
          return problem('Resolved to the swiftly dispatcher instead of LLVM.');
        }
        return problem('`--version` did not identify a working LLVM tool.');
      }
      return DoctorCheck.success(name, version, path: path);
    } on Object catch (error) {
      return problem('Could not check the LLVM tool: $error');
    }
  }

  Future<DoctorCheck> _iosClang() async {
    try {
      return DoctorCheck.success(
        'iOS clang',
        'Ready',
        path: await _resolveIosClang(),
      );
    } on Object catch (error) {
      return DoctorCheck.failure('iOS clang', error.toString());
    }
  }

  Future<DoctorCheck> iosLinker() async {
    final String path;
    try {
      path = await _resolveIosLinker();
    } on Object catch (error) {
      return DoctorCheck.failure('iOS linker', error.toString());
    }
    final problem = await toolchain.selectorStubDefect(path);
    if (problem != null) {
      return DoctorCheck.warning('iOS linker', problem, path: path);
    }
    final extra = await _ld64LldDetail(path);
    return DoctorCheck.success(
      'iOS linker',
      extra == null ? 'Ready' : 'Ready ($extra)',
      path: path,
    );
  }

  /// Warns when a configured `environment.PATH` entry contains an `ld64.lld`
  /// that cannot link for iOS or has the repairable selector-stub defect.
  Future<List<DoctorCheck>> configuredPathLinkers() async => [
    for (final problem in await PathLinkerGuard(
      toolchain,
    ).configuredProblems(configuredPath))
      DoctorCheck.warning(
        'Configured PATH',
        _configuredPathLinkerMessage(problem),
        path: problem.entry,
      ),
  ];

  static String _configuredPathLinkerMessage(
    ConfiguredPathLinkerProblem problem,
  ) {
    final reason = problem.reason.trim();
    return switch (problem.kind) {
      PathLinkerProblemKind.cannotLinkIos =>
        '[toolchain.path_linker_unusable] [${problem.entry}] '
            'ld64.lld cannot link iOS: '
            '${reason.endsWith('.') ? reason : '$reason.'} '
            'Remove it from environment.PATH in your xcross config.',
      PathLinkerProblemKind.selectorStubDefect =>
        '[toolchain.path_linker_unusable] [${problem.entry}] $reason',
    };
  }

  /// `LLD <major>.<minor>`, so a healthy linker still reports which one it
  /// is: the selector-stub warning names a bad version, but without this a
  /// good one is indistinguishable from an unknown one.
  Future<String?> _ld64LldDetail(String path) async {
    final version = await toolchain.ld64LldVersion(path);
    return version == null ? null : 'LLD ${version.$1}.${version.$2}';
  }

  Future<String> _resolveIosClang() {
    final sdk = repository.current();
    if (sdk == null) throw StateError('Darwin SDK is not installed.');
    return toolchain.resolveDarwinClang(
      repository.iosSdk(sdk, target: buildPlatform),
    );
  }

  Future<String> _resolveIosLinker() {
    final sdk = repository.current();
    if (sdk == null) throw StateError('Darwin SDK is not installed.');
    return toolchain.resolveLd64Lld();
  }

  Future<DoctorCheck> darwinSdk() async {
    final path = repository.installBundle;
    if (!repository.isValidBundle(path)) {
      return const DoctorCheck.failure(
        'Darwin SDK',
        'Missing or incomplete. Run `xcross sdk install <Xcode.xip>`.',
      );
    }
    final mismatch = await sdkMismatch(path);
    if (mismatch != null) {
      return DoctorCheck.failure(
        'Darwin SDK',
        '$mismatch Reinstall it with `xcross sdk install <Xcode.xip>`.',
      );
    }
    final tooOld = await swiftTooOldForSdk(path);
    if (tooOld != null) return DoctorCheck.failure('Darwin SDK', tooOld);
    // Repairs a bundle installed before xcross rewrote text stubs, so
    // `doctor` reports the SDK the build will actually get rather than the
    // one on disk a moment ago.
    final patched = repository.patch.ensureApplied(path);
    return DoctorCheck.success(
      'Darwin SDK',
      patched == 0
          ? 'Installed'
          : 'Installed (rewrote $patched text stubs for this linker)',
      path: path,
    );
  }

  /// Why the installed SDK's Xcode generation outruns the host Swift, or null
  /// when the pair is fine or cannot be judged.
  ///
  /// Reported separately from [SdkInstall.hostToolchainMismatch]: that one
  /// asks whether Swift *changed* since the install, while this asks whether
  /// the Swift now on PATH is new enough for this SDK at all. A host that
  /// downgraded Swift, or installed an Xcode 27 SDK with an older `xcross`
  /// that did not yet check, only hears about it here.
  Future<String?> swiftTooOldForSdk(String bundle) async {
    final int? xcodeMajor;
    try {
      xcodeMajor = XcodeSwiftRequirement.xcodeMajorFromSdkPath(
        repository.iosSdk(DarwinSdk(bundle), target: buildPlatform),
      );
    } on Object catch (error) {
      runner.log.logTrace(
        'Could not read the installed iPhoneOS SDK version: $error',
      );
      return null;
    }
    if (xcodeMajor == null) return null;
    if (XcodeSwiftRequirement.minimumSwift(xcodeMajor) == null) return null;
    final Map<String, String> identity;
    try {
      identity = await sdkToolchainIdentity();
    } on Object catch (error) {
      runner.log.logTrace(
        'Could not identify the host Swift toolchain: $error',
      );
      return null;
    }
    return XcodeSwiftRequirement.mismatchWithHint(
      xcodeMajor: xcodeMajor,
      swiftVersionOutput: identity['version'] ?? '',
      swiftPath: identity['swift'],
    );
  }

  /// Why the Swift on PATH is older than this host supports, or null when it
  /// is new enough, the host sets no floor, or the version cannot be read.
  Future<String?> swiftBelowHostMinimum() async {
    if (minimumSwift == null) return null;
    final Map<String, String> identity;
    try {
      identity = await sdkToolchainIdentity();
    } on Object catch (error) {
      runner.log.logTrace(
        'Could not identify the host Swift toolchain: $error',
      );
      return null;
    }
    return XcodeSwiftRequirement.hostFloorMismatch(
      minimum: minimumSwift,
      swiftVersionOutput: identity['version'] ?? '',
      swiftPath: identity['swift'],
      installHint: swiftInstallGuidance,
    );
  }

  /// Device tooling, signing credentials and connected devices: what `run`
  /// needs beyond a successful build, shared by every framework.
  Future<List<DoctorCheck>> deployment() async {
    final deviceTools = await _deviceTools();
    if (deviceTools.status == DoctorStatus.failure) return [deviceTools];

    final checks = <DoctorCheck>[deviceTools, await _authentication()];
    try {
      checks.addAll(await devices(await deviceDiagnostics.devices()));
    } on Object catch (error) {
      checks.add(DoctorCheck.warning('Device', 'Discovery failed: $error'));
    }
    return checks;
  }

  Future<DoctorCheck> _deviceTools() async {
    try {
      final executable = await deviceDiagnostics.resolveExecutable();
      return DoctorCheck.success('Device tools', 'Found', path: executable);
    } on Object catch (error) {
      return DoctorCheck.failure('Device tools', '$error');
    }
  }

  Future<List<DoctorCheck>> devices(List<Device> found) async {
    if (found.isEmpty) {
      return const [
        DoctorCheck.warning('Device', 'No connected iOS device found.'),
      ];
    }
    final checks = <DoctorCheck>[];
    for (final device in found) {
      checks.add(
        _deviceCheck(device, await deviceDiagnostics.osMajorVersion(device)),
      );
    }
    return checks;
  }

  static DoctorCheck _deviceCheck(Device device, int? osMajor) {
    final label = '${device.name} (${device.udid})';
    if (osMajor == null) {
      return DoctorCheck.warning(
        'Device',
        '$label: could not read the iOS version.',
      );
    }
    if (osMajor < 17) {
      return DoctorCheck.failure(
        'Device',
        '$label runs iOS $osMajor; iOS 17 or later is required.',
      );
    }
    return DoctorCheck.success('Device', '$label runs iOS $osMajor.');
  }

  Future<DoctorCheck> _authentication() async {
    final appleId = await _appleIdAuthentication();
    if (appleId != null) return appleId;
    final appStoreConnect = await _appStoreConnectAuthentication();
    return appStoreConnect;
  }

  Future<DoctorCheck?> _appleIdAuthentication() async {
    try {
      final session = await GrandSlamSessionStore(
        hostServices: appleHostServices,
      ).load();
      if (session == null || session.isExpired) return null;
      if (session.anisetteProvider == kLegacyAdiProviderId) {
        return const DoctorCheck.failure(
          'Authentication',
          'Apple ID session uses local Android ADI anisette, which is no '
              'longer supported. Run `xcross auth --apple-id <email>` again.',
        );
      }
      return const DoctorCheck.success(
        'Authentication',
        'Apple ID session is available.',
      );
    } on Object catch (error) {
      return DoctorCheck.failure(
        'Authentication',
        'Apple ID session is unusable: $error',
      );
    }
  }

  Future<DoctorCheck> _appStoreConnectAuthentication() async {
    final path = AscCredentials.defaultConfigPath(
      hostServices: appleHostServices,
    );
    if (!appleHostServices.host.fileSystem.file(path).existsSync()) {
      return const DoctorCheck.failure(
        'Authentication',
        'No credentials found. Run `xcross auth`.',
      );
    }
    try {
      final credentials = await AscCredentialsLoader(
        hostServices: appleHostServices,
      ).load(path: path);
      final client = AscClient(
        credentials,
        httpClient: createAppleHttpClient(),
      );
      try {
        await client.listDevices();
      } finally {
        client.close();
      }
      return const DoctorCheck.success(
        'Authentication',
        'App Store Connect credentials are valid.',
      );
    } on Object catch (error) {
      return DoctorCheck.failure(
        'Authentication',
        'App Store Connect credentials are unusable: $error',
      );
    }
  }
}
