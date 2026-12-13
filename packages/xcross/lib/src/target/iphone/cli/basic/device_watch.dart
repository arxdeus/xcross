// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:dart_mobile_device/host/shared/usbmux_listen.dart';
import 'package:dart_mobile_device/shared/device/models/device.dart';
import 'package:meta/meta.dart';

/// Keeps the list of iPhones up to date from usbmuxd's `Listen` events:
/// a detach drops the device at once, an attach re-reads names and iOS
/// versions with [list] (bursts within [debounce] are merged). A periodic
/// refresh also discovers Wi-Fi devices reported by tunneld, and an
/// unreachable service is reported once and retried every [retry].
@internal
final class DeviceWatch {
  DeviceWatch({
    required this.listen,
    required this.list,
    required this.onSnapshot,
    required this.onNotice,
    this.debounce = const Duration(milliseconds: 300),
    this.retry = const Duration(seconds: 2),
    this.refreshInterval = const Duration(seconds: 5),
  });

  /// A new `Listen` session.
  final Stream<UsbmuxEvent> Function() listen;

  /// The connected USB and Wi-Fi devices.
  final Future<List<Device>> Function() list;

  /// Called with the full list at start and after every change.
  final void Function(List<Device> devices) onSnapshot;

  /// Called when the device service is lost (once per outage).
  final void Function(String message) onNotice;

  final Duration debounce;
  final Duration retry;
  final Duration refreshInterval;

  /// The message for an outage.
  static const unreachable = 'The device service is not reachable; retrying…';

  List<Device>? _last;

  /// Runs until [stop] completes.
  Future<void> run(Future<void> stop) async {
    final stopped = Completer<void>();
    unawaited(
      stop.then((_) {
        if (!stopped.isCompleted) stopped.complete();
      }),
    );
    var down = false;
    while (!stopped.isCompleted) {
      final session = DeviceWatchSession(this);
      final ended = Completer<void>();
      final subscription = listen().listen(
        session.handle,
        onError: (Object _) {
          if (!ended.isCompleted) ended.complete();
        },
        onDone: () {
          if (!ended.isCompleted) ended.complete();
        },
      );
      final refresh = Timer.periodic(refreshInterval, (_) {
        unawaited(session.relistSoon(Duration.zero));
      });
      // A first read as soon as the service answers; it also covers a
      // computer with no device, which gets no Attached message at all.
      final connected = session.relistSoon(Duration.zero);
      await Future.any([ended.future, stopped.future]);
      refresh.cancel();
      session.close();
      await subscription.cancel();
      await connected.catchError((Object _) {});
      await session.drain();
      if (stopped.isCompleted) break;
      if (session.everConnected) down = false;
      if (!down) {
        down = true;
        onNotice(unreachable);
        _emit(const []);
      }
      await Future.any([Future<void>.delayed(retry), stopped.future]);
    }
  }

  void _emit(List<Device> devices) {
    final last = _last;
    if (last != null && _same(last, devices)) return;
    _last = List.unmodifiable(devices);
    onSnapshot(_last!);
  }

  static bool _same(List<Device> a, List<Device> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].udid != b[i].udid ||
          a[i].name != b[i].name ||
          a[i].type != b[i].type) {
        return false;
      }
    }
    return true;
  }

  /// UDIDs compare without dashes and case, as `PymdDevices` does.
  @visibleForTesting
  static String normalize(String udid) =>
      udid.replaceAll('-', '').toUpperCase();
}

/// One `Listen` session's state.
@internal
final class DeviceWatchSession {
  DeviceWatchSession(this.watch);

  final DeviceWatch watch;
  final Map<int, String> _udids = {};
  Timer? _timer;
  Completer<void>? _timerDone;
  Future<void>? _reading;
  bool _again = false;
  bool _closed = false;
  bool everConnected = false;

  void handle(UsbmuxEvent event) {
    everConnected = true;
    switch (event) {
      case UsbmuxAttached(:final deviceId, :final udid):
        _udids[deviceId] = DeviceWatch.normalize(udid);
        unawaited(relistSoon(watch.debounce));
      case UsbmuxDetached(:final deviceId):
        final gone = _udids.remove(deviceId);
        if (gone == null) return;
        if (_udids.values.contains(gone)) {
          unawaited(relistSoon(watch.debounce));
          return;
        }
        final last = watch._last;
        if (last == null) return;
        watch._emit([
          for (final device in last)
            if (DeviceWatch.normalize(device.udid) != gone) device,
        ]);
    }
  }

  /// Reads the list after [delay], merging requests made meanwhile and
  /// never running two reads at once.
  Future<void> relistSoon(Duration delay) {
    if (_closed) return Future<void>.value();
    _cancelTimer();
    final done = Completer<void>();
    _timerDone = done;
    _timer = Timer(delay, () async {
      _timer = null;
      _timerDone = null;
      try {
        if (_closed) return;
        if (_reading != null) {
          _again = true;
          await _reading;
        } else {
          await _read();
        }
      } finally {
        if (!done.isCompleted) done.complete();
      }
    });
    return done.future;
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
    final pending = _timerDone;
    _timerDone = null;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  Future<void> drain() => _reading ?? Future<void>.value();

  Future<void> _read() async {
    do {
      _again = false;
      if (_closed) return;
      final reading = _readOnce();
      _reading = reading;
      await reading;
      _reading = null;
    } while (_again && !_closed);
  }

  Future<void> _readOnce() async {
    try {
      final devices = await watch.list();
      if (_closed) return;
      everConnected = true;
      watch._emit(devices);
    } on Object {
      // A locked or untrusted phone: keep the previous list until a later
      // event reads it successfully.
    }
  }

  void close() {
    _closed = true;
    _cancelTimer();
  }
}
