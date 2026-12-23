// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

@internal
library;

import 'dart:io';

import 'package:meta/meta.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/build/command_line_spiller.dart';
import 'package:xcross/src/shared/apple/build/native_target_compiler.dart';
import 'package:xcross/src/shared/apple/darwin_toolchain_paths.dart';
import 'package:xcross/src/shared/swift_app/builder/swift_build_helpers.dart';

import '../../swift_app/builder/support/swift_builder_fixtures.dart';

/// Recording [CommandLineSpiller] verifying every tool invocation passes
/// through the injected spiller.
@internal
final class RecordingSpiller implements CommandLineSpiller {
  final List<String> spilledTools = [];

  @override
  Future<List<String>> spillIfNeeded(
    List<String> arguments, {
    required String scratchDirectory,
    required String toolName,
  }) async {
    spilledTools.add(toolName);
    return arguments;
  }
}

void main() {
  late SwiftBuilderFixtureHarness harness;

  setUp(() {
    harness = SwiftBuilderFixtureHarness.create();
  });

  tearDown(() => harness.dispose());

  test(
    'expands /** recursive search paths deterministically via HostFileSystem',
    () {
      final ctx = harness.paths;
      final base = ctx.join(harness.rootDir.path, 'proj');
      final includeA = ctx.join(base, 'Vendor', 'Alpha', 'Public');
      final includeB = ctx.join(base, 'Vendor', 'Beta');
      final skippedBundle = ctx.join(
        base,
        'Vendor',
        'Foo.framework',
        'Headers',
      );
      Directory(includeA).createSync(recursive: true);
      Directory(includeB).createSync(recursive: true);
      Directory(skippedBundle).createSync(recursive: true);

      final expanded = SwiftBuildHelpers.expandSearchPaths(
        [r'$(inherited)', 'Vendor/**', 'Missing/Path'],
        fileSystem: harness.host.fileSystem,
        paths: ctx,
        baseDir: base,
      );

      expect(expanded, contains(ctx.join(base, 'Vendor')));
      expect(expanded, contains(ctx.join(base, 'Vendor', 'Alpha')));
      expect(expanded, contains(includeA));
      expect(expanded, contains(includeB));
      expect(expanded, contains(ctx.join(base, 'Missing', 'Path')));
      expect(expanded, isNot(contains(skippedBundle)));
    },
  );

  test(
    'compiles mixed Swift, ObjC, ObjC++, C, and C++ framework with -Swift.h and ARC',
    () async {
      final ctx = harness.paths;
      final spiller = RecordingSpiller();
      final target = harness.simulatorTarget();
      final toolchain = harness.resolveSyncFixtureToolchain(
        target,
        spiller: spiller,
      );
      final compiler = NativeTargetCompiler(
        runner: harness.runner,
        toolchain: toolchain,
      );

      final srcRoot = ctx.join(harness.rootDir.path, 'MixedKit');
      Directory(srcRoot).createSync(recursive: true);
      final swiftA = ctx.join(srcRoot, 'Api.swift');
      final objcM = ctx.join(srcRoot, 'ObjcBridge.m');
      final objcxxMm = ctx.join(srcRoot, 'Wrapper.mm');
      final cFile = ctx.join(srcRoot, 'core.c');
      final cxxFile = ctx.join(srcRoot, 'engine.cpp');
      final bridging = ctx.join(srcRoot, 'MixedKit-Bridging-Header.h');
      for (final p in [swiftA, objcM, objcxxMm, cFile, cxxFile, bridging]) {
        File(p).writeAsStringSync('// $p\n');
      }

      final intermediates = ctx.join(harness.rootDir.path, 'inter');
      final fwBinary = ctx.join(
        harness.rootDir.path,
        'MixedKit.framework',
        'MixedKit',
      );
      final moduleDir = ctx.join(intermediates, 'modules');

      final output = await compiler.compileAndLink(
        NativeTargetRequest(
          targetName: 'MixedKit',
          productName: 'MixedKit',
          moduleName: 'MixedKit',
          productKind: NativeTargetProductKind.framework,
          minimumOsVersion: '16.0',
          intermediatesDir: intermediates,
          outputBinaryPath: fwBinary,
          moduleOutputDir: moduleDir,
          swiftFiles: [swiftA],
          objcFiles: [objcM],
          objcxxFiles: [objcxxMm],
          cFiles: [cFile],
          cxxFiles: [cxxFile],
          bridgingHeader: bridging,
          swiftVersion: '5.0',
          preprocessorDefinitions: ['FOO=1', '-DBAR'],
          swiftConditions: ['DEBUG'],
          weakFrameworks: ['StoreKit'],
          linkedFrameworks: ['Foundation'],
          linkedLibraries: ['z'],
          macroServerArguments: ['-load-plugin-executable', '/bin/Macros#All'],
        ),
      );

      expect(File(fwBinary).existsSync(), isTrue);
      expect(
        output.swiftModulePath,
        ctx.join(moduleDir, 'MixedKit.swiftmodule'),
      );
      expect(
        output.generatedObjcHeaderPath,
        ctx.join(intermediates, 'generated-headers', 'MixedKit-Swift.h'),
      );
      expect(
        spiller.spilledTools,
        containsAll(['swiftc', 'clang', 'clang++', 'swiftc-link']),
      );

      final swiftCompile = harness.processHandler.invocations.firstWhere(
        (i) =>
            ctx.basenameWithoutExtension(i.executable) == 'swiftc' &&
            i.arguments.contains('-c'),
      );
      expect(swiftCompile.arguments, contains('-parse-as-library'));
      expect(
        swiftCompile.arguments,
        containsAllInOrder(['-import-objc-header', bridging]),
      );
      expect(
        swiftCompile.arguments,
        containsAllInOrder(['-swift-version', '5']),
      );
      expect(
        swiftCompile.arguments,
        containsAllInOrder([
          '-emit-module',
          '-emit-module-path',
          output.swiftModulePath,
        ]),
      );
      expect(
        swiftCompile.arguments,
        containsAllInOrder([
          '-emit-objc-header',
          '-emit-objc-header-path',
          output.generatedObjcHeaderPath,
        ]),
      );

      // <swift/bridging> from the SDK bundle's toolchain, after the SDK's
      // headers, for Swift's Clang importer and for C++ sources.
      final toolchainInclude = darwinToolchainIncludeDir(
        toolchain.sdkBundlePath!,
      );
      expect(
        swiftCompile.arguments,
        containsAllInOrder(['-Xcc', '-idirafter', '-Xcc', toolchainInclude]),
      );
      final cxxCompile = harness.processHandler.invocations.firstWhere(
        (i) => i.arguments.contains(cxxFile),
      );
      expect(
        cxxCompile.arguments,
        containsAllInOrder(['-idirafter', toolchainInclude]),
      );

      final objcCompile = harness.processHandler.invocations.firstWhere(
        (i) =>
            ctx.basenameWithoutExtension(i.executable) == 'clang' &&
            i.arguments.contains(objcM),
      );
      expect(objcCompile.arguments, contains('-fobjc-arc'));
      expect(objcCompile.arguments, contains('-fmodules'));
      expect(
        objcCompile.arguments,
        containsAllInOrder([
          '-resource-dir',
          ctx.dirname(toolchain.clangBuiltinsDir!),
        ]),
      );
      expect(
        objcCompile.arguments,
        contains(startsWith('-fmodules-cache-path=')),
      );
      expect(objcCompile.arguments, contains('-O0'));
      expect(
        objcCompile.arguments,
        containsAllInOrder([
          '-I',
          ctx.join(intermediates, 'generated-headers'),
        ]),
      );

      final linkCall = harness.processHandler.invocations.last;
      expect(linkCall.arguments, contains('-emit-library'));
      expect(
        linkCall.arguments,
        containsAllInOrder([
          '-Xlinker',
          '-install_name',
          '-Xlinker',
          '@rpath/MixedKit.framework/MixedKit',
        ]),
      );
      expect(
        linkCall.arguments,
        containsAllInOrder([
          '-Xlinker',
          '-platform_version',
          '-Xlinker',
          'ios-simulator',
          '-Xlinker',
          '16.0',
          '-Xlinker',
          '26.5',
        ]),
      );
      expect(linkCall.arguments, contains(toolchain.compilerRtLibrary));
    },
  );

  test(
    'leaves the clang builtins to -resource-dir when Swift imports C++',
    () async {
      final ctx = harness.paths;
      final target = harness.simulatorTarget();
      final toolchain = harness.resolveSyncFixtureToolchain(target);
      final compiler = NativeTargetCompiler(
        runner: harness.runner,
        toolchain: toolchain,
      );
      final srcRoot = ctx.join(harness.rootDir.path, 'CxxKit');
      Directory(srcRoot).createSync(recursive: true);
      final swift = ctx.join(srcRoot, 'Api.swift');
      File(swift).writeAsStringSync('public let v = 1\n');

      Future<List<String>> swiftArguments(List<String> otherSwiftFlags) async {
        harness.processHandler.invocations.clear();
        final intermediates = ctx.join(
          harness.rootDir.path,
          'inter-${otherSwiftFlags.length}',
        );
        await compiler.compileAndLink(
          NativeTargetRequest(
            targetName: 'CxxKit',
            productName: 'CxxKit',
            moduleName: 'CxxKit',
            productKind: NativeTargetProductKind.framework,
            minimumOsVersion: '16.0',
            intermediatesDir: intermediates,
            outputBinaryPath: ctx.join(intermediates, 'CxxKit'),
            moduleOutputDir: ctx.join(intermediates, 'modules'),
            swiftFiles: [swift],
            otherSwiftFlags: otherSwiftFlags,
          ),
        );
        return harness.processHandler.invocations
            .firstWhere(
              (i) =>
                  ctx.basenameWithoutExtension(i.executable) == 'swiftc' &&
                  i.arguments.contains('-c'),
            )
            .arguments;
      }

      final builtins = [
        '-Xcc',
        '-isystem',
        '-Xcc',
        toolchain.clangBuiltinsDir!,
      ];
      expect(await swiftArguments(const []), containsAllInOrder(builtins));
      // libc++'s <stddef.h> must come before the builtin one, which an
      // explicit -isystem would put first.
      expect(
        await swiftArguments(const ['-cxx-interoperability-mode=default']),
        isNot(contains(toolchain.clangBuiltinsDir)),
      );
    },
  );

  test(
    'archives static library with llvm-ar rcs and omits -parse-as-library when main.swift exists',
    () async {
      final ctx = harness.paths;
      final target = harness.iphoneTarget();
      final compiler = NativeTargetCompiler(
        runner: harness.runner,
        toolchain: harness.resolveSyncFixtureToolchain(target),
      );

      final appSrc = ctx.join(harness.rootDir.path, 'AppSrc');
      Directory(appSrc).createSync(recursive: true);
      final mainSwift = ctx.join(appSrc, 'main.swift');
      File(mainSwift).writeAsStringSync('print("hi")\n');
      final libC = ctx.join(appSrc, 'lib.c');
      File(libC).writeAsStringSync('int x(void) { return 1; }\n');

      final staticLib = ctx.join(harness.rootDir.path, 'libCore.a');
      await compiler.compileAndLink(
        NativeTargetRequest(
          targetName: 'Core',
          productName: 'Core',
          moduleName: 'Core',
          productKind: NativeTargetProductKind.staticLibrary,
          minimumOsVersion: '17.0',
          configuration: NativeBuildConfiguration.release,
          intermediatesDir: ctx.join(harness.rootDir.path, 'inter-static'),
          outputBinaryPath: staticLib,
          cFiles: [libC],
        ),
      );
      expect(File(staticLib).existsSync(), isTrue);
      final arCall = harness.processHandler.invocations.last;
      expect(ctx.basenameWithoutExtension(arCall.executable), 'llvm-ar');
      expect(arCall.arguments.take(2), ['rcs', staticLib]);

      final appBin = ctx.join(harness.rootDir.path, 'MyApp');
      await compiler.compileAndLink(
        NativeTargetRequest(
          targetName: 'MyApp',
          productName: 'MyApp',
          moduleName: 'MyApp',
          productKind: NativeTargetProductKind.application,
          minimumOsVersion: '17.0',
          configuration: NativeBuildConfiguration.release,
          intermediatesDir: ctx.join(harness.rootDir.path, 'inter-app'),
          outputBinaryPath: appBin,
          swiftFiles: [mainSwift],
        ),
      );
      final appSwiftCompile = harness.processHandler.invocations.firstWhere(
        (i) =>
            ctx.basenameWithoutExtension(i.executable) == 'swiftc' &&
            i.arguments.contains(mainSwift),
      );
      expect(appSwiftCompile.arguments, isNot(contains('-parse-as-library')));
      expect(appSwiftCompile.arguments, contains('-O'));
    },
  );

  test(
    'links appExtension with -application_extension, extension rpath, and _NSExtensionMain with or without @main',
    () async {
      final ctx = harness.paths;
      final target = harness.iphoneTarget();
      final compiler = NativeTargetCompiler(
        runner: harness.runner,
        toolchain: harness.resolveSyncFixtureToolchain(target),
      );

      final extDir = ctx.join(harness.rootDir.path, 'ShareExt');
      Directory(extDir).createSync(recursive: true);
      final extSwift = ctx.join(extDir, 'ShareViewController.swift');
      File(extSwift).writeAsStringSync('class ShareViewController {}\n');

      final appexBin = ctx.join(
        harness.rootDir.path,
        'ShareExt.appex',
        'ShareExt',
      );
      await compiler.compileAndLink(
        NativeTargetRequest(
          targetName: 'ShareExt',
          productName: 'ShareExt',
          moduleName: 'ShareExt',
          productKind: NativeTargetProductKind.appExtension,
          minimumOsVersion: '16.0',
          intermediatesDir: ctx.join(harness.rootDir.path, 'inter-ext'),
          outputBinaryPath: appexBin,
          swiftFiles: [extSwift],
        ),
      );

      final linkCall = harness.processHandler.invocations.last;
      expect(linkCall.arguments, contains('-application_extension'));
      expect(
        linkCall.arguments,
        containsAllInOrder(['-Xlinker', '-e', '-Xlinker', '_NSExtensionMain']),
      );
      expect(
        linkCall.arguments,
        containsAllInOrder([
          '-Xlinker',
          '-rpath',
          '-Xlinker',
          '@executable_path/../../Frameworks',
        ]),
      );

      // An extension with @main (e.g. WidgetKit) starts there too, as in Xcode.
      final widgetSwift = ctx.join(extDir, 'WidgetBundle.swift');
      File(widgetSwift).writeAsStringSync('@main\nstruct MyWidget {}\n');
      harness.processHandler.invocations.clear();

      final widgetBin = ctx.join(
        harness.rootDir.path,
        'WidgetExt.appex',
        'WidgetExt',
      );
      await compiler.compileAndLink(
        NativeTargetRequest(
          targetName: 'WidgetExt',
          productName: 'WidgetExt',
          moduleName: 'WidgetExt',
          productKind: NativeTargetProductKind.appExtension,
          minimumOsVersion: '16.0',
          intermediatesDir: ctx.join(harness.rootDir.path, 'inter-widget'),
          outputBinaryPath: widgetBin,
          swiftFiles: [widgetSwift],
        ),
      );
      final widgetLink = harness.processHandler.invocations.last;
      expect(widgetLink.arguments, contains('-application_extension'));
      expect(
        widgetLink.arguments,
        containsAllInOrder(['-Xlinker', '-e', '-Xlinker', '_NSExtensionMain']),
      );
    },
  );

  test(
    'links ObjC/C++ target with swiftc, -lc++, and -Xlinker flags when linksSwift is true',
    () async {
      final ctx = harness.paths;
      final target = harness.simulatorTarget();
      final compiler = NativeTargetCompiler(
        runner: harness.runner,
        toolchain: harness.resolveSyncFixtureToolchain(target),
      );

      final srcDir = ctx.join(harness.rootDir.path, 'ObjcSwiftApp');
      Directory(srcDir).createSync(recursive: true);
      final objcFile = ctx.join(srcDir, 'Bridge.m')
        ..let((p) => File(p).writeAsStringSync('void bridge(void) {}\n'));
      final cxxFile = ctx.join(srcDir, 'Engine.cpp')
        ..let((p) => File(p).writeAsStringSync('extern "C" void eng() {}\n'));

      final outBin = ctx.join(harness.rootDir.path, 'ObjcSwiftApp.bin');
      await compiler.compileAndLink(
        NativeTargetRequest(
          targetName: 'ObjcSwiftApp',
          productName: 'ObjcSwiftApp',
          moduleName: 'ObjcSwiftApp',
          productKind: NativeTargetProductKind.application,
          minimumOsVersion: '16.0',
          intermediatesDir: ctx.join(harness.rootDir.path, 'inter-objcswift'),
          outputBinaryPath: outBin,
          objcFiles: [objcFile],
          cxxFiles: [cxxFile],
          linksSwift: true,
          otherLdFlags: const [
            '-undefined',
            'dynamic_lookup',
            '-u',
            '_CustomEntry',
            '-exported_symbols_list',
            'exports.txt',
            '-dead_strip_dylibs',
          ],
        ),
      );

      final linkCall = harness.processHandler.invocations.last;
      expect(ctx.basename(linkCall.executable), startsWith('swiftc'));
      expect(linkCall.arguments, contains('-lc++'));
      expect(
        linkCall.arguments,
        containsAllInOrder([
          '-Xlinker',
          '-undefined',
          '-Xlinker',
          'dynamic_lookup',
        ]),
      );
      expect(
        linkCall.arguments,
        containsAllInOrder(['-Xlinker', '-u', '-Xlinker', '_CustomEntry']),
      );
      expect(
        linkCall.arguments,
        containsAllInOrder([
          '-Xlinker',
          '-exported_symbols_list',
          '-Xlinker',
          'exports.txt',
        ]),
      );
      expect(
        linkCall.arguments,
        containsAllInOrder(['-Xlinker', '-dead_strip_dylibs']),
      );
    },
  );

  test(
    'emits -emit-objc-header when Swift target also compiles C or C++ sources',
    () async {
      final ctx = harness.paths;
      final target = harness.iphoneTarget();
      final compiler = NativeTargetCompiler(
        runner: harness.runner,
        toolchain: harness.resolveSyncFixtureToolchain(target),
      );

      final srcDir = ctx.join(harness.rootDir.path, 'SwiftCxxKit');
      Directory(srcDir).createSync(recursive: true);
      final swiftFile = ctx.join(srcDir, 'Api.swift');
      final cppFile = ctx.join(srcDir, 'Impl.cpp');
      File(swiftFile).writeAsStringSync('public func api() {}\n');
      File(cppFile).writeAsStringSync('void impl() {}\n');

      final outBin = ctx.join(harness.rootDir.path, 'SwiftCxxKit.a');
      await compiler.compileAndLink(
        NativeTargetRequest(
          targetName: 'SwiftCxxKit',
          productName: 'SwiftCxxKit',
          moduleName: 'SwiftCxxKit',
          productKind: NativeTargetProductKind.staticLibrary,
          minimumOsVersion: '16.0',
          intermediatesDir: ctx.join(harness.rootDir.path, 'inter-swiftcxx'),
          moduleOutputDir: ctx.join(harness.rootDir.path, 'mods-swiftcxx'),
          outputBinaryPath: outBin,
          swiftFiles: [swiftFile],
          cxxFiles: [cppFile],
        ),
      );

      final swiftCompile = harness.processHandler.invocations.firstWhere(
        (i) =>
            harness.host.paths.toolNameKey(ctx.basename(i.executable)) ==
                'swiftc' &&
            i.arguments.contains('-c'),
      );
      expect(swiftCompile.arguments, contains('-emit-objc-header'));
      expect(swiftCompile.arguments, contains('-emit-objc-header-path'));
    },
  );
}

extension on String {
  T let<T>(T Function(String) block) => block(this);
}
