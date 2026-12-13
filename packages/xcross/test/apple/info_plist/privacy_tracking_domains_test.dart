import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/shared/apple/info_plist/info_plist_pipeline.dart';
import 'package:xcross/src/shared/apple/info_plist/privacy_tracking_domains.dart';
import 'package:xcross/src/shared/apple/xcodeproj/ios_bundle_resources.dart';

import '../support/native_test_file_system.dart';

void main() {
  const key = 'NSPrivacyTrackingDomains';
  late Directory app;
  setUp(() async {
    app = await Directory.systemTemp.createTemp('privacy_');
    addTearDown(() => app.delete(recursive: true));
  });

  Future<void> manifest(
    String dir,
    List<String> domains, {
    bool binary = false,
  }) async {
    final file = File(p.join(app.path, dir, 'PrivacyInfo.xcprivacy'));
    await file.parent.create(recursive: true);
    final xml = InfoPlistPipeline.serialize({key: domains});
    if (binary) {
      await file.writeAsBytes(binaryPlistResource(xml));
    } else {
      await file.writeAsString(xml);
    }
  }

  Future<void> merge(Map<String, Object?> plist) =>
      PrivacyTrackingDomains.merge(
        plist,
        fileSystem: const NativeTestFileSystem(),
        paths: p.context,
        bundleDir: app.path,
      );

  test(
    'promotes AppMetrica binary manifest domains to the app plist',
    () async {
      const domains = [
        'tracking.appmetrica.yandex.net',
        'tracking.reserve.appmetrica.yandex.net',
      ];
      await manifest(
        'AppMetrica_AppMetricaAdSupport.bundle',
        domains,
        binary: true,
      );
      final plist = <String, Object?>{};
      await merge(plist);
      expect(plist, {key: domains});
    },
  );

  test(
    'merges app and framework domains once without losing existing keys',
    () async {
      await manifest('', ['app.example', 'old.example']);
      await manifest('Frameworks/A.framework', ['a.example', 'a.example']);
      await manifest('Frameworks/A.framework/B.bundle', ['b.example']);
      final xml = InfoPlistPipeline.serialize({
        key: ['old.example'],
        'Other': true,
      });
      final plist = InfoPlistPipeline.parseBytes(
        Uint8List.fromList(binaryPlistResource(xml)),
      );
      await merge(plist);
      await merge(plist);
      expect(
        plist[key],
        unorderedEquals([
          'old.example',
          'app.example',
          'a.example',
          'b.example',
        ]),
      );
      expect(plist['Other'], true);
    },
  );

  test('ignores embedded apps, extensions and empty arrays', () async {
    await manifest('PlugIns/Widget.appex/SDK.bundle', ['widget.example']);
    await manifest('Watch/Watch.app', ['watch.example']);
    await manifest('Empty.bundle', []);
    final plist = <String, Object?>{};
    await merge(plist);
    expect(plist, isEmpty);
  });
}
