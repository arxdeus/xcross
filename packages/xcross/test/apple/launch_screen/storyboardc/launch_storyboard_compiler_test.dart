import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/launch_screen/launch_storyboard_reader.dart';
import 'package:xcross/src/shared/apple/launch_screen/storyboardc/launch_storyboard_compiler.dart';

void main() {
  const white = AssetColor(red: 1, green: 1, blue: 1);
  const view = '01J-lp-oVM-view-Ze5-6b-2t3.nib';
  test('matches ibtool for two image views pinned by eight edge constraints', () {
    final files = LaunchStoryboardCompiler.compile(
      const LaunchScreenSpec(
        backgroundColor: white,
        backgroundImageName: 'LaunchBackground',
        imageName: 'LaunchImage',
        imageIsCentered: true,
        imageContentMode: 'center',
      ),
    )!.files;
    expect(
      files.map(
        (name, bytes) => MapEntry(name, sha256.convert(bytes).toString()),
      ),
      {
        view:
            '30b612feb1a54437e38c7583b960a2ac3b74ce86e8924c2532826885959eda0a',
        'Info.plist':
            '1f255d5cc53b531e3f29a9406a8df49a958e2bf9443d3e20bd8374f707f7d5c8',
        'UIViewController-01J-lp-oVM.nib':
            '54f3637f671feba5f19e82ec4f4a7fb448bb3cfc0fb180f089aa571fc8f053e2',
      },
    );
  });
  test(
    'keeps both custom assets in background-first order and encodes color',
    () {
      final files = LaunchStoryboardCompiler.compile(
        const LaunchScreenSpec(
          backgroundColor: AssetColor(red: 0.5, green: 0, blue: 1),
          backgroundImageName: 'Gradient',
          imageName: 'Logo',
          imageIsCentered: true,
          imageContentMode: 'scaleAspectFit',
        ),
      )!.files;
      final nib = latin1.decode(files[view]!);
      expect(nib, contains('Gradient'));
      expect(nib.indexOf('Logo'), greaterThan(nib.indexOf('Gradient')));
      expect(nib, contains('0.5 0 1'));
      expect(nib, isNot(contains('Launch')));
    },
  );
  test('rejects a background without a foreground', () {
    expect(
      LaunchStoryboardCompiler.compile(
        const LaunchScreenSpec(
          backgroundColor: white,
          backgroundImageName: 'Gradient',
        ),
      ),
      isNull,
    );
  });
}
