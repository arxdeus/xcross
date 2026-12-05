import 'package:test/test.dart';
import 'package:xcross/src/shared/config/config.dart';
import 'package:xcross/src/shared/setup/setup_result.dart';

void main() {
  group('remoteSetupScriptUri', () {
    test('accepts https and loopback http only', () {
      expect(XcrossConfig.remoteSetupScriptUri('https://a.b/s.sh'), isNotNull);
      expect(XcrossConfig.remoteSetupScriptUri('http://a.b/s.sh'), isNull);
      expect(
        XcrossConfig.remoteSetupScriptUri('http://127.0.0.1:8/s.sh'),
        isNotNull,
      );
      expect(XcrossConfig.remoteSetupScriptUri('file:///etc/passwd'), isNull);
    });
  });

  group('SetupResult.parse', () {
    test('ignores relative and control-character paths', () {
      final ignored = <String>[];
      final result = SetupResult.parse(
        'llvm=relative/bin\nllvm=/ok/bin\nswift=/a\tb\nllvm=C:\\llvm\\bin\n',
        onUnknown: ignored.add,
      );
      expect(result.llvm, ['/ok/bin', r'C:\llvm\bin']);
      expect(result.swift, isNull);
      expect(ignored, hasLength(2));
    });
  });
}
