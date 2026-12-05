import 'dart:io';
import 'package:meta/meta.dart';

/// Per-OS concerns of running setup scripts: cache layout, interpreter and
/// atomic replacement.
@internal
abstract interface class SetupScriptHost {
  /// Cache file for content [digest]; [extension] (without dot) defaults to
  /// the host's script extension.
  File cachedFile(String digest, {String? extension});
  File cachePointer(String digest);
  Future<({String executable, List<String> arguments})> invocation(String path);
  void replace(File temporary, File destination);
}
