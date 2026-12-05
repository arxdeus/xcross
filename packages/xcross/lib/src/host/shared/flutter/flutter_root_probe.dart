import 'dart:convert';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';

@internal
Future<String> flutterRootFromExecutable<T extends PlatformHostInterface>(
  String executable,
  ProcessRunner<T> runner,
) async {
  final p = runner.host.paths.context;
  final candidate = p.dirname(p.dirname(executable));
  if (_looksLikeFlutterRoot(runner.host, candidate)) return candidate;
  try {
    final result = await runner.run(executable, const [
      '--version',
      '--machine',
    ]);
    if (result.exitCode == 0) {
      final stdout = result.stdout;
      final start = stdout.indexOf('{');
      final end = stdout.lastIndexOf('}');
      if (start >= 0 && end > start) {
        final decoded = jsonDecode(stdout.substring(start, end + 1));
        if (decoded case {'flutterRoot': final String root}
            when root.isNotEmpty &&
                runner.host.fileSystem
                    .directory(p.join(root, 'bin'))
                    .existsSync()) {
          return root;
        }
      }
    }
  } on Object {
    return candidate;
  }
  return candidate;
}

bool _looksLikeFlutterRoot(PlatformHostInterface host, String root) {
  final p = host.paths.context;
  return host.fileSystem
          .directory(p.join(root, 'bin', 'internal'))
          .existsSync() ||
      host.fileSystem.directory(p.join(root, 'bin', 'cache')).existsSync();
}
