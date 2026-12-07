// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:cli_kit/shared/logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/setup/setup_manifest.dart';
import 'package:xcross/src/shared/setup/setup_script.dart';

@internal
typedef SetupScriptFactory =
    SetupScriptManager Function(String source, {String kind});

/// Refreshes the cached copies of what `xcross setup` would run: the
/// configured [setupScript], else the manifest at [manifestSource] and the
/// script of every manager it lists for [hostName], installed or not.
///
/// A failing manager script is logged and skipped; a failing manifest falls
/// back to its cached copy, and throws only when there is none.
@internal
Future<void> refreshSetupScripts({
  required String? setupScript,
  required String manifestSource,
  required String hostName,
  required p.Context context,
  required SetupScriptFactory scripts,
  required Log log,
}) async {
  if (setupScript != null) {
    final script = scripts(setupScript);
    if (script.isRemote) await script.refresh();
    return;
  }
  final manifest = await loadSetupManifest(manifestSource, scripts);
  for (final manager in manifest.forHost(hostName)) {
    final script = scripts(manifest.scriptSource(manager, context));
    if (!script.isRemote) continue;
    try {
      await script.refresh();
    } on XcrossError catch (error) {
      log.logWarn('Could not refresh ${manager.name}: ${error.message}');
    }
  }
}

/// The manifest at [source], fresh when the network allows, else cached.
@internal
Future<SetupManifest> loadSetupManifest(
  String source,
  SetupScriptFactory scripts,
) async {
  final file = await scripts(
    source,
    kind: 'setup manager manifest',
  ).fetch(refreshFirst: true);
  if (file == null || !file.existsSync()) {
    throw XcrossError('Setup manager manifest does not exist: $source');
  }
  return SetupManifest.parse(file.readAsStringSync(), source: source);
}
