// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/launch_screen/launch_storyboard_reader.dart';
import 'package:xcross/src/shared/apple/launch_screen/storyboardc/binary_plist.dart';
import 'package:xcross/src/shared/apple/launch_screen/storyboardc/launch_storyboard_compiler.dart';
import 'package:xcross/src/shared/apple/launch_screen/storyboardc/nib_archive.dart';

import '../support/native_splash_storyboard.dart';

const _view = 'Ze5-6b-2t3.nib';

LaunchScreenSpec _spec({
  AssetColor? color = const AssetColor(red: 1, green: 1, blue: 1),
  String? image = 'LaunchImage',
  String mode = 'center',
  bool centered = true,
  List<String> unsupported = const [],
}) => LaunchScreenSpec(
  backgroundColor: color,
  imageName: image,
  imageIsCentered: centered,
  imageContentMode: mode,
  unsupported: unsupported,
);

bool _contains(Uint8List bytes, String needle) =>
    latin1.decode(bytes).contains(needle);

void main() {
  group('layered launch screen', () {
    const white = AssetColor(red: 1, green: 1, blue: 1);
    const view = '01J-lp-oVM-view-Ze5-6b-2t3.nib';
    test('matches ibtool for two image views pinned by eight edge constraints', () {
      final spec = LaunchStoryboardReader.read(nativeSplashStoryboard)!;
      final files = LaunchStoryboardCompiler.compile(spec)!.files;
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
  });

  test('emits the three files ibtool emits', () {
    final out = LaunchStoryboardCompiler.compile(_spec())!;
    expect(out.files.keys, {
      '01J-lp-oVM-view-$_view',
      'UIViewController-01J-lp-oVM.nib',
      'Info.plist',
    });
    final nib = out.files['01J-lp-oVM-view-$_view']!;
    expect(ascii.decode(nib.sublist(0, 10)), 'NIBArchive');
    expect(_contains(nib, 'LaunchImage'), isTrue);
    expect(_contains(nib, 'UIImageView'), isTrue);
    expect(ascii.decode(out.files['Info.plist']!.sublist(0, 8)), 'bplist00');
  });

  test('Info.plist is byte identical to the one ibtool writes', () {
    final bytes = LaunchStoryboardCompiler.compile(
      _spec(),
    )!.files['Info.plist']!;
    expect(
      base64.encode(bytes),
      'YnBsaXN0MDDTAQIDBAcIXxAlVUlWaWV3Q29udHJvbGxlcklkZW50aWZpZXJzVG9OaWJOYW1lc18QKlVJU3Rvcnlib2FyZERlc2lnbmF0ZWRFbnRyeVBvaW50SWRlbnRpZmllcl8QE1VJU3Rvcnlib2FyZFZlcnNpb27RBQZfEBtVSVZpZXdDb250cm9sbGVyLTAxSi1scC1vVk1fEBtVSVZpZXdDb250cm9sbGVyLTAxSi1scC1vVk1fEBtVSVZpZXdDb250cm9sbGVyLTAxSi1scC1vVk0QAQgPN2R6fZu51wAAAAAAAAEBAAAAAAAAAAkAAAAAAAAAAAAAAAAAAADZ',
    );
  });

  test('color and image name are substituted', () {
    final out = LaunchStoryboardCompiler.compile(
      _spec(
        color: const AssetColor(red: 0.2, green: 0.4, blue: 0.6),
        image: 'Splash',
      ),
    )!;
    final nib = out.files['01J-lp-oVM-view-$_view']!;
    expect(_contains(nib, '0.2 0.4 0.6'), isTrue);
    expect(_contains(nib, 'UIRed-Double'), isTrue);
    expect(_contains(nib, 'Splash'), isTrue);
    expect(_contains(nib, 'LaunchImage'), isFalse);
  });

  test('no image variant drops the image view', () {
    final nib = LaunchStoryboardCompiler.compile(
      _spec(image: null),
    )!.files['01J-lp-oVM-view-$_view']!;
    expect(_contains(nib, 'UIImageView'), isFalse);
  });

  test('gray background uses the white components', () {
    final nib = LaunchStoryboardCompiler.compile(
      _spec(color: const AssetColor.gray(0.5)),
    )!.files['01J-lp-oVM-view-$_view']!;
    expect(_contains(nib, 'UIWhite'), isTrue);
    expect(_contains(nib, 'NSRGB'), isFalse);
  });

  test('content mode is encoded', () {
    final center = LaunchStoryboardCompiler.compile(_spec())!;
    final fit = LaunchStoryboardCompiler.compile(
      _spec(mode: 'scaleAspectFit'),
    )!;
    expect(
      center.files['01J-lp-oVM-view-$_view'],
      isNot(fit.files['01J-lp-oVM-view-$_view']),
    );
  });

  test('unsupported shapes are not compiled', () {
    expect(LaunchStoryboardCompiler.compile(_spec(color: null)), isNull);
    expect(
      LaunchStoryboardCompiler.compile(_spec(unsupported: ['label'])),
      isNull,
    );
    expect(LaunchStoryboardCompiler.compile(_spec(centered: false)), isNull);
    expect(
      LaunchStoryboardCompiler.compile(
        _spec(
          color: const AssetColor(
            red: 1,
            green: 1,
            blue: 1,
            colorSpace: AssetColorSpace.displayP3,
          ),
        ),
      ),
      isNull,
    );
  });

  test('NibArchiveWriter header and tables', () {
    final bytes = NibArchiveWriter.write([
      const NibObject('NSObject', [NibValue.int8('A', 1)]),
    ]);
    final data = ByteData.sublistView(bytes);
    expect(data.getUint32(10, Endian.little), 1); // version
    expect(data.getUint32(14, Endian.little), 10); // extension
    expect(data.getUint32(18, Endian.little), 1); // objects
    expect(data.getUint32(22, Endian.little), 50); // objects offset
  });

  test('BinaryPlist writes a bplist00 trailer', () {
    final bytes = BinaryPlist.write({'A': 1});
    expect(ascii.decode(bytes.sublist(0, 8)), 'bplist00');
    expect(bytes.length, greaterThan(40));
  });
}
