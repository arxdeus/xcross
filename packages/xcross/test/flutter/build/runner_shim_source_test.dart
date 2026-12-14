// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:darwin_sdk_kit/target/simulator/simulator_build_platform.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/build/plugin_registration.dart';
import 'package:xcross/src/shared/flutter/build/project_runner.dart';
import 'package:xcross/src/shared/flutter/build/runner_shim.dart';
import 'package:xcross/src/shared/swiftpm/ios_deployment_target.dart';

void main() {
  test('direct CocoaPods links search SDK and platform Swift libraries', () {
    const target = IosDeploymentTarget(
      '15.0',
      platform: SimulatorBuildPlatform(),
    );
    for (final args in [
      RunnerShim.linkArguments(
        objectPath: 'Runner.o',
        outputPath: 'Runner',
        iosSdk: 'sdk',
        flutterSlice: 'slice',
        subframeworks: 'frameworks',
        sdkVersion: '18.5',
        deploymentTarget: target,
        podSwiftResourceDir: 'swift',
      ),
      ProjectRunnerBuilder.objcLinkArguments(
        objects: ['Runner.o'],
        outputPath: 'Runner',
        iosSdk: 'sdk',
        flutterSlice: 'slice',
        subframeworks: 'frameworks',
        sdkVersion: '18.5',
        deploymentTarget: target,
        podSwiftResourceDir: 'swift',
      ),
    ]) {
      expect(
        args,
        containsAllInOrder([
          '-L',
          p.join('sdk', 'usr', 'lib', 'swift'),
          '-L',
          p.join('swift', 'iphonesimulator'),
        ]),
      );
    }
  });
  test(
    'both Runner modes call the same mixed thunks once in discovery order',
    () {
      const plan = PluginRegistration([
        'XcrossRegisterInstalledPods_0',
        'XcrossRegisterGeneratedPlugins_0',
        'XcrossRegisterInstalledPods_1',
      ], individual: true);
      for (final source in [
        RunnerShim.runnerObjcSource(registration: plan, verbose: false),
        ProjectRunnerBuilder.supportSource(registration: plan),
      ]) {
        final calls = RegExp(
          r'^  (XcrossRegister\w+)\(',
          multiLine: true,
        ).allMatches(source).map((match) => match[1]);
        expect(calls, plan.symbols);
        for (final name in plan.symbols) {
          expect('extern void $name('.allMatches(source), hasLength(1));
        }
      }
    },
  );
  test('always records the first rendered Flutter frame', () {
    final source = RunnerShim.runnerObjcSource(
      registration: PluginRegistration.swiftPm,
      verbose: false,
    );

    expect(source, contains('[xcross] first Flutter frame rendered'));
    expect(
      source,
      contains('[[UIWindow alloc] initWithWindowScene:windowScene]'),
    );
    expect(source, contains('self.window = window'));
    expect(source, isNot(contains('[[UIScreen mainScreen] bounds]')));
    expect(source, isNot(contains('application launch started')));
    expect(source, isNot(contains('Flutter engine initialized')));
  });

  test('creates Flutter UI from the scene lifecycle', () {
    final source = RunnerShim.runnerObjcSource(
      registration: PluginRegistration.swiftPm,
      verbose: false,
    );
    final appDelegate = source.substring(
      source.indexOf('@implementation AppDelegate'),
      source.indexOf('@implementation SceneDelegate'),
    );
    final sceneDelegate = source.substring(
      source.indexOf('@implementation SceneDelegate'),
      source.indexOf('int main'),
    );

    expect(appDelegate, isNot(contains('FlutterViewController')));
    expect(appDelegate, isNot(contains('initWithWindowScene')));
    expect(appDelegate, isNot(contains('rootViewController')));
    expect(sceneDelegate, contains('willConnectToSession'));
    expect(sceneDelegate, contains('initWithWindowScene:windowScene'));
    expect(sceneDelegate, contains('self.window = window'));
    expect(sceneDelegate, contains('[super scene:scene'));
  });

  test('app delegate vends SceneDelegate only for the application role', () {
    final source = RunnerShim.runnerObjcSource(
      registration: PluginRegistration.empty,
      verbose: false,
    );
    final appDelegate = source.substring(
      source.indexOf('@implementation AppDelegate'),
      source.indexOf('@implementation SceneDelegate'),
    );

    expect(
      source.indexOf('@interface SceneDelegate'),
      lessThan(source.indexOf('@implementation AppDelegate')),
    );
    expect(appDelegate, contains('configurationForConnectingSceneSession'));
    expect(appDelegate, contains('UIWindowSceneSessionRoleApplication'));
    expect(appDelegate, contains('delegateClass = [SceneDelegate class]'));
    expect(appDelegate, contains('instancesRespondToSelector:_cmd'));
    expect(
      appDelegate,
      contains('return connectingSceneSession.configuration'),
    );
  });

  test('verbose source records native launch and engine phases', () {
    final source = RunnerShim.runnerObjcSource(
      registration: PluginRegistration.swiftPm,
      verbose: true,
    );

    expect(source, contains('[xcross] application launch started'));
    expect(
      source,
      contains('[xcross] FlutterAppDelegate didFinishLaunching returned: %@'),
    );
    expect(
      source,
      contains('[xcross] Flutter engine initialized; registering plugins'),
    );
    expect(source, contains('[xcross] plugin registration completed'));
  });

  test('verbose source summarizes an app without native plugins', () {
    final source = RunnerShim.runnerObjcSource(
      registration: PluginRegistration.empty,
      verbose: true,
    );

    expect(
      source,
      contains(
        '[xcross] plugin registration summary: '
        '0 attempted, 0 registered, 0 failed',
      ),
    );
  });
}
