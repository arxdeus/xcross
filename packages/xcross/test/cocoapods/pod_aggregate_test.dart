// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/xcodeproj/pbx_project.dart';
import 'package:xcross/src/shared/cocoapods/pod_aggregate.dart';

void main() {
  test(
    'an extension without pods cannot inherit the sole Runner aggregate',
    () {
      final project = PbxProject.parse('''
    { rootObject = P; objects = {
      P = {isa = PBXProject; targets = (R);};
      R = {isa = PBXNativeTarget; name = Pods-Runner;};
    }; }
    ''', projectDirectory: '/Pods');
      expect(podAggregate(project, 'RenamedApp')?.id, 'R');
      expect(
        podAggregate(project, 'DartNativeWidgets', allowSingleFallback: false),
        isNull,
      );
    },
  );

  test('widget selects its own aggregate alongside Runner', () {
    final project = PbxProject.parse('''
    { rootObject = P; objects = {
      P = {isa = PBXProject; targets = (R,W);};
      R = {isa = PBXNativeTarget; name = Pods-Runner;};
      W = {isa = PBXAggregateTarget; name = Pods-DartNativeWidgets;};
    }; }
    ''', projectDirectory: '/Pods');
    expect(
      podAggregate(
        project,
        'DartNativeWidgets',
        allowSingleFallback: false,
      )?.id,
      'W',
    );
  });
}
