import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/interface_builder/main_storyboard_compiler.dart';

import '../support/flutter_main_storyboard.dart';

void main() {
  test('matches ibtool for Flutter Main.storyboard', () {
    final files = MainStoryboardCompiler.compile(flutterMainStoryboard)!.files;
    expect(files.map((k, v) => MapEntry(k, sha256.convert(v).toString())), {
      'BYZ-38-t0r-view-8bC-Xf-vdC.nib':
          '058fe138c3b415c0a5f2608c42a8d56c579bf10f7b7351bd947b1c7eca4714d9',
      'Info.plist':
          '3e9bdaa408d1eb6ae5e989b813a8644e0a4a981202c536905de52a7291e69aa4',
      'UIViewController-BYZ-38-t0r.nib':
          'cbdd28d89423b2c9beef2b27ce2c9608d30d6c6a9d2e7679f79a53814444e53f',
    });
  });
  test('binds the Flutter class and renamed view nib', () {
    final files = MainStoryboardCompiler.compile(
      flutterMainStoryboard
          .replaceAll('BYZ-38-t0r', 'controller')
          .replaceAll('8bC-Xf-vdC', 'root'),
    )!.files;
    final nib = latin1.decode(files['UIViewController-controller.nib']!);
    expect(nib, contains('FlutterViewController'));
    expect(nib, contains('controller-view-root'));
    expect(files, contains('controller-view-root.nib'));
    expect(
      latin1.decode(files['Info.plist']!),
      contains('UIViewController-controller'),
    );
  });

  test('compiles modern Flutter Main.storyboard', () {
    final legacy = MainStoryboardCompiler.compile(
      flutterMainStoryboard
          .replaceFirst('width="600"', 'width="393"')
          .replaceFirst('height="600"', 'height="852"'),
    );

    final modern = MainStoryboardCompiler.compile(modernFlutterMainStoryboard);

    expect(legacy, isNotNull);
    expect(modern, isNotNull);

    expect(
      modern!.files.map(
        (key, value) => MapEntry(key, sha256.convert(value).toString()),
      ),
      legacy!.files.map(
        (key, value) => MapEntry(key, sha256.convert(value).toString()),
      ),
    );
  });

  test('rejects unsupported changes in modern storyboards', () {
    for (final xml in [
      modernFlutterMainStoryboard.replaceFirst(
        'FlutterViewController',
        'UIViewController',
      ),
      modernFlutterMainStoryboard.replaceFirst('red="1"', 'red="0"'),
      modernFlutterMainStoryboard.replaceFirst(
        'contentMode=',
        'hidden="YES" contentMode=',
      ),
      modernFlutterMainStoryboard.replaceFirst('</view>', '<subviews/></view>'),
      modernFlutterMainStoryboard.replaceFirst('8bC-Xf-vdC', '../file'),
    ]) {
      expect(MainStoryboardCompiler.compile(xml), isNull, reason: xml);
    }
  });

  test('rejects malformed or unsupported storyboards', () {
    for (final xml in [
      '<',
      flutterMainStoryboard.replaceFirst(
        'FlutterViewController',
        'UIViewController',
      ),
      flutterMainStoryboard.replaceFirst('BYZ-38-t0r', 'other'),
      flutterMainStoryboard.replaceFirst('8bC-Xf-vdC', '../file'),
      flutterMainStoryboard.replaceFirst('8bC-Xf-vdC', 'BYZ-38-t0r'),
      flutterMainStoryboard.replaceFirst('white="1"', 'white="0"'),
      flutterMainStoryboard.replaceFirst('</view>', '<subviews/></view>'),
      flutterMainStoryboard.replaceFirst('type="top"', 'type="bottom"'),
      flutterMainStoryboard.replaceFirst('width="600"', 'width="NaN"'),
      flutterMainStoryboard.replaceFirst(
        'contentMode=',
        'hidden="YES" contentMode=',
      ),
    ]) {
      expect(MainStoryboardCompiler.compile(xml), isNull, reason: xml);
    }
  });
}
