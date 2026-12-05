import 'dart:io';
import 'package:meta/meta.dart';

/// Per-OS concerns of running setup scripts: cache layout, interpreter and
/// atomic replacement.
@internal
abstract interface class SetupScriptHost {
  /// Cache file for content [digest], keeping the script's [extension]
  /// (without dot) when it has one.
  File cachedFile(String digest, {String? extension});
  File cachePointer(String digest);

  /// The executable to start for interpreter [command].
  Future<String> locate(String command);
  void replace(File temporary, File destination);
}
