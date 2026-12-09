import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:propertylistserialization/propertylistserialization.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/asset_catalog/asset_catalog_reader.dart';
import 'package:xcross/src/shared/apple/launch_screen/launch_screen_assets.dart';

import '../support/native_test_file_system.dart';

void main() {
  group('LaunchScreenAssets.warnings', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('launch_assets'));
    tearDown(() => dir.deleteSync(recursive: true));
    final reader = AssetCatalogReader(const NativeTestFileSystem(), p.context);
    String plist(String launchKey) =>
        PropertyListSerialization.stringWithPropertyList({
          launchKey: {
            'UIColorName': 'LaunchScreenBackground',
            'UIImageName': 'Brand/splash_logo',
          },
        });
    String catalog() {
      final root = p.join(dir.path, 'Assets.xcassets');
      void json(String path, String contents) =>
          File(p.join(root, path, 'Contents.json'))
            ..createSync(recursive: true)
            ..writeAsStringSync(contents);
      json('', '{"info":{"version":1,"author":"xcode"}}');
      json(
        'LaunchScreenBackground.colorset',
        '{"colors":[{"idiom":"universal","color":{"color-space":"srgb",'
            '"components":{"red":"1","green":"1","blue":"1","alpha":"1"}}}]}',
      );
      json('Brand', '{"properties":{"provides-namespace":true}}');
      File(p.join(root, 'Brand', 'splash_logo.imageset', 'logo.png'))
        ..createSync(recursive: true)
        ..writeAsBytesSync([0]);
      json(
        'Brand/splash_logo.imageset',
        '{"images":[{"idiom":"universal","filename":"logo.png"}]}',
      );
      return root;
    }

    test('is silent when the named sets exist', () {
      expect(
        LaunchScreenAssets.warnings(
          infoPlist: plist('UILaunchScreen'),
          catalogs: [catalog()],
          reader: reader,
        ),
        isEmpty,
      );
    });

    test('warns for each missing set, including device variants', () {
      Directory(p.join(dir.path, 'Empty.xcassets')).createSync();
      final warnings = LaunchScreenAssets.warnings(
        infoPlist: plist('UILaunchScreen~iphone'),
        catalogs: [p.join(dir.path, 'Empty.xcassets')],
        reader: reader,
      );
      expect(warnings, [
        contains('UIColorName LaunchScreenBackground has no color set'),
        contains('UIImageName Brand/splash_logo has no image set'),
      ]);
    });

    test('warns when there is no asset catalog at all', () {
      expect(
        LaunchScreenAssets.warnings(
          infoPlist: plist('UILaunchScreen'),
          catalogs: const [],
          reader: reader,
        ),
        everyElement(contains('no asset catalog')),
      );
    });
  });
}
