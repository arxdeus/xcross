// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:darwin_sdk_kit/shared/tbd/tbd_linker_diagnostic.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/lld_linker_version.dart';
import 'package:xcross/src/shared/flutter/constants.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

/// Embeds the ObjC Runner.m source, compiles it with clang, and links it with
/// ld64.lld to produce the `Runner` executable for an iOS `.app` bundle.
///
/// This is the cross-platform equivalent of the Xcode-built Runner.
@internal
final class RunnerShim<T extends PlatformHostInterface> {
  RunnerShim(this.runtime);
  final FlutterBuildRuntime<T> runtime;

  /// Compile and link the Runner binary.
  ///
  /// [projectRoot]        — Flutter project root (used for output staging).
  /// [sdk]                — Resolved [DarwinSdk] (provides sysroot + ld64.lld).
  /// [flutterXcframework] — Path to `Flutter.xcframework`.
  /// [outputDir]          — Directory where `Runner` binary is written.
  /// [pluginsLibrary]     — Absolute path to the aggregate Flutter-plugins
  ///                        dylib (from `GeneratedPluginsPackage.build`), or
  ///                        null when the project has no Swift Package
  ///                        Manager plugins. When non-null, Runner.m calls
  ///                        into it for plugin registration instead of using
  ///                        an empty local stub, and it's linked directly
  ///                        into the Runner binary.
  ///
  /// Returns path to the linked `Runner` executable.
  Future<String> buildRunnerBinary({
    required String projectRoot,
    required DarwinSdk sdk,
    required String flutterXcframework,
    required String outputDir,
    required IosDeploymentTarget deploymentTarget,
    String? pluginsLibrary,
    List<String> nativeAssetFrameworks = const [],
    bool verbose = false,
  }) => runtime.runner.log.logStep('Compiling Runner', () async {
    final clang = await runtime.toolchain.resolveDarwinClang(
      runtime.sdkRepository.iosSdk(sdk, target: deploymentTarget.platform),
    );
    final iosSdk = runtime.sdkRepository.iosSdk(
      sdk,
      target: deploymentTarget.platform,
    );
    final flutterSlice = runtime.policy.selectEngineSlice(flutterXcframework);
    final subframeworks = p.join(iosSdk, 'System', 'Library', 'SubFrameworks');

    await runtime.host.fileSystem.directory(outputDir).create(recursive: true);
    final sourcePath = p.join(outputDir, 'Runner.m');
    final objectPath = p.join(outputDir, 'Runner.o');
    final outputPath = p.join(outputDir, 'Runner');

    await runtime.host.fileSystem
        .file(sourcePath)
        .writeAsString(
          runnerObjcSource(
            hasPlugins: pluginsLibrary != null,
            verbose: verbose,
          ),
        );

    await _compileObject(
      clang: clang,
      sourcePath: sourcePath,
      objectPath: objectPath,
      iosSdk: iosSdk,
      subframeworks: subframeworks,
      flutterSlice: flutterSlice,
      deploymentTarget: deploymentTarget,
    );

    // _sdkVersion() returns null whenever the un-versioned iPhoneOS.sdk
    // symlink is used (the standard install), so this fallback is what
    // reaches ld64.lld's -platform_version and lands in LC_BUILD_VERSION.
    final sdkVersion = _sdkVersion(iosSdk) ?? '26.5';
    await _linkBinary(
      ld64lld: await runtime.toolchain.resolveLd64Lld(),
      objectPath: objectPath,
      outputPath: outputPath,
      iosSdk: iosSdk,
      sdkBundle: sdk.swiftSdkPath,
      flutterSlice: flutterSlice,
      subframeworks: subframeworks,
      sdkVersion: sdkVersion,
      deploymentTarget: deploymentTarget,
      pluginsLibrary: pluginsLibrary,
      nativeAssetFrameworks: nativeAssetFrameworks,
    );

    if (!runtime.host.fileSystem.file(outputPath).existsSync()) {
      throw FlutterBuildError(
        'RunnerShim: clang/ld64.lld did not produce '
        'Runner at $outputPath',
      );
    }

    runtime.runner.makeExecutable(outputPath);
    final size = await runtime.host.fileSystem.file(outputPath).length();
    runtime.runner.log.logTrace(
      'Runner binary produced: $outputPath (${size ~/ 1024} KB)',
    );

    return outputPath;
  });

  /// Compile [sourcePath] to [objectPath] via clang.
  Future<void> _compileObject({
    required String clang,
    required String sourcePath,
    required String objectPath,
    required String iosSdk,
    required String subframeworks,
    required String flutterSlice,
    required IosDeploymentTarget deploymentTarget,
  }) async {
    runtime.runner.log.logTrace('[clang] compile Runner.m → Runner.o');
    await runtime.runner.runChecked(
      clang,
      compileArguments(
        sourcePath: sourcePath,
        objectPath: objectPath,
        iosSdk: iosSdk,
        subframeworks: subframeworks,
        flutterSlice: flutterSlice,
        deploymentTarget: deploymentTarget,
      ),
      inheritStdio: runtime.runner.log.isVerbose,
      label: 'clang',
    );
  }

  @visibleForTesting
  static List<String> compileArguments({
    required String sourcePath,
    required String objectPath,
    required String iosSdk,
    required String subframeworks,
    required String flutterSlice,
    required IosDeploymentTarget deploymentTarget,
  }) => [
    '-target',
    deploymentTarget.buildTriple,
    '-isysroot',
    iosSdk,
    '-F',
    subframeworks,
    '-F',
    flutterSlice,
    '-I',
    p.join(flutterSlice, 'Flutter.framework', 'Headers'),
    '-fobjc-arc',
    lldCompatibleLinkerVersionFlag,
    deploymentTarget.minimumVersionFlag,
    '-c',
    sourcePath,
    '-o',
    objectPath,
  ];

  /// Link [objectPath] to [outputPath] via ld64.lld. When [pluginsLibrary] is
  /// given, it's passed straight to the linker as an extra input file — its
  /// absolute path resolves the symbols directly, regardless of where it's
  /// later embedded for runtime (see [buildRunnerBinary] for the on-device
  /// loading story, handled via the existing `-rpath` below).
  Future<void> _linkBinary({
    required String ld64lld,
    required String objectPath,
    required String outputPath,
    required String iosSdk,
    required String sdkBundle,
    required String flutterSlice,
    required String subframeworks,
    required String sdkVersion,
    required IosDeploymentTarget deploymentTarget,
    String? pluginsLibrary,
    List<String> nativeAssetFrameworks = const [],
  }) async {
    runtime.runner.log.logTrace('[ld64.lld] link Runner.o → Runner');
    // An SDK whose text stubs still declare an architecture this linker
    // cannot parse fails here with a diagnostic that names a framework,
    // not the cause.
    await TbdLinkerDiagnostic.explainFailures(
      bundle: sdkBundle,
      wrap: FlutterBuildError.new,
      () => runtime.runner.runChecked(
        ld64lld,
        linkArguments(
          objectPath: objectPath,
          outputPath: outputPath,
          iosSdk: iosSdk,
          flutterSlice: flutterSlice,
          subframeworks: subframeworks,
          sdkVersion: sdkVersion,
          deploymentTarget: deploymentTarget,
          pluginsLibrary: pluginsLibrary,
          nativeAssetFrameworks: nativeAssetFrameworks,
        ),
        inheritStdio: runtime.runner.log.isVerbose,
        label: 'ld64.lld',
      ),
    );
  }

  @visibleForTesting
  static List<String> linkArguments({
    required String objectPath,
    required String outputPath,
    required String iosSdk,
    required String flutterSlice,
    required String subframeworks,
    required String sdkVersion,
    required IosDeploymentTarget deploymentTarget,
    String? pluginsLibrary,
    List<String> nativeAssetFrameworks = const [],
  }) => [
    '-arch',
    'arm64',
    '-platform_version',
    deploymentTarget.linkerPlatform,
    deploymentTarget.version,
    sdkVersion,
    '-syslibroot',
    iosSdk,
    '-o',
    outputPath,
    objectPath,
    ?pluginsLibrary,
    '-F',
    flutterSlice,
    '-F',
    p.join(iosSdk, 'System', 'Library', 'Frameworks'),
    '-F',
    subframeworks,
    '-framework',
    'Flutter',
    for (final framework in nativeAssetFrameworks) ...[
      '-F',
      p.dirname(framework),
      '-needed_framework',
      p.basenameWithoutExtension(framework),
    ],
    '-framework',
    'UIKit',
    '-framework',
    'Foundation',
    '-lobjc',
    '-lc',
    '-rpath',
    '@executable_path/Frameworks',
  ];

  /// Version number from an SDK dir name: `iPhoneOS17.5.sdk` → `17.5`.
  static String? _sdkVersion(String sdkPath) {
    final name = p.basenameWithoutExtension(sdkPath);
    final match = RegExp(r'^iPhone(?:OS|Simulator)([0-9.]+)$').firstMatch(name);
    final version = match?.group(1) ?? '';
    return version.isEmpty ? null : version;
  }

  /// Minimal ObjC Runner that boots Flutter via FlutterAppDelegate.
  ///
  /// When [hasPlugins] is false (the common, today's-behaviour case), this is
  /// byte-identical to the original hardcoded template: a local, empty
  /// `GeneratedPluginRegistrant` stub, so projects without Swift Package
  /// Manager plugins are entirely unaffected.
  ///
  /// When [hasPlugins] is true, the local stub is replaced by a plain
  /// `extern` forward declaration of the `@_cdecl`-exported registrant
  /// symbol from the generated Flutter-plugins dylib (see
  /// `GeneratedPluginsPackage` in ios_plugin_package.dart) — no
  /// generated-header or clang-modules setup needed, just a normal C symbol
  /// resolved at link time by [_linkBinary].
  @visibleForTesting
  static String runnerObjcSource({
    required bool hasPlugins,
    required bool verbose,
  }) =>
      '''
#import <UIKit/UIKit.h>
#import <Flutter/Flutter.h>

${hasPlugins ? _pluginsExternDeclaration : _emptyPluginRegistrantStub}
@interface SceneDelegate : FlutterSceneDelegate
@end

@interface AppDelegate : FlutterAppDelegate <FlutterImplicitEngineDelegate>
@end
@implementation AppDelegate
// iOS 27 traps apps that don't adopt the scene lifecycle (TN3187). The
// Info.plist manifest already names SceneDelegate; vending it here too keeps
// the application role ours even if the plist manifest is unusable. Other
// roles (e.g. a plugin's CarPlay scene) keep their manifest configuration.
- (UISceneConfiguration*)application:(UIApplication*)application configurationForConnectingSceneSession:(UISceneSession*)connectingSceneSession options:(UISceneConnectionOptions*)options API_AVAILABLE(ios(13.0)) {
  if ([connectingSceneSession.role isEqualToString:UIWindowSceneSessionRoleApplication]) {
    UISceneConfiguration* configuration = [[UISceneConfiguration alloc] initWithName:@"flutter" sessionRole:connectingSceneSession.role];
    configuration.sceneClass = [UIWindowScene class];
    configuration.delegateClass = [SceneDelegate class];
    return configuration;
  }
  if ([FlutterAppDelegate instancesRespondToSelector:_cmd]) {
    return [super application:application configurationForConnectingSceneSession:connectingSceneSession options:options];
  }
  return connectingSceneSession.configuration;
}
- (BOOL)application:(UIApplication*)application didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
  ${verbose ? 'NSLog(@"[xcross] application launch started");' : ''}
  BOOL launched = [super application:application didFinishLaunchingWithOptions:launchOptions];
  ${verbose ? 'NSLog(@"[xcross] FlutterAppDelegate didFinishLaunching returned: %@", launched ? @"YES" : @"NO");' : ''}
  return launched;
}
- (void)didInitializeImplicitFlutterEngine:(NSObject<FlutterImplicitEngineBridge>*)engineBridge {
  ${verbose ? 'NSLog(@"[xcross] Flutter engine initialized; registering plugins");' : ''}
  ${hasPlugins ? '${GeneratedPluginsConstants.registrantSymbol}(engineBridge.pluginRegistry);' : '[GeneratedPluginRegistrant registerWithRegistry:engineBridge.pluginRegistry];'}
  ${verbose && !hasPlugins ? 'NSLog(@"[xcross] plugin registration summary: 0 attempted, 0 registered, 0 failed");' : ''}
  ${verbose ? 'NSLog(@"[xcross] plugin registration completed");' : ''}
}
@end

@implementation SceneDelegate
- (void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)session options:(UISceneConnectionOptions*)connectionOptions {
  if (![scene isKindOfClass:[UIWindowScene class]]) return;
  UIWindowScene* windowScene = (UIWindowScene*)scene;
  FlutterViewController* flutterViewController = [[FlutterViewController alloc] initWithProject:nil nibName:nil bundle:nil];
  [flutterViewController setFlutterViewDidRenderCallback:^{
    NSLog(@"[xcross] first Flutter frame rendered");
  }];
  UIWindow* window = [[UIWindow alloc] initWithWindowScene:windowScene];
  window.rootViewController = flutterViewController;
  self.window = window;
  [window makeKeyAndVisible];
  [super scene:scene willConnectToSession:session options:connectionOptions];
}
@end

int main(int argc, char * argv[]) {
  @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"AppDelegate"); }
}
''';

  /// Empty registrant stub — today's behaviour, used when there are no Swift
  /// Package Manager plugins to register.
  static const _emptyPluginRegistrantStub = '''
@interface GeneratedPluginRegistrant : NSObject
+ (void)registerWithRegistry:(NSObject<FlutterPluginRegistry>*)registry;
@end
@implementation GeneratedPluginRegistrant
+ (void)registerWithRegistry:(NSObject<FlutterPluginRegistry>*)registry {}
@end
''';

  /// Forward declaration of the generated Swift registrant's `@_cdecl`
  /// symbol — plain C linkage, so no header import or `-fmodules` is needed.
  static const _pluginsExternDeclaration =
      'extern void ${GeneratedPluginsConstants.registrantSymbol}'
      '(NSObject<FlutterPluginRegistry>* registry);\n';
}
