// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';

import 'package:apple_developer_kit/shared/appstoreconnect/provisioning_identifiers.dart';
import 'package:cli_kit/shared/logging/logging.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:dart_mobile_device/shared/device/gdb_remote_client.dart';
import 'package:dart_mobile_device/shared/device/models/device_endpoint.dart';
import 'package:dart_mobile_device/shared/device/transport/device_transport.dart';
import 'package:dart_mobile_device/shared/device/tunnel/port_forwarder.dart';
import 'package:dart_mobile_device/shared/network/device_sockets.dart';
import 'package:dart_mobile_device/target/iphone/device/constants.dart';
import 'package:dart_mobile_device/target/iphone/device/pymd/pymd.dart';
import 'package:dart_mobile_device/target/iphone/device/transport/device_transport_resolver.dart';
import 'package:frontend_server_kit/host/shared/process/host_compiler_process_factory.dart';
import 'package:meta/meta.dart';
import 'package:pure/pure.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/flutter/hot_reload/dart_vm_service_client.dart';
import 'package:xcross/src/shared/flutter/hot_reload/hot_reload_controller.dart';
import 'package:xcross/src/shared/flutter/hot_reload/vm_service_output.dart';
import 'package:xcross/src/shared/flutter/models/flutter/flutter_build_mode.dart';
import 'package:xcross/src/shared/flutter/models/hot_reload_config.dart';
import 'package:xcross/src/shared/flutter/vm_service_connector.dart';
import 'package:xcross/src/shared/runtime/constants.dart';
import 'package:xcross/src/target/iphone/device/core_device_launch_profile.dart';
import 'package:xcross/src/target/iphone/device/device_log.dart';
import 'package:xcross/src/target/iphone/device/jit_debugger_assist.dart';
import 'package:xcross/src/target/iphone/device/session_console.dart';

typedef _HotReloadSetup = ({
  HotReloadController? controller,
  String? unavailable,
});

const _cleanupTimeout = Duration(seconds: 2);
const _transportCloseTimeout = Duration(seconds: 3);
const _vmServiceConnectTimeout = Duration(seconds: 5);
const _vmServiceWaitTimeout = Duration(seconds: 60);
const _vmServicePollInterval = Duration(milliseconds: 800);

/// Shorter than the full discovery budget: [CoreDeviceLauncher
/// .terminateIfRunning] is best-effort and must not burn 60 s before an
/// install when tunneld has no device yet (common on first run / flaky
/// usbipd).
const _terminateDiscoveryTimeout = Duration(seconds: 8);

/// Launches an installed app on an iOS 17+ device through a CoreDevice RSD
/// tunnel. Blocks until the app exits or the user presses `q`/Ctrl-C.
@internal
final class CoreDeviceLauncher {
  CoreDeviceLauncher(
    this.pymd, {
    required this.connector,
    required this.sockets,
    required this.vmOutput,
  });
  final VmServiceConnector connector;
  final DeviceSockets sockets;
  final VmServiceOutput vmOutput;
  final Pymd pymd;
  bool get _isDap => pymd.runner.effectiveEnvironment['XCROSS_DAP'] == '1';

  /// [bundleId] must be the id the app is actually installed under — the
  /// value returned by `DeviceBackend.install`. Nothing here guesses it.
  Future<void> launch({
    required String udid,
    required String bundleId,
    required CoreDeviceLaunchProfile profile,
    Future<bool> Function()? onRestartRequested,
  }) async {
    if (!await pymd.ensureInstalled()) {
      throw XcrossError(
        'pymobiledevice3 is required for iOS 17+ but was not found.',
      );
    }

    final transport = await DeviceTransportResolver(
      pymd,
      sockets: sockets,
    ).resolve(udid: udid);
    pymd.runner.log.logTrace('device transport: ${transport.description}');
    try {
      await _runSession(
        transport: transport,
        udid: udid,
        bundleId: bundleId,
        profile: profile,
        onRestartRequested: onRestartRequested,
      );
    } finally {
      try {
        await transport.close().timeout(_transportCloseTimeout);
      } on Object catch (e) {
        pymd.runner.log.logTrace('cleanup transport: $e');
      }
    }
  }

  /// Launches an already installed app on an iOS 17+ device without attaching
  /// a debugger or holding the session open. Works for release and ad-hoc
  /// builds that do not carry `get-task-allow`.
  Future<void> launchDetached({
    required String udid,
    required String bundleId,
  }) async {
    if (!await pymd.ensureInstalled()) {
      throw XcrossError(
        'pymobiledevice3 is required for iOS 17+ but was not found.',
      );
    }

    final transport = await DeviceTransportResolver(
      pymd,
      sockets: sockets,
    ).resolve(udid: udid);
    pymd.runner.log.logTrace('device transport: ${transport.description}');
    try {
      final int pid;
      try {
        pid = await pymd.runner.log.logStep(
          'Launching',
          () => pymd.launchDetached(
            deviceArgs: transport.pymdDeviceArgs,
            bundleId: bundleId,
          ),
        );
      } catch (e) {
        pymd.runner.log.logTrace('launch failure details: $e');
        throw XcrossError(launchFailureMessage(e));
      }
      pymd.runner.log.logTrace('launched detached pid=$pid');
      pymd.runner.log.logInfo('Launched', bundleId);
    } finally {
      try {
        await transport.close().timeout(_transportCloseTimeout);
      } on Object catch (e) {
        pymd.runner.log.logTrace('cleanup transport: $e');
      }
    }
  }

  /// Best-effort: if [bundleId] is already running on the device, terminate it
  /// so a fresh install/launch doesn't collide with a live instance. Reuses the
  /// RSD tunnel (started here is left running for the subsequent launch). Never
  /// throws — logs and returns on any failure (e.g. no tunnel, app not
  /// running).
  Future<void> terminateIfRunning({
    required String udid,
    required String bundleId,
  }) async {
    try {
      if (!await pymd.ensureInstalled()) return;
      final transport = await DeviceTransportResolver(pymd, sockets: sockets)
          .resolve(
            udid: udid,
            discoveryTimeout: _terminateDiscoveryTimeout,
            // Best-effort cleanup: never mount a DDI or start a tunnel for it.
            // The launch that follows does that, with the budget for it.
            allowTunnelRepair: false,
          );
      try {
        final pid = await pymd.processIdForBundleId(
          deviceArgs: transport.pymdDeviceArgs,
          bundleId: bundleId,
        );
        if (pid == null) return;
        pymd.runner.log.logTrace(
          'app already running (pid $pid); terminating before install…',
        );
        await pymd.killPid(deviceArgs: transport.pymdDeviceArgs, pid: pid);
      } finally {
        await transport.close();
      }
    } on Object catch (e) {
      // A not-yet-mounted Developer Disk Image is the normal state here on a
      // fresh (especially wireless) boot: the launch that follows mounts it
      // with a proper budget. Its long "run xcross tunnel" message would be
      // pure noise for a condition this method expects.
      if ('$e'.contains('Developer Disk Image not mounted')) {
        pymd.runner.log.logTrace(
          'skipping pre-install terminate: DDI not mounted yet',
        );
        return;
      }
      pymd.runner.log.logWarn('could not check/terminate running app: $e');
    }
  }

  /// Launch, attach, and hold the interactive session open.
  Future<void> _runSession({
    required DeviceTransport transport,
    required String udid,
    required String bundleId,
    required CoreDeviceLaunchProfile profile,
    Future<bool> Function()? onRestartRequested,
  }) async {
    final debugproxy = await transport.debugproxyEndpoint();

    final pid = await _launchSuspended(
      transport: transport,
      bundleId: bundleId,
      appArgs: profile.argumentsForLaunch(
        isDap: _isDap,
        vmServiceBindAddress: transport.vmServiceBindAddress,
      ),
    );
    // Always on, verbose or not: a native abort (uncaught NSException,
    // misconfigured Firebase, failed plugin assertion) prints its reason to
    // the device log and nowhere else. Without it the session could only say
    // "App crashed: SIGABRT", which tells the user nothing actionable.
    final deviceLog = await DeviceLog.start(
      pymd: pymd,
      pid: pid,
      udid: udid,
      verbose: pymd.runner.log.isVerbose,
      echoDartOutput: profile.dartOutputFromDeviceLog,
    );

    try {
      final gdb = await _attachDebugger(endpoint: debugproxy, pid: pid);
      await _holdDebugSession(
        gdb: gdb,
        transport: transport,
        profile: profile,
        deviceLog: deviceLog,
        onRestartRequested: onRestartRequested,
      );
    } finally {
      await deviceLog?.close();
    }
  }

  Future<void> _holdDebugSession({
    required GdbRemoteClient gdb,
    required DeviceTransport transport,
    required CoreDeviceLaunchProfile profile,
    required DeviceLog? deviceLog,
    Future<bool> Function()? onRestartRequested,
  }) async {
    final hotReload = profile.hotReload;
    HotReloadController? hotReloadController;
    PortForwarder? vmService;
    var vmServiceConnected = false;
    // Hot-reload setup is inside the same cleanup boundary as the session. A
    // failed VM connection must not leak the attached debugger or leave a DAP
    // launch paused forever.
    final console = _createSessionConsole(
      gdb: gdb,
      profile: profile,
      deviceLog: deviceLog,
      onRestartRequested: onRestartRequested,
    );
    final consoleFuture = console.run();
    try {
      // Attach leaves the app paused. Install the reply listener before
      // resuming it: debugproxy may send its first nonfatal stop packet
      // immediately after `c`, and a broadcast stream would otherwise lose
      // that packet and leave the Debug engine paused forever.
      await resumeInitialDebugger(
        console: console,
        consoleFuture: consoleFuture,
        resume: gdb.resume,
      );
      // An immediate exit or fault already ended the session: there is no
      // app left to attach hot reload to, so skip the setup and its
      // "Debugger attached" / "Preparing hot reload" progress lines.
      if (console.isStopped) {
        await consoleFuture;
        return;
      }
      pymd.runner.log.logDone('Debugger attached');
      if (hotReload != null) pymd.runner.log.logInfo('Preparing hot reload…');
      final setupFuture = _prepareSession(
        profile: profile,
        transport: transport,
        // The session can end while setup is still polling, for example a
        // crash reported moments after launch. Stop polling then instead of
        // retrying a gone app for the whole VM Service timeout.
        cancelled: () => console.isStopped,
        onVmServiceReady: () async {
          vmServiceConnected = true;
          final forwarder = await _publishVmService(transport: transport);
          if (console.isStopped) {
            await forwarder?.close();
            throw XcrossError('Session stopped');
          }
          vmService = forwarder;
        },
      );
      final hotReloadSetup = await _awaitSetupOrStop(setupFuture, console);
      if (hotReloadSetup != null) {
        hotReloadController = hotReloadSetup.controller;
        // Without a live VM Service connection nothing forwards the app's
        // `print` output, so fall back to the device log rather than leave
        // the session silent (issue #167). Lines that arrived while setup
        // was still polling went nowhere, so replay them when the VM
        // Service never connected (it forwarded them otherwise).
        if (hotReloadController == null && profile.buildMode != null) {
          deviceLog?.echoDartOutputFromNowOn(replay: !vmServiceConnected);
        }
        console.configureHotReload(
          controller: hotReloadController,
          unavailable: hotReloadSetup.unavailable,
        );
      }
      await consoleFuture;
    } finally {
      console.stop();
      await _cleanupStep('console', () => consoleFuture);
      // Every step is timed out: a single hung flush/close on Windows left
      // `q` in a silent stuck state (no further input or output).
      await _cleanupStep('vm-service', () => vmService?.close());
      await _cleanupStep('hot-reload', () => hotReloadController?.close());
      await _cleanupStep('gdb-kill', gdb.kill);
      await _cleanupStep('gdb-close', gdb.close);
    }
  }

  SessionConsole _createSessionConsole({
    required GdbRemoteClient gdb,
    required CoreDeviceLaunchProfile profile,
    required DeviceLog? deviceLog,
    Future<bool> Function()? onRestartRequested,
  }) {
    return SessionConsole(
      console: pymd.console,
      log: pymd.runner.log,
      keyboardInput: pymd.runner.sharedStdin,
      allowPipedKeyboard: _isDap,
      gdb: gdb,
      hotReload: null,
      hotReloadUnavailable: profile.hotReload == null
          ? reloadUnavailableReason(profile.buildMode)
          : 'hot reload is still preparing; wait for "Hot reload ready".',
      onRestartRequested: onRestartRequested,
      crashReason: () => deviceLog?.crashReason,
      recentDeviceLines: () => deviceLog?.tailLines ?? const [],
    );
  }

  Future<_HotReloadSetup?> _awaitSetupOrStop(
    Future<_HotReloadSetup> setupFuture,
    SessionConsole console,
  ) async {
    final setupOrStop = await Future.any([
      setupFuture.then<_HotReloadSetup?>((setup) => setup),
      console.stopped.then<_HotReloadSetup?>((_) => null),
    ]);
    if (setupOrStop == null) {
      unawaited(
        setupFuture
            .then((setup) => setup.controller?.close())
            .catchError((Object _) {}),
      );
    }
    return setupOrStop;
  }

  /// Do not leave the console's GDB subscription and SIGINT listener alive
  /// when the first resume fails before the ordinary session await.
  @visibleForTesting
  static Future<void> resumeInitialDebugger({
    required SessionConsole console,
    required Future<void> consoleFuture,
    required Future<void> Function() resume,
  }) async {
    try {
      await resume();
    } on Object catch (error, stack) {
      console.stop();
      try {
        await consoleFuture;
      } on Object {
        // A cleanup failure must not hide the original resume failure.
      }
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Connect and attach while the app is stopped. The caller installs its GDB
  /// reply listener before it resumes the process, so no initial stop packet
  /// can be lost between `c` and subscription.
  Future<GdbRemoteClient> _attachDebugger({
    required DeviceEndpoint endpoint,
    required int pid,
  }) async {
    final gdb = GdbRemoteClient(
      sockets: sockets,
      log: pymd.runner.log,
      host: endpoint.host,
      port: endpoint.port,
    );
    final String stop;
    try {
      await gdb.connect();
      await gdb.start();
      stop = await gdb.attach(pid);
    } catch (e) {
      await gdb.close();
      throw XcrossError('Debugger attach failed: $e');
    }
    await JitDebuggerAssist(gdb, pymd.runner.log).arm(stop);
    return gdb;
  }

  Future<void> _cleanupStep(String label, Future<void>? Function() body) async {
    try {
      final future = body();
      if (future == null) return;
      await future.timeout(_cleanupTimeout);
    } on Object catch (e) {
      pymd.runner.log.logTrace('cleanup $label: $e');
    }
  }

  /// Forward the device's VM Service onto loopback and print the marker line
  /// the DAP watches for. Returns null (without the marker) if forwarding
  /// fails, since an unreachable URI is worse than none.
  Future<PortForwarder?> _publishVmService({
    required DeviceTransport transport,
  }) async {
    try {
      final endpoint = await transport.devicePortEndpoint(
        TunnelConstants.vmServicePort,
      );
      final forwarder = await PortForwarder.start(
        sockets: sockets,
        log: pymd.runner.log,
        deviceHost: endpoint.host,
        devicePort: endpoint.port,
      );
      pymd.runner.log.logInfo(
        DeviceConstants.vmServiceMarker,
        'ws://127.0.0.1:${forwarder.localPort}/ws',
      );
      return forwarder;
    } on Object catch (e) {
      if (_isDap) {
        throw XcrossError('Could not publish the VM Service: $e');
      }
      pymd.runner.log.logWarn(
        'could not publish the VM Service on loopback: $e',
      );
      return null;
    }
  }

  /// Pick the installed app that belongs to xcross.
  ///
  /// An `XCR-<identity>.<base>` entry always wins over a bare `<base>` one:
  /// the bare id is typically the user's App Store/TestFlight build, which is
  /// signed without `get-task-allow` and cannot be debugged (issue #26).
  /// Only when no qualified build is installed do we fall back to the exact
  /// requested id.
  @visibleForTesting
  static String pickInstalledBundleId({
    required Log log,
    required List<String> installed,
    required String requested,
  }) {
    final base = ProvisioningIdentifiers.sanitize(requested);
    if (installed.contains(requested) &&
        requested.startsWith(ProvisioningIdentifiers.idPrefix)) {
      return requested;
    }
    // Shortest match wins: on a device carrying several team-prefixed builds
    // of the same app, the longest match resolves to the wrong one.
    final qualified =
        installed
            .where((id) => ProvisioningIdentifiers.isQualifiedForm(id, base))
            .toList()
          ..sort(compare((id) => id.length));
    // Several identities' builds of one app are indistinguishable by suffix,
    // and picking the wrong one launches a stale binary whose engine can be
    // a whole SDK behind — hot restart then fails with kernel-version
    // mismatches ("Could not run configuration in engine"). Run/install
    // callers avoid this by passing the exact installed id; anything else
    // (attach-style flows) at least gets told the guess was ambiguous.
    if (qualified.length > 1) {
      log.logWarn(
        'several installed builds match "$requested": '
        '${qualified.join(', ')} — using ${qualified.first}. Delete the stale '
        'ones on the device if this picks wrong.',
      );
    }
    if (qualified.isNotEmpty) return qualified.first;
    return requested;
  }

  /// Launch the app suspended and return its device PID.
  Future<int> _launchSuspended({
    required DeviceTransport transport,
    required String bundleId,
    required List<String> appArgs,
  }) async {
    final int pid;
    try {
      pid = await pymd.launchSuspended(
        deviceArgs: transport.pymdDeviceArgs,
        bundleId: bundleId,
        appArguments: appArgs,
      );
    } catch (e) {
      pymd.runner.log.logTrace('launch failure details: $e');
      throw XcrossError(launchFailureMessage(e));
    }
    pymd.runner.log.logTrace('launched suspended pid=$pid');
    return pid;
  }

  /// Explain the iOS foreground requirement without dumping pymobiledevice3's
  /// Python traceback into the normal CLI output.
  static String launchFailureMessage(Object error) {
    final details = error.toString();
    if (details.contains('Background launch requested')) {
      return 'Launch failed: iOS rejected a background launch. Unlock the '
          'iPhone, keep its screen awake, and run again.';
    }
    return 'Launch failed: $details';
  }

  /// Why `r`/`R` do nothing in a session without hot reload.
  @visibleForTesting
  static String reloadUnavailableReason(FlutterBuildMode? buildMode) =>
      switch (buildMode) {
        FlutterBuildMode.profile || FlutterBuildMode.release =>
          'hot reload is not supported in ${buildMode!.name} mode: press '
              'Ctrl-C and run again after changing sources.',
        // Compose (Kotlin/Native, AOT) has no in-place reload at all, so the
        // Flutter-specific "frontend_server artifacts missing" wording would
        // be actively misleading there. The Compose path supplies its own
        // rebuild-and-restart handler instead, and never reaches this text.
        _ =>
          'this session has no in-place reload: press Ctrl-C and run again '
              'after changing sources.',
      };

  /// Spin up hot reload when [profile] carries its config. Otherwise publish
  /// the VM Service, if the app serves one, and stream the app's output.
  Future<_HotReloadSetup> _prepareSession({
    required CoreDeviceLaunchProfile profile,
    required DeviceTransport transport,
    required Future<void> Function() onVmServiceReady,
    required bool Function() cancelled,
  }) => switch (profile.hotReload) {
    final hotReload? => _trySpinUpHotReload(
      hotReload: hotReload,
      transport: transport,
      onVmServiceReady: onVmServiceReady,
      cancelled: cancelled,
    ),
    null => _streamAppOutput(
      profile: profile,
      transport: transport,
      onVmServiceReady: onVmServiceReady,
      cancelled: cancelled,
    ),
  };

  Future<_HotReloadSetup> _streamAppOutput({
    required CoreDeviceLaunchProfile profile,
    required DeviceTransport transport,
    required Future<void> Function() onVmServiceReady,
    required bool Function() cancelled,
  }) async {
    if (profile.debuggingEnabled) {
      await _tryPublishVmService(
        transport: transport,
        onVmServiceReady: onVmServiceReady,
        cancelled: cancelled,
      );
    }
    pymd.runner.log.logInfo(
      'Streaming app output ${pymd.runner.log.dim('— Ctrl-C to stop')}',
    );
    return (
      controller: null,
      unavailable: reloadUnavailableReason(profile.buildMode),
    );
  }

  /// Wait for the app's VM Service and publish it for DevTools and other
  /// clients. A failure leaves the session running without it.
  Future<void> _tryPublishVmService({
    required DeviceTransport transport,
    required Future<void> Function() onVmServiceReady,
    required bool Function() cancelled,
  }) async {
    DartVmServiceClient? vm;
    try {
      final endpoint = await transport.devicePortEndpoint(
        TunnelConstants.vmServicePort,
      );
      vm = await _waitForVmService(
        _vmServiceWsUri(endpoint),
        cancelled: cancelled,
      );
      await onVmServiceReady();
    } on Object catch (e) {
      if (cancelled()) return;
      pymd.runner.log.logWarn('VM Service unavailable: $e');
    } finally {
      await vm?.close();
    }
  }

  static Uri _vmServiceWsUri(DeviceEndpoint endpoint) => Uri.parse(
    'ws://${ProcessRunner.bracketHost(endpoint.host)}:${endpoint.port}/ws',
  );

  /// Spin up hot reload with [hotReload].
  ///
  /// Returns the reason alongside a null controller instead of swallowing it:
  /// the session stays alive without hot reload, and `r`/`R` have to be able
  /// to say why they do nothing.
  Future<_HotReloadSetup> _trySpinUpHotReload({
    required HotReloadConfig hotReload,
    required DeviceTransport transport,
    Future<void> Function()? onVmServiceReady,
    bool Function()? cancelled,
  }) async {
    DartVmServiceClient? vm;
    HotReloadController? controller;
    try {
      final vmService = await transport.devicePortEndpoint(
        TunnelConstants.vmServicePort,
      );
      vm = await _waitForVmService(
        _vmServiceWsUri(vmService),
        cancelled: cancelled,
      );
      await onVmServiceReady?.call();
      // A wireless session dies quietly when the phone locks, sleeps off the
      // network, or the tunnel drops. Without this, `r`/`R` just start
      // failing with opaque RPC errors while the console looks healthy.
      vm.onConnectionLost = () => pymd.runner.log.logWarn(
        'lost the connection to the app on the device — the phone locked, '
        'left the network, or the tunnel dropped. Hot reload is gone for '
        'this session: unlock the phone and run again.',
      );
      // `print` and `log()` reach us only over these streams — the debugger
      // attached to an already-launched process, so it owns no stdio for the
      // app.
      await vmOutput.forwardVmServiceOutput(vm, ownsLogging: !_isDap);
      controller = HotReloadController(
        localHttp: pymd.localHttp,
        log: pymd.runner.log,
        processFactory: HostCompilerProcessFactory(pymd.runner),
        diagnostics: pymd.runner.log.logTrace,
        config: hotReload,
        vm: vm,
        vmService: vmService,
      );
      await controller.initialSync();
      pymd.runner.log.logInfo(
        'Hot reload ready '
        '${pymd.runner.log.dim('— r reload  ·  R restart  ·  q quit')}',
      );
      return (controller: controller, unavailable: null);
    } catch (e) {
      if (controller != null) {
        await controller.close();
      } else {
        await vm?.close();
      }
      if (_isDap) throw XcrossError('Hot reload setup failed: $e');
      pymd.runner.log.logWarn('hot reload unavailable: $e');
      return (
        controller: null,
        unavailable:
            'hot reload could not start over the ${transport.description}: '
            '$e\nRun `xcross tunnel`, then start the app again.',
      );
    }
  }

  /// Poll until the VM Service WebSocket is accepting connections.
  ///
  /// Gives up early, with the same failure as a timeout, once [cancelled]
  /// returns true.
  Future<DartVmServiceClient> _waitForVmService(
    Uri wsUri, {
    bool Function()? cancelled,
  }) async {
    final vm = DartVmServiceClient(log: pymd.runner.log, connector: connector);
    Object? lastError;
    final connected = await ProcessRunner.pollUntil<DartVmServiceClient>(
      timeout: _vmServiceWaitTimeout,
      interval: _vmServicePollInterval,
      cancelled: cancelled,
      attempt: () async {
        try {
          await vm.connect(wsUri, timeout: _vmServiceConnectTimeout);
          return vm;
        } on Object catch (e) {
          lastError = e;
          rethrow;
        }
      },
    );
    if (connected != null) return connected;
    await vm.close();
    throwVmServiceConnectionFailure(lastError);
  }

  @visibleForTesting
  static Never throwVmServiceConnectionFailure(Object? lastError) {
    if (lastError case final Error error) throw error;
    if (lastError case final Exception error) throw error;
    if (lastError != null) {
      throw XcrossError('VM Service connection failed: $lastError');
    }
    throw XcrossError('VM Service did not become available');
  }
}
