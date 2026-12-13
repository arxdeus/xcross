// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:darwin_sdk_kit/shared/sdk/darwin_sdk.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build/apple_native_toolchain.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/flutter/constants.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/flutter_build_runtime.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

/// Embeds the ObjC Runner.m source, compiles it with clang, and links it with
/// ld64.lld to produce the `Runner` executable for an iOS `.app` bundle.
///
/// This is the cross-platform equivalent of the Xcode-built Runner.
@internal
final class RunnerShim<T extends PlatformHostInterface> {
  RunnerShim(this.runtime, {this.pods});
  final FlutterPodArtifacts? pods;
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
    List<String> pluginLinkArguments = const [],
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
    final subframeworks = darwinSubframeworksDir(iosSdk);

    await runtime.host.fileSystem.directory(outputDir).create(recursive: true);
    final sourcePath = p.join(outputDir, 'Runner.m');
    final outputPath = p.join(outputDir, 'Runner');

    await runtime.host.fileSystem
        .file(sourcePath)
        .writeAsString(
          runnerObjcSource(
            hasPlugins: pluginsLibrary != null,
            hasPods: pods?.registrant != null,
            verbose: verbose,
          ),
        );

    // darwinSdkVersion() returns null whenever the un-versioned iPhoneOS.sdk
    // symlink is used (the standard install), so this fallback is what
    // reaches ld64.lld's -platform_version and lands in LC_BUILD_VERSION.
    final sdkVersion = darwinSdkVersion(iosSdk) ?? defaultDarwinSdkVersion;
    final ld64lld = await runtime.toolchain.resolveLd64Lld();
    final nativeToolchain = AppleNativeToolchain(
      buildPlatform: deploymentTarget.platform,
      sdkPath: iosSdk,
      sdkVersion: sdkVersion,
      ld64Lld: ld64lld,
      commandLineSpiller: runtime.commandLineSpiller,
      sdkBundlePath: sdk.swiftSdkPath,
      swiftResourceDir: pods == null
          ? null
          : darwinSwiftResourceDir(sdk.bundle),
      clang: clang,
      subframeworksDir: subframeworks,
    );
    final compiler = NativeTargetCompiler<T>(
      runner: runtime.runner,
      toolchain: nativeToolchain,
      runCommand:
          (
            executable,
            arguments, {
            required toolName,
            required label,
            workingDirectory,
          }) {
            runtime.runner.log.logTrace(
              label == 'ld64.lld'
                  ? '[ld64.lld] link Runner.o → Runner'
                  : '[clang] compile Runner.m → Runner.o',
            );
            return runtime.runner.runChecked(
              executable,
              arguments,
              inheritStdio: runtime.runner.log.isVerbose,
              label: label,
            );
          },
      createError: FlutterBuildError.new,
    );
    await compiler.compileAndLink(
      NativeTargetRequest(
        targetName: 'Runner',
        productName: 'Runner',
        productKind: NativeTargetProductKind.application,
        minimumOsVersion: deploymentTarget.version,
        configuration: NativeBuildConfiguration.unspecified,
        intermediatesDir: outputDir,
        outputBinaryPath: outputPath,
        linkerMode: NativeLinkerMode.directLd64Lld,
        objcFiles: [sourcePath],
        modulesEnabled: false,
        headerSearchPaths: [
          p.join(flutterSlice, 'Flutter.framework', 'Headers'),
        ],
        frameworkSearchPaths: [
          subframeworks,
          flutterSlice,
          ...?pods?.products.frameworkPaths,
        ],
        linkedFrameworks: const ['Flutter', 'UIKit', 'Foundation'],
        linkedLibraries: const ['objc', 'c'],
        // Direct ld64 links lack swiftc's search paths for Swift pod objects.
        linkSwiftRuntimePaths: pods != null,
        neededFrameworks: nativeAssetFrameworks,
        linkerInputPaths: [
          ?pluginsLibrary,
          ?pods?.registrant,
          ...?pods?.products.libraries,
        ],
        otherLdFlags: [
          for (final flag in pluginLinkArguments)
            if (flag != '-Xlinker') flag,
        ],
        linkObjcFlag: pods != null || (pluginsLibrary?.endsWith('.a') ?? false),
        deadStrip: false,
        emitMinimumVersionFlagToClang: true,
        emitExplicitClangLanguage: false,
        emitArchArm64ToClang: false,
        emitFnoObjcArc: false,
        includeSdkFrameworksDirInSearchPaths: true,
        includeSubframeworksDir: false,
        objectsDirOverride: outputDir,
        moduleCacheDirOverride: outputDir,
        spillDirOverride: p.join(outputDir, 'args'),
        singleCObjectFileName: 'Runner.o',
      ),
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

  @visibleForTesting
  static List<String> compileArguments({
    required String sourcePath,
    required String objectPath,
    required String iosSdk,
    required String subframeworks,
    required String flutterSlice,
    required IosDeploymentTarget deploymentTarget,
  }) {
    final toolchain = AppleNativeToolchain(
      buildPlatform: deploymentTarget.platform,
      sdkPath: iosSdk,
      sdkVersion: defaultDarwinSdkVersion,
      ld64Lld: '',
    );
    final request = NativeTargetRequest(
      targetName: 'Runner',
      productName: 'Runner',
      productKind: NativeTargetProductKind.application,
      minimumOsVersion: deploymentTarget.version,
      configuration: NativeBuildConfiguration.unspecified,
      intermediatesDir: p.dirname(objectPath),
      outputBinaryPath: objectPath,
      modulesEnabled: false,
      headerSearchPaths: [p.join(flutterSlice, 'Flutter.framework', 'Headers')],
      frameworkSearchPaths: [subframeworks, flutterSlice],
      emitMinimumVersionFlagToClang: true,
      emitExplicitClangLanguage: false,
      emitArchArm64ToClang: false,
      emitFnoObjcArc: false,
      includeSubframeworksDir: false,
    );
    return NativeTargetCompiler.buildCUnitCompileArguments(
      toolchain: toolchain,
      request: request,
      sourcePath: sourcePath,
      outputObjPath: objectPath,
      language: 'objective-c',
      useCxx: false,
      objcArc: true,
      moduleCacheDir: '',
      expandedFrameworkDirs: NativeTargetCompiler.allFrameworkSearchDirs(
        request,
        paths: p.context,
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
    String? podSwiftResourceDir,
    List<String> nativeAssetFrameworks = const [],
  }) {
    final toolchain = AppleNativeToolchain(
      buildPlatform: deploymentTarget.platform,
      sdkPath: iosSdk,
      swiftResourceDir: podSwiftResourceDir,
      sdkVersion: sdkVersion,
      ld64Lld: '',
    );
    final request = NativeTargetRequest(
      targetName: 'Runner',
      productName: 'Runner',
      productKind: NativeTargetProductKind.application,
      minimumOsVersion: deploymentTarget.version,
      configuration: NativeBuildConfiguration.unspecified,
      intermediatesDir: p.dirname(outputPath),
      outputBinaryPath: outputPath,
      linkerMode: NativeLinkerMode.directLd64Lld,
      frameworkSearchPaths: [
        flutterSlice,
        p.join(iosSdk, 'System', 'Library', 'Frameworks'),
        subframeworks,
      ],
      linkedFrameworks: const ['Flutter', 'UIKit', 'Foundation'],
      linkedLibraries: const ['objc', 'c'],
      linkSwiftRuntimePaths: podSwiftResourceDir != null,
      neededFrameworks: nativeAssetFrameworks,
      linkerInputPaths: [?pluginsLibrary],
      linkObjcFlag: false,
      deadStrip: false,
      includeSdkFrameworksDirInSearchPaths: true,
      includeSubframeworksDir: false,
    );
    return NativeTargetCompiler.buildDirectLldLinkArguments(
      toolchain: toolchain,
      request: request,
      objectFiles: [objectPath],
      expandedFrameworkDirs: NativeTargetCompiler.allFrameworkSearchDirs(
        request,
        paths: p.context,
      ),
      paths: p.context,
    );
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
    bool hasPods = false,
  }) =>
      '''
#import <UIKit/UIKit.h>
#import <Flutter/Flutter.h>

${hasPods ? 'extern void ${GeneratedPluginsConstants.podRegistrantSymbol}(NSObject<FlutterPluginRegistry>* registry);\n' : ''}${hasPlugins ? _pluginsExternDeclaration : _emptyPluginRegistrantStub}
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
  ${hasPods ? '${GeneratedPluginsConstants.podRegistrantSymbol}(engineBridge.pluginRegistry);' : ''}
  ${verbose && !hasPlugins && !hasPods ? 'NSLog(@"[xcross] plugin registration summary: 0 attempted, 0 registered, 0 failed");' : ''}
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
