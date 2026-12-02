// studio: 050 — P7-AC-34 as a source scan of the engine: nothing of the
// rejected 049 approach (a Windows build with fake services) is in the
// engine's packages: no runtime or host package, no flutter_windows.dll
// loading, none of its debug-only or fake-service messages, and the old
// feature name only where engine info says it is not reused.
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('P7-AC-34 no reference to the 049 runtime, host, Windows engine '
      'loading or its debug-only and fake-service messages', () {
    final root = p.normalize(
      p.join(
        Directory.fromUri(
          Isolate.resolvePackageUriSync(Uri.parse('package:xcross/'))!,
        ).path,
        '..',
        '..',
      ),
    );
    const banned = [
      'xcross_sim_runtime',
      'xcross_sim_host',
      'flutter_windows.dll',
      // The 049 messages (P7-R-4), as 049 wrote them.
      'runs debug builds only',
      'Debug builds only.',
      'debug only, no iPhone needed',
      'plugins without a simulator version',
      'Plugins without a simulator version',
      'sim_plugin_missing',
      'flutter-sim',
    ];
    final hits = <String>[];
    var files = 0;
    for (final package in Directory(root).listSync()) {
      final lib = Directory(p.join(package.path, 'lib'));
      if (!lib.existsSync()) continue;
      for (final entity in lib.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        files++;
        final text = entity.readAsStringSync();
        for (final word in banned) {
          final allowed =
              word == 'flutter-sim' &&
              p.basename(entity.path) == 'engine_info_command.dart';
          if (!allowed && text.contains(word)) {
            hits.add('${p.relative(entity.path, from: root)}: $word');
          }
        }
      }
    }
    expect(files, greaterThan(400), reason: 'the scan must see the packages');
    expect(hits, isEmpty);
  });
}
