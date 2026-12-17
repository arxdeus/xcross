// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:convert';
import 'dart:io';

import 'package:cli_kit/shared/http/local_http.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:dart_mobile_device/shared/device/models/device_endpoint.dart';
import 'package:frontend_server_kit/shared/compiler/frontend_server_options.dart';
import 'package:frontend_server_kit/shared/compiler/frontend_server_session.dart';
import 'package:frontend_server_kit/shared/compiler/package_uris.dart';
import 'package:frontend_server_kit/shared/process/compiler_transport.dart';
import 'package:meta/meta.dart';
import 'package:xcross/src/shared/errors/build_error.dart';
import 'package:xcross/src/shared/flutter/constants.dart';
import 'package:xcross/src/shared/flutter/errors.dart';
import 'package:xcross/src/shared/flutter/hot_reload/dart_vm_service_client.dart';
import 'package:xcross/src/shared/flutter/hot_reload/source_watcher.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/hot_reload_config.dart';

/// Drives Flutter hot reload / hot restart by:
///   1. Spawning a persistent `frontend_server` for incremental kernel diffs.
///   2. Uploading those diffs into the app's devFS over HTTP.
///   3. Calling `reloadSources` / `_flutter.runInView` on the Dart VM Service.
@internal
final class HotReloadController {
  HotReloadController({
    required HotReloadConfig config,
    required this.log,
    required this.localHttp,
    required DartVmServiceClient vm,
    required DeviceEndpoint vmService,
    required CompilerProcessFactory processFactory,
    required void Function(String) diagnostics,
  }) : _vm = vm,
       _verbose = config.verbose,
       _httpBase =
           'http://${ProcessRunner.bracketHost(vmService.host)}:'
           '${vmService.port}/',
       _frontend = FrontendServerSession(
         _frontendOptions(
           config,
           log,
           initializeFromDill:
               config.warmDill != null &&
                   localHttp.host.fileSystem.file(config.warmDill!).existsSync()
               ? config.warmDill
               : null,
         ),
         fileSystem: localHttp.host.fileSystem,
         paths: localHttp.host.paths.context,
         packageUriLoader: PackageUriLoader(
           fileSystem: localHttp.host.fileSystem,
           paths: localHttp.host.paths.context,
         ),
         processFactory: processFactory,
         diagnostics: diagnostics,
       ),
       _sources = SourceWatcher(
         config.projectRoot,
         fileSystem: localHttp.host.fileSystem,
         paths: localHttp.host.paths.context,
       );

  // Fallback devFS base URI used when `_createDevFS` does not return one.
  static const _devFsFallbackUri =
      'org-dartlang-devfs://${FlutterDeviceConstants.devFsName}/';

  // A cold device can take well over the default RPC timeout to boot an
  // isolate, so hot restart gets its own budget.
  static const _restartTimeout = Duration(minutes: 2);

  final Log log;
  final LocalHttp<PlatformHostInterface> localHttp;
  final DartVmServiceClient _vm;
  final bool _verbose;
  final String _httpBase;
  final FrontendServerSession _frontend;
  final SourceWatcher _sources;

  String? _devFsBaseUri;
  int _restartCount = 0;

  // Cleared on hot restart (which spins up a new isolate).
  String? _cachedRootIsolate;

  // Resolves the xcross build dill path here so the kit stays free of
  // project layout knowledge.
  static FrontendServerOptions _frontendOptions(
    HotReloadConfig config,
    Log log, {
    required String? initializeFromDill,
  }) {
    return FrontendServerOptions(
      dart: config.dart,
      frontendServer: config.frontendServer,
      sdkRoot: config.sdkRoot,
      packageConfig: config.packageConfig,
      entrypoint: config.entrypoint,
      outputDill: config.outputDill,
      dartDefines: config.dartDefines,
      modeOptions: [
        ...FlutterBuildMode.debug.frontendServerOptions(config.dartDefines),
        ...config.frontendOptions,
      ],
      initializeFromDill: initializeFromDill,
      onTrace: log.logTrace,
    );
  }

  /// Initial compile + devFS creation. Call once after VM Service connects.
  Future<void> initialSync() async {
    await _frontend.spawn();
    await _createDevFs();
    // Primes frontend_server's incremental state only; the app already runs
    // its bundled kernel, so a full seed-dill upload would just slow the
    // first reload.
    await _frontend.compile();
    await _frontend.accept();
    _sources.snapshot();
    await _registerExpressionCompiler();
  }

  // Registers frontend_server as the `compileExpression` service. Without
  // one, every `evaluate` fails, which DevTools reads as a profile build and
  // disables Inspector/Debugger. Best effort: reload still works without it.
  Future<void> _registerExpressionCompiler() async {
    try {
      await _vm.registerService('compileExpression', 'xcross', (params) async {
        final kernel = await _frontend.compileExpression(
          expression: params['expression'] as String? ?? '',
          definitions: _stringList(params['definitions']),
          definitionTypes: _stringList(params['definitionTypes']),
          typeDefinitions: _stringList(params['typeDefinitions']),
          typeBounds: _stringList(params['typeBounds']),
          typeDefaults: _stringList(params['typeDefaults']),
          libraryUri: params['libraryUri'] as String? ?? '',
          klass: params['klass'] as String?,
          method: params['method'] as String?,
          isStatic: params['isStatic'] == true,
        );
        // Shape mirrors flutter_tools' handler exactly; the VM reads
        // `result.kernelBytes`.
        return {
          'type': 'Success',
          'result': {'kernelBytes': base64Encode(kernel)},
        };
      });
    } on Object catch (e) {
      log.logWarn('expression evaluation unavailable: $e');
    }
  }

  // Tolerates a missing or differently-typed list: the parameter set has
  // grown over VM versions, and an absent one is empty, not an error.
  static List<String> _stringList(Object? value) => switch (value) {
    final List<Object?> list => list.whereType<String>().toList(),
    _ => const [],
  };

  Future<void> close() async {
    await _frontend.close();
    // Close the VM Service WebSocket so its socket/timers don't keep the event
    // loop alive after the session ends.
    await _vm.close();
  }

  /// Recompile changed sources, push the delta, reload the ROOT Flutter
  /// isolate only (reloading every isolate can hit a worker that rejects and
  /// discards the whole delta).
  Future<bool> reload() async {
    final changed = _sources.changedFileUris();
    if (changed.isEmpty) {
      // The step's own `✓ Reloaded 0.0s` already tells the story.
      log.logTrace('no source changes');
      return true;
    }

    final dill = await _timed(
      'recompile',
      () => _frontend.recompile(invalidated: changed),
    );
    final targetUri = await _timed('devfs-upload', () => _uploadDill(dill));

    final isolateId = _cachedRootIsolate ??= await _rootIsolateId();
    if (isolateId == null) {
      throw FlutterBuildError('no Flutter isolate to reload');
    }

    final reloaded = await _timed(
      'reloadSources',
      () => _reloadSources(isolateId, rootLibUri: targetUri),
    );
    if (!reloaded) {
      await _frontend.reject();
      return false;
    }
    await _frontend.accept();
    await _timed('reassemble', () => _reassemble(isolateId));
    return true;
  }

  /// Full restart: recompile, push (to an alternating swap dill), then
  /// `_flutter.runInView` on each view, awaiting isolate-runnable rather than
  /// the RPC's own return (which on-device can exceed the default timeout).
  Future<void> restart() async {
    final changed = _sources.changedFileUris();
    _cachedRootIsolate = null; // a new isolate comes up after runInView
    // MUST reset before recompiling: without it frontend_server emits an
    // incremental delta (to `<output-dill>.incremental.dill`), and runInView
    // cannot boot an isolate from a partial program — it just never becomes
    // runnable, which reads as a dead hang.
    await _frontend.reset();
    final dill = await _timed(
      'restart-recompile',
      () => _frontend.recompile(invalidated: changed),
    );
    _restartCount++;
    final targetUri = await _timed(
      'restart-devfs-upload',
      () => _uploadDill(dill, fileName: _restartDillName),
    );
    await _frontend.accept();

    await _vm.streamListen('Isolate');
    for (final viewId in await _flutterViewIds()) {
      await _runInView(viewId, mainScript: targetUri);
    }
  }

  // runInView won't reload an identical URI, so a stable filename would make
  // every second hot restart a silent no-op.
  String get _restartDillName =>
      _restartCount.isEven ? 'main.dart.dill' : 'main.dart.swap.dill';

  Future<bool> _reloadSources(
    String isolateId, {
    required String rootLibUri,
  }) async {
    final report = await _vm.call(
      'reloadSources',
      params: {
        'isolateId': isolateId,
        'force': false,
        'rootLibUri': rootLibUri,
      },
    );
    return report['success'] == true;
  }

  /// Best effort: a rejected repaint should not fail a reload that landed.
  Future<void> _reassemble(String isolateId) async {
    try {
      await _vm.call(
        'ext.flutter.reassemble',
        params: {'isolateId': isolateId},
      );
    } on Object catch (e) {
      log.logTrace('reassemble ignored: $e');
    }
  }

  Future<void> _runInView(String viewId, {required String mainScript}) async {
    // ORDER MATTERS: `events` is a broadcast stream, so the subscription must
    // exist before runInView fires or the event is missed.
    final runnable = _vm.waitForEvent(
      'IsolateRunnable',
      timeout: _restartTimeout,
    );
    await _timed(
      'runInView',
      () => _vm.call(
        '_flutter.runInView',
        params: {
          'viewId': viewId,
          'mainScript': mainScript,
          'assetDirectory':
              '${_devFsBaseUri ?? _devFsFallbackUri}'
              'flutter_assets/',
        },
        timeout: _restartTimeout,
      ),
    );
    // waitForEvent swallows its timeout and yields {} — surface that instead
    // of reporting a restart that never happened.
    final runnableEvent = await _timed('await-IsolateRunnable', () => runnable);
    if (runnableEvent.isEmpty) {
      throw FlutterBuildError(
        'isolate never became runnable after runInView '
        '(${_restartTimeout.inMinutes}m)',
      );
    }
  }

  // The first view's isolate id, via `_flutter.listViews`.
  Future<String?> _rootIsolateId() async {
    for (final view in await _flutterViews()) {
      if (view case {'isolate': {'id': final String id}}) return id;
    }
    return null;
  }

  Future<List<Map<String, dynamic>>> _flutterViews() async {
    final response = await _vm.call('_flutter.listViews');
    final views = response['views'] as List<dynamic>? ?? [];
    return views.whereType<Map<String, dynamic>>().toList();
  }

  Future<List<String>> _flutterViewIds() async => [
    for (final view in await _flutterViews())
      if (view case {'id': final String id}) id,
  ];

  Future<void> _createDevFs() async {
    Future<Map<String, dynamic>> create() => _vm.call(
      '_createDevFS',
      params: {'fsName': FlutterDeviceConstants.devFsName},
    );

    Map<String, dynamic> response;
    try {
      response = await create();
    } catch (e) {
      if (!e.toString().contains('already exists')) rethrow;
      // Left over from a previous session: drop it and start clean.
      try {
        await _vm.call(
          '_deleteDevFS',
          params: {'fsName': FlutterDeviceConstants.devFsName},
        );
      } on Object catch (e) {
        log.logTrace('_deleteDevFS ignored: $e');
      }
      response = await create();
    }
    _devFsBaseUri = response['uri'] as String? ?? _devFsFallbackUri;
  }

  // PUTs [dillPath] (gzipped) into devFS as [fileName]; returns its URI.
  Future<String> _uploadDill(
    String dillPath, {
    String fileName = 'main.dart.dill',
  }) async {
    final targetUri = '${_devFsBaseUri ?? _devFsFallbackUri}$fileName';
    final raw = await localHttp.host.fileSystem.file(dillPath).readAsBytes();
    final gz = GZipCodec().encode(raw);
    log.logTrace('[timing] devfs-bytes raw=${raw.length} gz=${gz.length}');

    final client = localHttp.client(
      connectionTimeout: const Duration(seconds: 10),
    );
    try {
      await _putDevFsFile(client, targetUri: targetUri, body: gz);
    } catch (e) {
      if (e is XcrossBuildError) rethrow;
      throw FlutterBuildError('devFS upload failed: $e');
    } finally {
      client.close();
    }
    return targetUri;
  }

  // contentLength must stay exact and the body must not be re-encoded or
  // chunked — the VM Service devFS handler reads exactly contentLength bytes.
  Future<void> _putDevFsFile(
    HttpClient client, {
    required String targetUri,
    required List<int> body,
  }) async {
    final request = await client.putUrl(Uri.parse(_httpBase));
    request.headers.set('dev_fs_name', FlutterDeviceConstants.devFsName);
    request.headers.set(
      'dev_fs_uri_b64',
      base64.encode(utf8.encode(targetUri)),
    );
    request.headers.contentType = ContentType('application', 'octet-stream');
    request.contentLength = body.length;
    request.add(body);
    // Bound the PUT: without this a stalled devFS handler on the device hangs
    // the whole session with no output.
    final response = await request.close().timeout(
      const Duration(seconds: 120),
    );
    await response.drain<void>().timeout(const Duration(seconds: 30));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw FlutterBuildError(
        'devFS upload failed: HTTP ${response.statusCode}',
      );
    }
  }

  // Times [body] and logs `[timing] <label> <ms>ms` (helps locate reload cost).
  Future<T> _timed<T>(String label, Future<T> Function() body) async {
    if (!_verbose) {
      final untimed = await body();
      return untimed;
    }
    final sw = Stopwatch()..start();
    try {
      return await body();
    } finally {
      log.logTrace('[timing] $label ${sw.elapsedMilliseconds}ms');
    }
  }
}
