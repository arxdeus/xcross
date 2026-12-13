// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog.dart';
import 'package:xcross/src/shared/apple/asset_catalog/swift_asset_symbols.dart';

void main() {
  test('generates typed resources and UIKit and SwiftUI initializers', () {
    final swift = swiftAssetSymbols(
      const AssetCatalog(
        path: 'Assets',
        imageSets: [
          ImageSetAsset(name: 'LaunchImage', images: []),
          ImageSetAsset(name: 'LaunchBackground', images: []),
        ],
        colorSets: [ColorSetAsset(name: 'Brand/AccentColor', colors: [])],
      ),
    );
    expect(
      swift,
      contains('static let `launch` = ImageResource(name: "LaunchImage"'),
    );
    expect(swift, contains('static let `launchBackground`'));
    expect(
      swift,
      contains(
        'static let `brandAccent` = ColorResource(name: "Brand/AccentColor"',
      ),
    );
    expect(swift, contains('extension SwiftUI.Color'));
    expect(swift, contains('extension SwiftUI.Image'));
    expect(swift, contains('extension UIKit.UIImage'));
    expect(swift, contains('extension UIKit.UIColor'));
  });
  test('escapes string interpolation and avoids duplicate identifiers', () {
    final swift = swiftAssetSymbols(
      const AssetCatalog(
        path: 'Assets',
        imageSets: [
          ImageSetAsset(name: '1st-icon', images: []),
          ImageSetAsset(name: '1st_icon', images: []),
          ImageSetAsset(name: r'class"\(bad)', images: []),
        ],
      ),
    );
    expect('static let `_1stIcon`'.allMatches(swift), hasLength(1));
    expect(swift, contains(r'class\u{22}\u{5c}(bad)'));
    expect(swift, contains('extension SwiftUI.Color'));
  });
}
