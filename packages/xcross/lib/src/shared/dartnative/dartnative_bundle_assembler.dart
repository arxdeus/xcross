// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/dart_ios/app_bundle.dart';

/// Keep the project's SceneDelegate, including its Swift module qualifier.
@internal
final class DartNativeBundleAssembler<T extends PlatformHostInterface>
    extends DartIosAppBundle<T> {
  DartNativeBundleAssembler(super.context)
    : super(
        configDirectory: 'DartNative',
        versionSettings: {
          'DN_BUILD_NAME': context.versions.shortVersion,
          'DN_BUILD_NUMBER': context.versions.bundleVersion,
        },
      );
}
