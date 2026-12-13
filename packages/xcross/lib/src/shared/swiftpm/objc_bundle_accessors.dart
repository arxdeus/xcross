// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/swiftpm/artifact_filesystem.dart';

@internal
final class ObjcBundleAccessors {
  const ObjcBundleAccessors({required this.files, required this.write});

  final SwiftPmArtifactFileSystem files;
  final Future<void> Function(String, String) write;

  static final _generated = RegExp(
    r'^#import <Foundation/Foundation.h>\s+'
    r'NSBundle\s*\*\s*([A-Za-z_][A-Za-z0-9_]*_SWIFTPM_MODULE_BUNDLE)\(\)\s*\{\s*'
    r'NSURL\s*\*bundleURL\s*=\s*\[\[\[NSBundle mainBundle\] bundleURL\] '
    r'URLByAppendingPathComponent:@"([A-Za-z_][A-Za-z0-9_]*)\.bundle"\];\s*'
    r'NSBundle\s*\*preferredBundle\s*=\s*\[NSBundle bundleWithURL:bundleURL\];\s*'
    r'if\s*\(preferredBundle == nil\)\s*\{\s*'
    r'return \[NSBundle bundleWithPath:@"[^"\r\n]*\.bundle"\];\s*\}\s*'
    r'return preferredBundle;\s*\}\s*$',
  );

  Future<int> refresh(String buildDirectory) async {
    final directory = files.directory(buildDirectory);
    if (!directory.existsSync() ||
        await files.isLinkOrReparsePoint(buildDirectory)) {
      return 0;
    }
    var count = 0;
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is! Directory ||
          !entry.path.endsWith('.build') ||
          entry.path.endsWith('-tool.build') ||
          await files.isLinkOrReparsePoint(entry.path)) {
        continue;
      }
      final derived = p.join(entry.path, 'DerivedSources');
      final base = p.join(derived, 'resource_bundle_accessor');
      final source = files.file('$base.m');
      final header = files.file('$base.h');
      if (!source.existsSync() ||
          !header.existsSync() ||
          await files.isLinkOrReparsePoint(derived) ||
          await files.isLinkOrReparsePoint(source.path) ||
          await files.isLinkOrReparsePoint(header.path)) {
        continue;
      }
      final match = _generated.firstMatch(await source.readAsString());
      if (match == null) continue;
      final original = match[1]!;
      final name = match[2]!;
      final symbol = '${name}_SWIFTPM_MODULE_BUNDLE';
      final declarations = (await header.readAsString())
          .replaceAll('NSBundle* $original(void);', 'NSBundle* $symbol(void);')
          .replaceAll(
            '#define SWIFTPM_MODULE_BUNDLE $original()',
            '#define SWIFTPM_MODULE_BUNDLE $symbol()',
          );
      if (!declarations.contains('NSBundle* $symbol(void);') ||
          !declarations.contains('#define SWIFTPM_MODULE_BUNDLE $symbol()')) {
        continue;
      }
      await write(header.path, declarations);
      await write(source.path, _implementation(name, symbol));
      count++;
    }
    return count;
  }

  static String _implementation(String name, String symbol) {
    final finder = '${symbol}R_FINDER';
    return '''
#import <Foundation/Foundation.h>

@interface $finder : NSObject
@end
@implementation $finder
@end

NSBundle *$symbol(void) {
    NSString *name = @"$name";
    NSString *filename = [NSString stringWithFormat:@"%@.bundle", name];
    NSBundle *app = NSBundle.mainBundle;
    NSBundle *owner = [NSBundle bundleForClass:[$finder class]];
    NSArray *roots = @[app.resourceURL, owner.resourceURL, app.bundleURL];
    for (NSURL *root in roots) {
        NSURL *url = [root URLByAppendingPathComponent:filename];
        NSBundle *bundle = [NSBundle bundleWithURL:url];
        if (bundle) return bundle;
    }
    NSString *reason = [NSString stringWithFormat:@"unable to find bundle named %@", name];
#if __has_feature(objc_arc)
    @throw
#else
    NSException *failure =
#endif
        [[NSException alloc] initWithName:@"SwiftPMResourcesAccessor"
                                   reason:reason userInfo:nil];
#if !__has_feature(objc_arc)
    @throw [failure autorelease];
#endif
}
''';
  }
}
