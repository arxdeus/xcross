// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/swiftpm/errors.dart';
import 'package:xcross/src/shared/swiftpm/swift_build_manifest.dart';

import 'swiftpm_test_context.dart';

void main() {
  late Directory root;
  late String products;
  late AliasedSwiftPmArtifactFileSystem fs;
  setUp(() {
    root = Directory.systemTemp.createTempSync('swift build manifest ');
    products = p.join(root.path, 'out', 'Products', 'Debug-iphoneos');
    fs = AliasedSwiftPmArtifactFileSystem(
      logicalRoot: root.path,
      physicalRoot: root.path,
    );
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('reports invalid package graphs as SwiftPM errors', () {
    for (final source in ['{', '{}']) {
      expect(
        () => swiftBuildBinaryGraph(source, const {}),
        throwsA(isA<SwiftPmError>()),
      );
    }
  });

  File graph(String id, Map<String, Object> commands) {
    return File(
        p.join(
          root.path,
          'out',
          'Intermediates.noindex',
          'XCBuildData',
          '$id.xcbuilddata',
          'manifest.json',
        ),
      )
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'commands': commands}));
  }

  Map<String, Object> link(String output, List<String> args) => {
    'tool': 'shell',
    'args': ['swiftc', ...args, '-o', output],
  };

  test('links staged products rather than Swift Build eager stubs', () async {
    final eager = p.join(
      root.path,
      'out',
      'Intermediates.noindex',
      'EagerLinkingTBDs',
      p.basename(products),
    );
    final vendor = p.join(root.path, 'vendor', 'EagerLinkingTBDs');
    graph('plan', {
      'ld': link(p.join(products, 'libLinkPlan.dylib'), [
        '-L$eager',
        '-L$products',
        '-F$eager',
        '-F$products',
        '-L',
        eager,
        '-F',
        eager,
        '-L',
        vendor,
        '-Xcc',
        '-F$eager',
        '-lAudio',
      ]),
    });
    final result = await readSwiftBuildManifest(
      fs,
      products,
      staticLinkPlanProduct: 'LinkPlan',
    );
    expect(result.staticLinkArguments, [
      '-L$products',
      '-F$products',
      '-L',
      vendor,
      '-lAudio',
    ]);
  });

  test('keeps compiler and linker selection out of dependency flags', () async {
    const frameworks = 'C:/build/Flutter.xcframework/ios-arm64';
    graph('plan', {
      'ld': link(p.join(products, 'libLinkPlan.dylib'), [
        '-F',
        frameworks,
        '-Xclang-linker',
        '--ld-path=C:/llvm/bin/ld64.lld.exe',
        '-Xcc',
        '-F',
        '-Xcc',
        frameworks,
        r'-ld-path=\\?\C:\build\xcross-swiftbuild-link.exe',
        '-ldl',
        '-framework',
        'Flutter',
      ]),
    });
    final result = await readSwiftBuildManifest(
      fs,
      products,
      staticLinkPlanProduct: 'LinkPlan',
    );
    expect(result.staticLinkArguments, [
      '-F',
      frameworks,
      '-ldl',
      '-framework',
      'Flutter',
    ]);
  });

  test(
    'recovers only framework binaries belonging to the selected link',
    () async {
      String binary(String name) => p.join(products, '$name.framework', name);
      graph('plan', {
        'ld': {
          ...link(p.join(products, 'libLinkPlan.dylib'), [
            '-F$products',
            binary('First'),
            '-Xlinker',
            '-weak_framework',
            '-Xlinker',
            'Optional',
            '-Xlinker',
            '-force_load',
            '-Xlinker',
            binary('Forced'),
            '-framework',
            'Explicit',
          ]),
          'inputs': [
            binary('First'),
            binary('Second'),
            binary('Explicit'),
            binary('Optional'),
            binary('Forced'),
            p.join(products, 'Header.framework', 'Headers', 'Header.h'),
            p.join(root.path, 'Other.framework', 'Other'),
          ],
        },
        'promoted': link(p.join(products, 'libPlugin.dylib'), [
          binary('Private'),
        ]),
      });
      final result = await readSwiftBuildManifest(
        fs,
        products,
        staticLinkPlanProduct: 'LinkPlan',
        promotedProducts: {'Plugin'},
      );
      expect(result.staticLinkArguments, [
        '-F$products',
        '-Xlinker',
        '-weak_framework',
        '-Xlinker',
        'Optional',
        '-Xlinker',
        '-force_load',
        '-Xlinker',
        binary('Forced'),
        '-framework',
        'Explicit',
        '-framework',
        'First',
        '-framework',
        'Second',
      ]);
    },
  );

  for (final simulator in [false, true]) {
    test(
      'links only XCFramework slices used by SwiftPM 6.2 objects (simulator: $simulator)',
      () async {
        if (simulator) {
          products = p.join(p.dirname(products), 'Debug-iphonesimulator');
        }
        String bundle(String name) => p.join(root.path, '$name.xcframework');
        String slice(String name) => p.join(
          bundle(name),
          simulator ? 'ios-arm64-simulator' : 'ios-arm64',
        );
        const names = ['Base', 'Device', 'Simulator', 'Unused', 'Unresolved'];
        graph('plan', {
          'ld': {
            'args': [
              'clang',
              for (final name in names.take(4)) ...[
                '-Xlinker',
                '-F${slice(name)}',
              ],
              '-o',
              p.join(products, 'libLinkPlan.dylib'),
            ],
            'inputs': [p.join(products, 'Wrapper.o')],
          },
        });
        File(p.join(root.path, 'manifest.pif')).writeAsStringSync(
          '[{"contents":{"groupTree":{"children":[{"guid":"Base","path":"/"}]}}}]',
        );
        final packageGraph = jsonEncode([
          for (final target in ['Wrapper', 'Other'])
            {
              'contents': {
                'name': target,
                'buildPhases': [
                  {
                    'type': 'com.apple.buildphase.frameworks',
                    'buildFiles': [
                      for (final name in names)
                        if ((target == 'Other') == (name == 'Unused'))
                          {
                            'fileReference': name,
                            'platformFilters': [
                              if (name == 'Device')
                                {'platform': 'ios', 'environment': ''},
                              if (name == 'Simulator')
                                {'platform': 'ios', 'environment': 'simulator'},
                            ],
                          },
                    ],
                  },
                ],
              },
            },
          {
            'contents': {
              'groupTree': {
                'children': [
                  for (final name in names)
                    {'guid': name, 'path': bundle(name)},
                ],
              },
            },
          },
        ]);
        final graphFile = File(p.join(products, swiftBuildBinaryGraphName))
          ..createSync(recursive: true)
          ..writeAsStringSync(
            swiftBuildBinaryGraph(
              packageGraph,
              names.take(4).map(slice).toSet(),
            ),
          );
        final result = await readSwiftBuildManifest(
          fs,
          products,
          staticLinkPlanProduct: 'LinkPlan',
        );
        final selected = simulator ? 'Simulator' : 'Device';
        expect(result.staticLinkArguments, [
          '-F${slice('Base')}',
          '-framework',
          'Base',
          '-F${slice(selected)}',
          '-framework',
          selected,
        ]);
        graphFile.writeAsStringSync('{');
        final corrupt = await readSwiftBuildManifest(
          fs,
          products,
          staticLinkPlanProduct: 'LinkPlan',
        );
        expect(corrupt.staticLinkArguments, isNull);
      },
    );
  }

  test(
    'matches plan by full output independently of archive and promoted graph',
    () async {
      final plan = p.join(products, 'libLinkPlan.dylib');
      final promoted = p.join(products, 'libPlugin.dylib');
      graph('old', {
        'ld': link(plan, ['-lstale']),
      }).setLastModifiedSync(DateTime.utc(2020));
      graph('plan', {
        'ld': link(plan, [
          '-L$products',
          '-Fsystem',
          '/SDK',
          '-link-objc-runtime',
          '-framework',
          'UIKit',
          '-lz',
          promoted,
          '-Xlinker',
          '-weak_framework',
          '-Xlinker',
          'Metal',
        ]),
      });
      graph('archive', {
        'libtool': link(p.join(products, 'libStat.a'), ['-lwrong']),
      });
      graph('other', {
        'ld': link(p.join(root.path, 'libLinkPlan.dylib'), ['-lwrong']),
      });
      graph('promoted', {
        'ld': link(promoted, [
          '-Xlinker',
          '-undefined',
          '-Xlinker',
          'dynamic_lookup',
        ]),
      });
      final result = await readSwiftBuildManifest(
        fs,
        products,
        staticLinkPlanProduct: 'LinkPlan',
        promotedProducts: {'Plugin'},
      );
      expect(result.staticLinkArguments, [
        '-L$products',
        '-framework',
        'UIKit',
        '-lz',
        '-lPlugin',
        '-Xlinker',
        '-weak_framework',
        '-Xlinker',
        'Metal',
        '-no_fixup_chains',
      ]);
    },
  );
  test(
    'reads active PIF and generated Clang maps without Swift header shims',
    () async {
      String map(String name, String text) =>
          (File(p.join(root.path, 'GeneratedModuleMaps-iphoneos', name))
                ..createSync(recursive: true)
                ..writeAsStringSync(text))
              .path;
      final generated = map('CMod.modulemap', 'module CMod {}');
      final headers = p.join(root.path, 'Sources', 'Core', 'Public');
      final shim = map(
        'Core.modulemap',
        'module Core { header "Core-Swift.h" }',
      );
      final explicit = (File(
        p.join(root.path, 'module.modulemap'),
      )..writeAsStringSync('module Custom {}')).path;
      graph('app', {
        'ld': link(p.join(products, 'App'), []),
        'P2:target-Custom-PACKAGE-TARGET:Custom-SDKROOT:iphoneos:Copy': {
          'outputs': [generated, shim],
        },
        'driver': {
          'args': ['-fmodule-map-file=$generated'],
        },
      });
      File(p.join(root.path, 'manifest.pif')).writeAsStringSync(
        jsonEncode([
          for (final target in ['Custom', 'Inactive'])
            {
              'contents': {
                'guid': 'PACKAGE-TARGET:$target',
                'buildConfigurations': [
                  {
                    'buildSettings': {
                      'HEADER_SEARCH_PATHS': [p.join(root.path, 'Private')],
                      'OTHER_CFLAGS': [
                        '-fmodule-map-file=${target == 'Custom' ? explicit : map('inactive.modulemap', '')}',
                      ],
                    },
                    'impartedBuildProperties': {
                      'buildSettings': {
                        'HEADER_SEARCH_PATHS': [
                          if (target == 'Custom') ...[
                            headers,
                            headers,
                          ] else
                            root.path,
                          r'$(inherited)',
                        ],
                      },
                    },
                  },
                ],
              },
            },
        ]),
      );
      final result = await readSwiftBuildManifest(
        fs,
        products,
        productName: 'App',
      );
      expect(result.moduleMapFiles, unorderedEquals([generated, explicit]));
      expect(result.headerSearchPaths, [headers]);
      expect(result.staticLinkArguments, isNull);
    },
  );
  test(
    'does not infer a missing plan from an unrelated or invalid graph',
    () async {
      graph('bad', {}).writeAsStringSync('{');
      graph('app', {'ld': link(p.join(products, 'App'), [])});
      final result = await readSwiftBuildManifest(
        fs,
        products,
        staticLinkPlanProduct: 'Missing',
      );
      expect(result.staticLinkArguments, isNull);
    },
  );
}
