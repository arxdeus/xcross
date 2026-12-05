import 'dart:io';

import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/setup/setup_script_host.dart';

@internal
final class WindowsSetupScript implements SetupScriptHost {
  WindowsSetupScript(this.host, this.runner);

  final PlatformHostInterface host;
  final ProcessRunner runner;

  String get _directory =>
      host.paths.context.join(host.paths.cacheRoot, 'setup-scripts');

  @override
  File cachedFile(String digest, {String? extension}) => host.fileSystem.file(
    host.paths.context.join(_directory, '$digest.${extension ?? 'ps1'}'),
  );

  @override
  File cachePointer(String digest) => host.fileSystem.file(
    host.paths.context.join(_directory, '$digest.current'),
  );

  @override
  Future<({String executable, List<String> arguments})> invocation(
    String path,
  ) async => (
    executable: await runner.locateTool('powershell'),
    // Client Windows defaults to the Restricted execution policy, which
    // refuses every -File script; the user has already approved this one.
    arguments: ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', path],
  );

  @override
  void replace(File temporary, File destination) {
    try {
      temporary.renameSync(destination.path);
      return;
    } on FileSystemException {
      if (!destination.existsSync()) rethrow;
    }
    final backup = host.fileSystem.file(
      '${destination.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.bak',
    );
    destination.renameSync(backup.path);
    try {
      temporary.renameSync(destination.path);
    } on FileSystemException {
      if (!destination.existsSync() && backup.existsSync()) {
        backup.renameSync(destination.path);
      }
      rethrow;
    }
    try {
      backup.deleteSync();
    } on FileSystemException {
      return;
    }
  }
}
