import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/compose/swift/swift_host_paths.dart';
import 'package:xcross/src/shared/config/project_settings.dart';
import 'package:xcross/src/shared/errors/errors.dart';

@internal
final class IosAppConfig {
  const IosAppConfig({
    required this.productName,
    required this.bundleId,
    required this.marketingVersion,
    required this.currentProjectVersion,
    this.buildSettings = const {},
  });

  factory IosAppConfig.parse(String content) {
    final values = <String, String>{};
    for (final rawLine in content.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('//') || line.startsWith('#')) {
        continue;
      }
      final suffixStart = line.indexOf('[');
      final equals = suffixStart >= 0
          ? line.indexOf('=', line.indexOf(']', suffixStart) + 1)
          : line.indexOf('=');
      if (equals < 0) continue;
      final rawKey = line.substring(0, equals).trim();
      final key = suffixStart >= 0 ? rawKey.substring(0, suffixStart) : rawKey;
      values[key.trim()] = line.substring(equals + 1).trim();
    }

    String expand(String value) {
      var expanded = value;
      // `$()` is an empty setting in Xcode; projects use it to keep `//` in a
      // URL from starting an xcconfig comment (`https:/$()/example.com`).
      final token = RegExp(r'\$\(([^)]*)\)');
      for (var i = 0; i < 8; i++) {
        final next = expanded.replaceAllMapped(
          token,
          (match) => values[match.group(1)!] ?? '',
        );
        if (next == expanded) break;
        expanded = next;
      }
      return expanded.replaceAll(token, '');
    }

    return IosAppConfig(
      productName: expand(values['PRODUCT_NAME'] ?? 'Runner'),
      bundleId: expand(values['PRODUCT_BUNDLE_IDENTIFIER'] ?? ''),
      marketingVersion: expand(values['MARKETING_VERSION'] ?? '1.0'),
      currentProjectVersion: expand(values['CURRENT_PROJECT_VERSION'] ?? '1'),
      buildSettings: {
        for (final entry in values.entries) entry.key: expand(entry.value),
      },
    );
  }

  final String productName;
  final String bundleId;
  final String marketingVersion;
  final String currentProjectVersion;

  /// Every setting the xcconfig defines, with `$(VAR)` references expanded.
  /// Xcode substitutes these into Info.plist values at build time, and an
  /// app that reads configuration from its Info.plist depends on that.
  final Map<String, String> buildSettings;
}

@internal
final class IosAppConfigLoader {
  const IosAppConfigLoader(this.files);
  final HostFileSystemInterface files;

  /// The project setting that names the iOS app directory, relative to the
  /// project root, in `xcross_project.yaml` (or `xcross:` in `pubspec.yaml`).
  static const settingKey = 'ios_app_dir';

  /// The iOS app directory of the project at [root], as an absolute path.
  ///
  /// [explicit] (`--ios-app-dir`) wins, then the [settingKey] project
  /// setting, then the layouts [directory] detects. A configured path may be
  /// absolute or relative to [root], and must exist: a typo would otherwise
  /// fall back to a different app without a word.
  String? resolve(String root, {String? explicit}) {
    final settings = ProjectSettings(fileSystem: files, projectRoot: root);
    final (source, configured) = explicit != null && explicit.isNotEmpty
        ? ('--ios-app-dir', explicit)
        : ('$settingKey in ${settings.path}', settings.read(settingKey));
    if (configured == null || configured.isEmpty) return directory(root);
    final path = p.isAbsolute(configured)
        ? p.normalize(configured)
        : p.join(root, p.normalize(configured));
    if (!files.directory(path).existsSync()) {
      throw XcrossError('$source: iOS app directory $path does not exist.');
    }
    return path;
  }

  /// The `Configuration/Config.xcconfig` of the iOS app [directory] detects.
  IosAppConfig? load(String root) {
    final appDir = directory(root);
    return appDir == null ? null : loadFrom(appDir);
  }

  /// The `Configuration/Config.xcconfig` of the iOS app in [appDir].
  IosAppConfig? loadFrom(String appDir) {
    final file = files.file(p.join(appDir, 'Configuration', 'Config.xcconfig'));
    if (!file.existsSync()) return null;
    return IosAppConfig.parse(file.readAsStringSync());
  }

  /// The iOS app project's directory: `<root>/iosApp`, or when there is none,
  /// the single `<root>/<dir>/iosApp` one level down.
  ///
  /// Compose projects commonly keep the app next to the shared module instead
  /// of at the root (`app/iosApp` beside `app/shared`). Missing it silently
  /// dropped the app's bundle id, Info.plist and entitlements, so the app was
  /// signed as `com.example.*` and aborted on its first Info.plist read.
  ///
  /// A directory only counts if it holds an Xcode project, a
  /// `Configuration/Config.xcconfig`, an Info.plist or a Swift source of a
  /// SwiftUI host: xcross itself writes its runner build under
  /// `<root>/iosApp/.build`, which must not shadow the real app. Two nested
  /// candidates are ambiguous and resolve to neither. The SwiftUI host is
  /// discovered here too, so its Swift sources, Info.plist and Xcode project
  /// are always read from the same app.
  String? directory(String root) {
    final direct = files.directory(p.join(root, 'iosApp'));
    if (_isIosApp(direct)) return direct.path;
    final rootDir = files.directory(root);
    if (!rootDir.existsSync()) return null;
    final nested = <String>[];
    for (final entry in rootDir.listSync(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = p.basename(entry.path);
      if (name.startsWith('.') || name == 'build') continue;
      final candidate = files.directory(p.join(entry.path, 'iosApp'));
      if (_isIosApp(candidate)) nested.add(candidate.path);
    }
    return nested.length == 1 ? nested.single : null;
  }

  bool _isIosApp(Directory dir) {
    if (!dir.existsSync()) return false;
    if (files
            .file(p.join(dir.path, 'Configuration', 'Config.xcconfig'))
            .existsSync() ||
        files.file(p.join(dir.path, 'Info.plist')).existsSync() ||
        files.file(p.join(dir.path, 'iosApp', 'Info.plist')).existsSync()) {
      return true;
    }
    return dir
            .listSync(followLinks: false)
            .any(
              (entry) =>
                  entry is Directory && entry.path.endsWith('.xcodeproj'),
            ) ||
        containsSwiftHostSource(files, dir.path);
  }
}
