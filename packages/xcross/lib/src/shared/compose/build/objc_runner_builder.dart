// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/compose/build/compose_info_plist.dart';
import 'package:xcross/src/shared/compose/build/process_invocation.dart';
import 'package:xcross/src/shared/compose/compose_ios_constants.dart';
import 'package:xcross/src/shared/compose/project/kmp_project.dart';
import 'package:xcross/src/shared/compose/toolchain/compose_toolchain.dart';
import 'package:xcross/src/shared/errors/errors.dart';

@internal
typedef ComposeRunChecked =
    Future<void> Function(
      String executable,
      List<String> arguments, {
      String? workingDirectory,
    });

@internal
final class ObjcRunnerBuilder<T extends PlatformHostInterface> {
  ObjcRunnerBuilder(this.runner, {CommandLineSpiller? commandLineSpiller})
    : _runChecked = runner.runTool,
      _commandLineSpiller = commandLineSpiller;

  const ObjcRunnerBuilder.withSeams(
    this.runner, {
    required ComposeRunChecked runChecked,
    CommandLineSpiller? commandLineSpiller,
  }) : _runChecked = runChecked,
       _commandLineSpiller = commandLineSpiller;

  final ProcessRunner<T> runner;
  final ComposeRunChecked _runChecked;
  final CommandLineSpiller? _commandLineSpiller;

  Future<String> build({
    required KmpProject project,
    required String frameworkPath,
    required ComposeToolchain<T> toolchain,
  }) async {
    _validateFramework(project, frameworkPath, runner.host.fileSystem);
    final nativeToolchain = toolchain.toNativeToolchain(
      commandLineSpiller: _commandLineSpiller,
    );
    final files = runner.host.fileSystem;
    final frameworkParent = p.dirname(frameworkPath);
    final buildDir = toolchain.target.runnerDirectory(project.root, 'objc');
    final runnerBuildDir = files.directory(buildDir);
    if (runnerBuildDir.existsSync()) {
      await runnerBuildDir.delete(recursive: true);
    }
    await runnerBuildDir.create(recursive: true);

    final generatedDir = toolchain.target.generatedRunnerDirectory(
      project.root,
    );
    await files.directory(generatedDir).create(recursive: true);
    final sourcePath = p.join(generatedDir, 'main.m');
    await files.file(sourcePath).writeAsString(_source(project));

    final runnerPath = p.join(buildDir, 'Runner');
    final sdkFrameworks = p.join(
      nativeToolchain.sdkPath,
      'System',
      'Library',
      'Frameworks',
    );
    final compiler = NativeTargetCompiler<T>(
      runner: runner,
      toolchain: nativeToolchain,
      runCommand:
          (
            executable,
            arguments, {
            required toolName,
            required label,
            workingDirectory,
          }) {
            final invocation = ProcessInvocation.forHost(
              toolchain.host,
              executable,
              arguments,
            );
            return _runChecked(
              invocation.executable,
              invocation.arguments,
              workingDirectory: workingDirectory,
            );
          },
    );
    await compiler.compileAndLink(
      NativeTargetRequest(
        targetName: project.appName,
        productName: 'Runner',
        productKind: NativeTargetProductKind.application,
        minimumOsVersion: composeMinimumIosVersion,
        configuration: NativeBuildConfiguration.unspecified,
        linkerMode: NativeLinkerMode.directLd64Lld,
        intermediatesDir: buildDir,
        outputBinaryPath: runnerPath,
        objcFiles: [sourcePath],
        modulesEnabled: false,
        frameworkSearchPaths: [sdkFrameworks, frameworkParent],
        headerSearchPaths: [p.join(frameworkPath, 'Headers')],
        linkedFrameworks: [project.baseName, 'UIKit', 'Foundation'],
        linkedLibraries: const ['objc', 'c'],
        workingDirectory: project.root,
        linkObjcFlag: false,
        emitMinimumVersionFlagToClang: true,
        emitExplicitClangLanguage: false,
        emitArchArm64ToClang: false,
        emitFnoObjcArc: false,
        includeSdkFrameworksDirInSearchPaths: true,
        linkSwiftRuntimePaths: true,
        validateMachO64Header: true,
        objectsDirOverride: buildDir,
        moduleCacheDirOverride: buildDir,
        spillDirOverride: p.join(buildDir, 'args'),
        singleCObjectFileName: 'main.o',
      ),
    );
    return runnerPath;
  }

  /// The generated `main.m` for [project]. Exposed for tests.
  @visibleForTesting
  static String source(KmpProject project) => _source(project);

  static String _source(KmpProject project) {
    final objcClass =
        '${project.baseName}${project.entryClass ?? 'MainViewControllerKt'}';
    final selector = project.entrySelector ?? 'MainViewController';
    // iOS 27 traps (SIGTRAP in
    // _UIApplicationEvaluateRuntimeIssueForNoSceneLifecycleAdoption) for
    // apps that do not adopt the UIScene lifecycle (TN3187, #184). The
    // runner therefore drives its window from RunnerSceneDelegate. When the
    // bundle's Info.plist has no UIApplicationSceneManifest, UIKit on iOS 26
    // and older uses the legacy app-delegate lifecycle, so the app delegate
    // keeps creating the window itself in that case.
    return '#import <UIKit/UIKit.h>\n'
        '#import <${project.baseName}/${project.baseName}.h>\n'
        // Compose only paints the pixels its content draws: a composable
        // tree without a Surface/Box background leaves the Skiko layer
        // transparent, and an uncoloured UIWindow shows through as pure
        // black, which reads as "the app launched to a black screen".
        // Both lifecycles call this, so the window is coloured either way.
        'static void InstallRootViewController(UIWindow *window) {\n'
        '    window.backgroundColor = [UIColor systemBackgroundColor];\n'
        '    window.rootViewController = [$objcClass $selector];\n'
        '    [window makeKeyAndVisible];\n'
        '}\n'
        '@interface $composeSceneDelegateClassName : UIResponder <UIWindowSceneDelegate>\n'
        '@property (strong, nonatomic) UIWindow *window;\n'
        '@end\n'
        '@implementation $composeSceneDelegateClassName\n'
        '- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)connectionOptions {\n'
        '    if (![scene isKindOfClass:[UIWindowScene class]]) { return; }\n'
        '    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];\n'
        '    InstallRootViewController(self.window);\n'
        '}\n'
        '@end\n'
        '@interface AppDelegate : UIResponder <UIApplicationDelegate>\n'
        '@property (strong, nonatomic) UIWindow *window;\n'
        '@end\n'
        '@implementation AppDelegate\n'
        '- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {\n'
        '    if ([[NSBundle mainBundle] objectForInfoDictionaryKey:@"UIApplicationSceneManifest"] != nil) { return YES; }\n'
        '    self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];\n'
        '    InstallRootViewController(self.window);\n'
        '    return YES;\n'
        '}\n'
        // Pins the application-role scene delegate to the class in this
        // binary, even when a user Info.plist names a delegate class that
        // does not exist here. Other roles (external display, CarPlay) keep
        // the configuration UIKit matched from Info.plist, so an external
        // display mirrors instead of hosting a second Compose root.
        '- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)connectingSceneSession options:(UISceneConnectionOptions *)options {\n'
        '    if (![connectingSceneSession.role isEqualToString:UIWindowSceneSessionRoleApplication]) { return connectingSceneSession.configuration; }\n'
        '    UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:@"$composeSceneConfigurationName" sessionRole:connectingSceneSession.role];\n'
        '    config.sceneClass = [UIWindowScene class];\n'
        '    config.delegateClass = [$composeSceneDelegateClassName class];\n'
        '    return config;\n'
        '}\n'
        '@end\n'
        'int main(int argc, char *argv[]) {\n'
        '    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class])); }\n'
        '}\n';
  }
}

void _validateFramework(
  KmpProject project,
  String frameworkPath,
  HostFileSystemInterface files,
) {
  if (!files.directory(frameworkPath).existsSync()) {
    throw XcrossError('Compose framework not found: $frameworkPath');
  }
  if (!files.file(p.join(frameworkPath, project.baseName)).existsSync()) {
    throw XcrossError(
      'Compose framework binary not found: ${p.join(frameworkPath, project.baseName)}',
    );
  }
}
