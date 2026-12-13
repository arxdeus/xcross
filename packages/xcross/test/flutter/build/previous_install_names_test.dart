import 'dart:io';

import 'package:test/test.dart';
import 'package:xcross/src/shared/flutter/build/internal/previous_install_names.dart';

const _directive = r'$ld$previous$/old$$2$13.2.1$17.3$_$sFoo$';
const _stub =
    '''
--- !tapi-tbd
tbd-version: 4
targets: [arm64e-ios, arm64-ios-simulator]
install-name: '/new'
exports:
  - targets: [arm64e-ios]
    symbols: ['$_directive']
...
''';

Map<String, String> _parse(String source, [int os = 0x0f0100]) =>
    previousInstallNames(source, installName: '/new', minimumOs: os);

void main() {
  const expected = {r'_$sFoo': '/old'};
  test('preserves Swift names over a half-open deployment range', () {
    expect(_parse(_stub, 0x0d0200), isEmpty);
    expect(_parse(_stub, 0x0d0201), expected);
    expect(_parse(_stub, 0x1102ff), expected);
    expect(_parse(_stub, 0x110300), isEmpty);
    expect(_parse(_stub.replaceAll('arm64e-ios', 'arm64-ios')), expected);
  });
  test('uses arm64 over arm64e when both are available', () {
    final mixed = _stub.replaceFirst(
      'targets: [arm64e-ios,',
      'targets: [arm64-ios, arm64e-ios,',
    );
    expect(_parse(mixed), isEmpty);
    expect(_parse(mixed.replaceFirst('[arm64e-ios]', '[arm64-ios]')), expected);
  });
  test('requires matching library, format and device export targets', () {
    for (final source in [
      'bad: [',
      '$_stub$_stub',
      _stub.replaceFirst('/new', '/other'),
      _stub.replaceFirst('version: 4', 'version: 3'),
      _stub.replaceFirst('exports:', 'reexports:'),
      _stub.replaceFirst('[arm64e-ios]', '[arm64-ios-simulator]'),
      _stub.replaceFirst('[arm64e-ios]', '[arm64-macos]'),
      _stub.replaceFirst('[arm64e-ios]', 'arm64-ios'),
      _stub.replaceFirst('arm64e-ios, ', ''),
    ]) {
      expect(_parse(source), isEmpty, reason: source);
    }
  });
  test('ignores malformed and non-iOS directives', () {
    for (final directive in [
      _directive.replaceFirst(r'$2$', r'$7$'),
      _directive.replaceFirst('/old', '@rpath/old'),
      _directive.replaceFirst('/old', '/../old'),
      _directive.replaceFirst('13.2.1', '13.256'),
      _directive.replaceFirst('13.2.1', '13..1'),
      _directive.replaceFirst('17.3', '65536'),
      _directive.replaceFirst('17.3', '12'),
      _directive.replaceFirst(r'_$sFoo', ''),
      _directive.substring(0, _directive.length - 1),
    ]) {
      expect(
        _parse(_stub.replaceFirst(_directive, directive)),
        isEmpty,
        reason: directive,
      );
    }
  });
  test('drops only conflicting active symbols regardless of order', () {
    final other = _directive.replaceFirst('/old', '/other');
    final unique = _directive.replaceFirst('Foo', 'Bar');
    final inactive = unique
        .replaceFirst('/old', '/other')
        .replaceFirst('17.3', '15');
    final entries = [_directive, other, _directive, unique, unique, inactive];
    expect(_parse(_stub.replaceFirst(_directive, entries.join("', '"))), {
      r'_$sBar': '/old',
    });
  });
  final sdkStub = Platform.environment['XCROSS_TEST_CORE_FOUNDATION_TBD'];
  if (sdkStub != null) {
    test('reads the SDK CoreFoundation stub', () {
      final names = previousInstallNames(
        File(sdkStub).readAsStringSync(),
        installName: '/usr/lib/swift/libswiftCoreFoundation.dylib',
        minimumOs: 0x0f0100,
      );
      expect(
        names[r'_$s12CoreGraphics7CGFloatV10addProductyyAC_ACtF'],
        '/usr/lib/swift/libswiftCoreGraphics.dylib',
      );
    });
  }
}
