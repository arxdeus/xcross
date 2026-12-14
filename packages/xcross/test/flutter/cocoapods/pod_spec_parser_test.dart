// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/cocoapods/pod_spec_parser.dart';
import 'package:xcross/src/shared/flutter/errors.dart';

void main() {
  const path = 'Pods/Plugin.podspec';
  test('long form specification supports a Swift language version', () {
    final spec = parsePodSpec('''
Pod::Specification.new do |s|
  s.name = 'Plugin'
  s.swift_version = '6.0'
end
''', path: path);
    expect(spec.swiftVersion, '6.0');
  });
  test('Darwin plugin keeps common and iOS build inputs', () {
    final spec = parsePodSpec(r'''
Pod::Spec.new do |pod|
  pod.name = 'Plugin'
  pod.version = '0.1.0'
  pod.description = <<-DESC
  pod.source_files = `not code`
  end
  DESC
  pod.source = { :git => env['URL'], :tag => "#{pod.version}" }
  pod.platform = :ios, '11.0'
  pod.source_files = 'Sources/**/*.{h,m}',
    'Other/#test.swift' # ignored
  pod.ios.source_files = ['iOS/*.m']
  pod.ios.deployment_target = '13.0'
  pod.osx.source_files = unsupported()
  pod.ios.dependency 'Flutter'
  pod.osx.dependency 'FlutterMacOS'
  pod.dependency('Maps', '>= 5.0', '< 7.0')
  pod.resource_bundles = {
    'privacy' => ['Resources/PrivacyInfo.xcprivacy', 'Images/*.png'],
  }
  pod.pod_target_xcconfig = { 'OTHER_LDFLAGS' => '$(inherited) -ObjC' }
  pod.test_spec 'Tests' do |pod|
    pod.dependency 'OCMock'
    pod.script_phase = script
  end
end
''', path: path);
    expect(spec.name, 'Plugin');
    expect(spec.version, '0.1.0');
    expect(spec.deploymentTarget, '13.0');
    expect(spec.sourceFiles, [
      'Sources/**/*.{h,m}',
      'Other/#test.swift',
      'iOS/*.m',
    ]);
    expect(spec.dependencies, {
      'Flutter': <String>[],
      'Maps': ['>= 5.0', '< 7.0'],
    });
    expect(spec.resourceBundles['privacy'], [
      'Resources/PrivacyInfo.xcprivacy',
      'Images/*.png',
    ]);
    expect(spec.xcconfig['OTHER_LDFLAGS'], r'$(inherited) -ObjC');
  });
  test('CDN defaults and explicit nested selections inherit common fields', () {
    const source = '''
{
      "name":"Kit", "platforms":{"ios":"12.0","osx":"10.14"},
      "frameworks":"Foundation", "ios":{"frameworks":["UIKit"]},
      "osx":{"frameworks":"AppKit"}, "swift_versions":["4.2","5.0"],
      "dependencies":{"Base":["~> 1.0"]}, "default_subspecs":["Core"],
      "subspecs":[{"name":"Core","source_files":"Core/*"},
        {"name":"UI","requires_arc":false,"subspecs":[
          {"name":"A","ios":{"vendored_frameworks":"A.xcframework"}},
          {"name":"B","script_phases":[{"script":"false"}]}
        ]}]
    }''';
    final spec = parsePodSpec(source, path: 'Kit.podspec.json');
    expect(spec.frameworks, ['Foundation', 'UIKit']);
    expect(spec.swiftVersion, '5.0');
    expect(spec.deploymentTarget, '12.0');
    expect(spec.sourceFiles, ['Core/*']);
    expect(spec.dependencies['Base'], ['~> 1.0']);
    final both = parsePodSpec(
      source,
      path: path,
      subspecs: {'Kit', 'Kit/UI/A'},
    );
    expect(both.sourceFiles, ['Core/*']);
    expect(both.vendoredFrameworks, ['A.xcframework']);
    final ui = parsePodSpec(source, path: path, subspecs: {'Kit/UI/A'});
    expect(ui.requiresArc, isFalse);
    expect(ui.sourceFiles, isEmpty);
    expect(ui.vendoredFrameworks, ['A.xcframework']);
    expect(
      () => parsePodSpec(source, path: path, subspecs: {'UI/B'}),
      throwsA(isA<FlutterBuildError>()),
    );
  });
  test('only directly requested ancestors contribute defaults', () {
    const source = '''
    {"name":"Foo","subspecs":[
      {"name":"A","default_subspecs":["Core"],"subspecs":[
        {"name":"Core","source_files":"Core/*"},
        {"name":"Extra","default_subspec":"Base","subspecs":[
          {"name":"Base","source_files":"Base/*"},
          {"name":"Feature","source_files":"Feature/*"}
        ]}
      ]}
    ]}''';
    const feature = 'Foo/A/Extra/Feature';
    final both = parsePodSpec(
      source,
      path: path,
      subspecs: {'Foo/A', 'Foo/A/Extra'},
    );
    expect(both.sourceFiles, ['Core/*', 'Base/*']);
    final nested = parsePodSpec(
      source,
      path: path,
      subspecs: {feature, 'Foo/A/Extra'},
    );
    expect(nested.sourceFiles, ['Base/*', 'Feature/*']);
    final leaf = parsePodSpec(source, path: path, subspecs: {feature});
    expect(leaf.sourceFiles, ['Feature/*']);
  });
  test('Ruby default :none and explicit subspec', () {
    const source = '''
Pod::Spec.new do |s|
  s.name = 'Kit'
  s.default_subspec = :none
  s.subspec 'Core' do |core|
    core.frameworks = %w[UIKit Foundation]
    core.dependency 'Kit/Support'
  end
  s.subspec 'Support' do |support|
    support.library = 'z'
    support.dependency 'Other'
  end
end''';
    expect(parsePodSpec(source, path: path).frameworks, isEmpty);
    final core = parsePodSpec(source, path: path, subspecs: {'Core'});
    expect(core.frameworks, ['UIKit', 'Foundation']);
    expect(core.libraries, ['z']);
    expect(core.dependencies.keys, ['Other']);
  });
  for (final declaration in [
    "source_files = Dir.glob('*.m')",
    'resources = "#{dir}/*"',
    "dependency 'Firebase', sdk_version",
    'script_phase = {}',
    "prepare_command = 'false'",
  ]) {
    test('rejects $declaration with podspec context', () {
      expect(
        () => parsePodSpec(
          "Pod::Spec.new do |p|\np.name = 'Plugin'\np.$declaration\nend",
          path: path,
        ),
        throwsA(
          isA<FlutterBuildError>().having(
            (e) => e.message,
            'message',
            contains(path),
          ),
        ),
      );
    });
  }
}
