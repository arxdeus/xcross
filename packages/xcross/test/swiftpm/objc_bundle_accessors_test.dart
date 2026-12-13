// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/composition/native_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/host/shared/swiftpm/posix_artifact_filesystem.dart';
import 'package:xcross/src/shared/swiftpm/objc_bundle_accessors.dart';

const _source = '''
#import <Foundation/Foundation.h>

NSBundle* Video_SWIFTPM_MODULE_BUNDLE() {
    NSURL *bundleURL = [[[NSBundle mainBundle] bundleURL] URLByAppendingPathComponent:@"Media_Video.bundle"];
    NSBundle *preferredBundle = [NSBundle bundleWithURL:bundleURL];
    if (preferredBundle == nil) {
      return [NSBundle bundleWithPath:@"/Host Dir/cache/Media_Video.bundle"];
    }
    return preferredBundle;
}''';
const _header = '''
#if __OBJC__
NSBundle* Video_SWIFTPM_MODULE_BUNDLE(void);
#define SWIFTPM_MODULE_BUNDLE Video_SWIFTPM_MODULE_BUNDLE()
#endif''';

void main() {
  late Directory root;
  late File source;
  late File header;
  late ObjcBundleAccessors accessors;
  setUp(() {
    root = Directory.systemTemp.createTempSync('accessors_');
    addTearDown(() => root.deleteSync(recursive: true));
    final base = p.join(
      root.path,
      'Video.build',
      'DerivedSources',
      'resource_bundle_accessor',
    );
    source = File('$base.m')
      ..createSync(recursive: true)
      ..writeAsStringSync(_source);
    header = File('$base.h')..writeAsStringSync(_header);
    accessors = ObjcBundleAccessors(
      files: PosixSwiftPmArtifactFileSystem(detectPlatformHost()),
      write: (path, content) async {
        await File(path).writeAsString(content);
      },
    );
  });

  test(
    'uses the package and target names with runtime resource locations',
    () async {
      expect(await accessors.refresh(root.path), 1);
      final text = source.readAsStringSync();
      expect(text, isNot(contains('/Host Dir/')));
      expect(text, contains('Media_Video_SWIFTPM_MODULE_BUNDLER_FINDER'));
      expect(
        text,
        contains('''
NSArray *roots = @[
        NSBundle.mainBundle.resourceURL,
        [NSBundle bundleForClass:[Media_Video_SWIFTPM_MODULE_BUNDLER_FINDER class]].resourceURL,
        NSBundle.mainBundle.bundleURL
    ];'''),
      );
      expect(text, contains('NSString *name = @"Media_Video";'));
      expect(
        text,
        contains(
          '''
for (NSURL *root in roots) {
        NSURL *url = [root URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.bundle", name]];''',
        ),
      );
      expect(text, contains('initWithName:@"SwiftPMResourcesAccessor"'));
      expect(
        text,
        contains(
          'reason:[NSString stringWithFormat:@"unable to find bundle named %@", name]',
        ),
      );
      expect(
        text,
        contains(
          '#if !__has_feature(objc_arc)\n    @throw [failure autorelease];\n#endif',
        ),
      );
      expect(text, contains('#if __has_feature(objc_arc)\n    @throw'));
      expect(
        header.readAsStringSync(),
        _header.replaceAll('Video_', 'Media_Video_'),
      );
      expect(await accessors.refresh(root.path), 0);
      source.writeAsStringSync(_source);
      expect(await accessors.refresh(root.path), 1);
      expect(header.readAsStringSync(), isNot(contains('Media_Media_')));
    },
  );

  test('skips foreign and unpaired sources and invalid identifiers', () async {
    for (final text in [
      '$_source\nint extra;',
      _source.replaceAll('Media_Video', 'bad-name'),
    ]) {
      source.writeAsStringSync(text);
      expect(await accessors.refresh(root.path), 0);
      expect(source.readAsStringSync(), text);
    }
    source.writeAsStringSync(_source);
    header.writeAsStringSync('unrelated');
    expect(await accessors.refresh(root.path), 0);
    expect(source.readAsStringSync(), _source);
  });

  test('does not follow a linked generated file', () async {
    final linked = File(p.join(root.path, 'caller.m'))
      ..writeAsStringSync(_source);
    source.deleteSync();
    Link(source.path).createSync(linked.path);
    expect(await accessors.refresh(root.path), 0);
    expect(linked.readAsStringSync(), _source);
  }, skip: Platform.isWindows);
}
