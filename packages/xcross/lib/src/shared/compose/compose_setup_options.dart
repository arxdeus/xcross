// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/compose/compose_host.dart';

@internal
const kotlinNativeMavenBase =
    'https://repo.maven.apache.org/maven2/org/jetbrains/kotlin/kotlin-native-prebuilt';

@internal
final class ComposeSetupOptions<T extends PlatformHostInterface> {
  const ComposeSetupOptions({
    required this.host,
    required this.version,
    required this.projectRoot,
    required this.cacheRoot,
    required this.kotlinHome,
    required this.konanCache,
    this.environment = const {},
  });

  static const defaultKotlinNativeVersion = '2.2.20';

  final ComposeHost<T> host;
  final String version;
  final String projectRoot;
  final String cacheRoot;
  final String kotlinHome;
  final String konanCache;
  final Map<String, String> environment;

  String archiveUrl(String artifact) =>
      '$kotlinNativeMavenBase/$version/$artifact';
  String get hostArchiveUrl => archiveUrl(host.hostArtifact(version));

  // Only ios_arm64 target files are copied, never the macOS host binaries.
  // Prefer the existing overlay where published. Kotlin 2.5 omits Intel Macs.
  List<String> get overlayArtifacts => host.requiresIosOverlay
      ? [
          'kotlin-native-prebuilt-$version-macos-x86_64.tar.gz',
          'kotlin-native-prebuilt-$version-macos-aarch64.tar.gz',
        ]
      : const [];

  static ComposeSetupOptions<T> resolve<T extends PlatformHostInterface>({
    required Map<String, String> env,
    required String projectRoot,
    required ComposeHost<T> host,
    String? cacheRootOverride,
  }) {
    final version = _version(env, projectRoot, host.host.fileSystem);
    final configuredRoot =
        _nonEmpty(cacheRootOverride) ??
        _nonEmpty(env['KONAN_DATA_DIR']) ??
        _nonEmpty(env['XCROSS_KONAN_DATA_DIR']);
    final cacheRoot =
        configuredRoot ??
        p.join(
          _nonEmpty(env['HOME']) ?? _nonEmpty(env['USERPROFILE']) ?? '.',
          '.konan',
        );
    return ComposeSetupOptions(
      host: host,
      version: version,
      environment: Map.unmodifiable(env),
      projectRoot: projectRoot,
      cacheRoot: cacheRoot,
      kotlinHome: p.join(
        cacheRoot,
        'kotlin-native-prebuilt-${host.classifier}-$version',
      ),
      konanCache: p.join(cacheRoot, 'cache'),
    );
  }

  static String? _nonEmpty(String? value) =>
      value != null && value.trim().isNotEmpty ? value : null;

  static String _version(
    Map<String, String> env,
    String projectRoot,
    HostFileSystemInterface files,
  ) {
    final explicit = env['KN_VERSION'];
    if (explicit != null && explicit.trim().isNotEmpty) return explicit.trim();

    final catalog = files.file(
      p.join(projectRoot, 'gradle', 'libs.versions.toml'),
    );
    if (catalog.existsSync()) {
      final match = RegExp(
        r'''(?:^|\n)\s*(?:kotlin|kotlinNative|kotlin-native)\s*=\s*["']([^"']+)["']''',
      ).firstMatch(catalog.readAsStringSync());
      if (match != null) return match.group(1)!;
    }

    final properties = files.file(p.join(projectRoot, 'gradle.properties'));
    if (properties.existsSync()) {
      for (final line in properties.readAsLinesSync()) {
        final match = RegExp(
          r'^\s*(?:kotlin\.version|kotlinNative\.version)\s*=\s*(\S+)',
        ).firstMatch(line);
        if (match != null) return match.group(1)!;
      }
    }

    return defaultKotlinNativeVersion;
  }
}
