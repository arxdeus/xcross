---
title: Debugging
description: Set breakpoints, inspect variables, open DevTools and read device logs for an iPhone app, from any host.
---

A Flutter session on the iPhone is a real debug session. The app launches suspended, a native debugger attaches, and the Dart VM Service is forwarded to localhost, so your IDE, DevTools and the terminal all talk to the same running app.

```flow
code | IDE | VS Code · JetBrains
wrench | `xcross flutter dap` | Debug Adapter Protocol
play | `xcross flutter run` | child process
zap | VM Service | `ws://127.0.0.1:<port>/ws`
smartphone | iPhone | app on device
```

```cards
code | Breakpoints | Line, conditional and log points, exception filters.
eye | Variables and evaluate | Watch, hover and console evaluation through the expression compiler.
refresh | Hot reload | Toolbar buttons map to `r` and `R`. | hot-reload.md
alert | Crash reasons | Native aborts are explained from the device log.
```

## Pick your entry point

```sh tab="Terminal"
xcross flutter run
# r  hot reload · R  hot restart · q  quit
```

```sh tab="VS Code"
xcross ide vscode
# then F5 on "xcross: iOS device"
```

```sh tab="JetBrains"
xcross ide idea
# install LSP4IJ, then Debug "xcross: iOS device"
```

Setup details for both IDEs are on [IDE integration](ide-integration.md).

## Session keys

```keys
r | Hot reload (debug builds)
R | Hot restart (debug builds)
q | Quit the session
Ctrl-C | Stop
```

Profile and release builds are ahead-of-time (AOT) compiled, see [Build modes and targets](flutter-build.md#build-modes-and-targets). Their sessions answer `r`/`R` with `hot reload is not supported in <mode> mode: press Ctrl-C and run again after changing sources.`

## How a session is wired

```steps
Launch suspended | | `developer dvt launch --suspended --kill-existing`. IDE sessions also pass `--start-paused` so the isolate waits for breakpoints.
Attach the native debugger | | A gdb-remote client connects to `com.apple.internal.dt.remote.debugproxy`, attaches to the pid, then resumes. Prints `Debugger attached`.
Forward the VM Service | | Device port `12345` is forwarded to a free loopback port.
Print the marker | | `vm-service: ws://127.0.0.1:<port>/ws`. The DAP watches stdout for this line.
Connect | | The DAP calls `connectDebugger` with that URI. Hot reload attaches the same way and prints `Hot reload ready`.
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross flutter run</div>

```text
  Device  iPhone Mind 00008030-000664292232802E
✓ Installing to device
✓ Debugger attached
  Preparing hot reload…
  vm-service: ws://127.0.0.1:53817/ws
✓ Hot reload ready — r reload  ·  R restart  ·  q quit
```

</div>

The VM Service is launched with `--disable-service-auth-codes`, so the loopback URI is all a client needs. Point DevTools or any VM Service client at it while the session runs.

## The DAP adapter

`xcross flutter dap` is a hidden command that speaks the Debug Adapter Protocol over stdio. IDEs start it, you normally do not.

```flow vertical
code | IDE sends `launch` | with its launch configuration
help | Router inspects the config | `env.XCROSS == "true"`? (legacy: top-level `"xcross": true`)
flutter | No marker | forwarded to `flutter debug-adapter` from your Flutter SDK
play | Marker present | xcross starts `xcross flutter run --target <program> ...args` with `XCROSS_DAP=1`
```

Because unmarked sessions fall through to Flutter's own adapter, xcross can own `dart.customFlutterDapPath` without breaking your other Flutter launch configs (desktop, web, Android).

| Launch config field | Used as                                                                                                   |
| ------------------- | --------------------------------------------------------------------------------------------------------- |
| `program`           | `--target` (made relative to `cwd`).                                                                      |
| `cwd`               | Working directory. Also exported as `PWD`, so SwiftPM manifests that read it resolve against the project. |
| `args`              | Appended to `flutter run`. Put `--udid`, `--wifi`, `--profile` or `--release` here.                       |
| `env`               | Forwarded to the child process, plus the `XCROSS` marker.                                                 |

| Flag     |                                                                          |
| -------- | ------------------------------------------------------------------------ |
| `--test` | Always route to Flutter's test adapter (`flutter debug-adapter --test`). |

<details>
<summary>What the adapter supports</summary>

Advertised capabilities: configuration done, restart, terminate, conditional breakpoints, log points, delayed stack trace loading and evaluate-for-hovers. Exception filters are **All Exceptions** (off by default) and **Uncaught Exceptions** (on by default).

Breakpoints set before the app starts are acknowledged as unverified and bind once the VM Service connects. Local file paths are re-keyed to `package:` URIs from `.dart_tool/package_config.json`, which bind more reliably than `file:` URIs.

Dart-Code's `hotReload` and `hotRestart` requests, and the toolbar Restart button, write `r` and `R` to the child. They do nothing in profile and release. Restart is a **hot restart**, not a relaunch.

Attach requests are not supported: `xcross dap only supports launch requests.`

</details>

<details>
<summary>Build modes from the IDE</summary>

The mode comes from `args`. Debug is the default.

```json
{ "name": "xcross: iOS device (profile)", "type": "dart", "request": "launch",
  "program": "lib/main.dart", "env": { "XCROSS": "true" }, "args": ["--profile"] }
```

Profile builds keep the VM Service and enable the Dart sampling profiler for DevTools. Release builds have no VM Service: the IDE gets `flutter.appStarted` once the app reaches `Streaming app output`, and you get logs but no breakpoints.

</details>

<details>
<summary>Flutter SDK for the fallback adapter</summary>

Unmarked sessions need a Flutter SDK. xcross looks at `roots.flutterSdk` in the config, the config's `FLUTTER_ROOT` environment entry, and `tools.flutter`. With none it fails with:

```text
xcross dap: launch config is missing "env": {"XCROSS": "true"} and no Flutter SDK is configured — cannot fall back to the Flutter DAP.
```

</details>

## Logs

```matrix
Stream | Shows | When
App stdout via VM Service | `print`, `debugPrint` | debug and profile sessions with hot reload
Device log (`flutter: ` lines) | Dart output | when hot reload could not start, or release builds
Device log, `-v` | everything the app logs, as `[device] ...` | verbose runs
Crash summary | the abort reason or last device lines | on a native crash
```

The device log always runs, over plain usbmux `syslog`. That keeps the one line that explains a native abort (`Terminating app due to uncaught exception`, `Fatal error`, `assertion failed`, `FATAL EXCEPTION`) even when the session is not verbose.

## Native stops and crashes

The attached gdb-remote client reports every stop.

```cards
alert | `App crashed: <signal>` | The process is stopped at the fault. The reason line or last device log lines follow.
lock | `App stopped: <reason>` | A non-crash stop. The process is stopped by the debugger.
check | `App exited` | Normal exit, with its status.
```

## Compose apps

Compose runs use the same suspended launch and native attach to supervise the process, report crashes and stream logs. There is **no Kotlin source-level DAP** yet, so no IDE breakpoints. Iterate with the fast restart loop instead:

```sh
xcross compose run --watch   # r rebuilds, reinstalls and relaunches
```

See [Compose run](compose-run.md).

## Troubleshooting

<details>
<summary>Breakpoints stay grey or unverified</summary>

They bind only after the `vm-service:` line. Check the Debug Console for it. If the app is a profile or release build, breakpoints in AOT code will not hit. Remove `--profile`/`--release` from `args`.

</details>

<details>
<summary>"the iOS 17+ RSD tunnel daemon is not reachable" in the Debug Console</summary>

The IDE session fell back to the userspace tunnel over usbmux. It works over USB, but run `xcross tunnel` once in an elevated terminal for the faster kernel tunnel and for Wi-Fi.

</details>

<details>
<summary>Hot reload unavailable, app output still shows</summary>

The VM Service connection did not come up, for example after `lost the connection to the app on the device`. The session keeps running and shows Dart output from the device log. Unlock the phone, run `xcross tunnel`, then start again.

</details>

<details>
<summary>Could not publish the VM Service</summary>

In IDE sessions this is fatal, because an unreachable URI is worse than none. Check the tunnel with `xcross tunnel -v` and retry.

</details>

<details>
<summary>Debugging an App Store build fails</summary>

xcross launches the `XCR-` qualified build when one is installed. A bare bundle id from the App Store or TestFlight lacks `get-task-allow` and cannot be attached. See [bundle identity](bundle-identity.md).

</details>

## Related

```cards
code | IDE integration | One command per IDE. | ide-integration.md
refresh | Hot reload | How DevFS reload works on device. | hot-reload.md
shield | Tunnel | What the debugger rides on. | tunnel.md
smartphone | Devices | Selection, install and launch. | devices.md
```
