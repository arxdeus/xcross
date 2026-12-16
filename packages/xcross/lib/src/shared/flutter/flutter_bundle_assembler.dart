// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_context.dart';
import 'package:xcross/src/shared/dart_ios/app_bundle.dart';
import 'package:xcross/src/shared/flutter/flutter_build_steps.dart';

@internal
final class FlutterBundleAssembler<T extends PlatformHostInterface>
    extends DartIosAppBundle<T>
    implements FlutterAssembleStep<T> {
  FlutterBundleAssembler(super.context)
    : super(
        configDirectory: 'Flutter',
        versionSettings: {
          'FLUTTER_BUILD_NAME': context.versions.shortVersion,
          'FLUTTER_BUILD_NUMBER': context.versions.bundleVersion,
        },
        generatedScene: (runner) => ScenePolicy.insertRole(
          delegateClass: runner.sceneDelegateClass ?? 'SceneDelegate',
          configurationName: 'flutter',
        ),
      );
}

@internal
typedef FlutterInfoPlistContributor = DartIosInfoPlistContributor;
