import 'package:test/test.dart';
import 'package:xcross/src/shared/swift_app/builder/xcode_package_plan.dart';
import 'package:xcross/src/shared/swiftpm/dynamic_product.dart';
import 'package:xcross/src/shared/swiftpm/package_types.dart';
import 'package:xcross/src/shared/swiftpm/resource_manifest.dart';

XcodePackageConsumer _target(
  String key,
  Set<String> products, {
  bool isArchive = false,
  bool sharesProcess = false,
}) => (
  key: key,
  products: products,
  isArchive: isArchive,
  sharesProcess: sharesProcess,
);

SwiftPmBuildResult _result(String name, Set<String> targets) =>
    SwiftPmBuildResult(
      libraryPath: '/out/lib$name.a',
      dylibPaths: const [],
      modulesDir: null,
      linkedTargets: targets,
      dynamicProducts: [
        for (final product in [
          'AppPackageDependencies',
          'AppPackageDependencies2LinkPlan',
          'Dynamic',
        ])
          SwiftPmDynamicProduct(
            libraryPath: '/out/lib$product.dylib',
            packageIdentity: null,
          ),
      ],
      resourceBundles: [
        for (final target in ['App', 'Ext', 'Dynamic'])
          SwiftPmResourceBundle(
            bundlePath: '/out/P_$target.bundle',
            resources: const [],
            packageIdentity: 'p',
            targetName: target,
          ),
      ],
    );

void main() {
  test('an app and its extension each link only their own products', () {
    final plan = XcodePackagePlan.of([
      _target('lib', {'a'}, isArchive: true),
      _target('ext', {'b'}),
      _target('app', {'a', 'c'}),
    ]);
    expect(plan.isStatic, isTrue);
    expect(plan.groups, [
      {'b'},
      {'a', 'c'},
    ]);
    expect(plan.groupOf, {'ext': 0, 'app': 1, 'lib': 1});
  });

  test('targets with the same products share one library', () {
    final plan = XcodePackagePlan.of([
      _target('ext', {'a'}),
      _target('app', {'a'}),
    ]);
    expect(plan.groups, hasLength(1));
  });

  test('a dynamic framework and the app never get two static copies', () {
    final plan = XcodePackagePlan.of([
      _target('framework', {'a'}, sharesProcess: true),
      _target('app', {'b'}),
    ]);
    expect(plan.isStatic, isFalse);
    expect(plan.groups, [
      {'a', 'b'},
    ]);
    final alone = XcodePackagePlan.of([
      _target('framework', {'a'}, sharesProcess: true),
    ]);
    expect(alone.isStatic, isTrue);
  });

  test('dynamic products are embedded and bundles follow their image', () {
    final app = XcodePackageLink(
      result: _result('AppPackageDependencies', {'App'}),
      isStatic: true,
    );
    final extension = XcodePackageLink(
      result: _result('AppPackageDependencies2', {'Ext'}),
      isStatic: true,
    );
    final contents = XcodePackageLink.appContents([extension, app], app)!;
    expect(contents.dynamicProducts.map((p) => p.productName), ['Dynamic']);
    expect(contents.resourceBundles.map((b) => b.targetName), [
      'App',
      'Dynamic',
    ]);
    expect(extension.ownBundles.map((b) => b.targetName), ['Ext']);
  });
}
