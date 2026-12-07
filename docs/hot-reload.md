---
title: Hot reload
description: Full Flutter hot reload and hot restart on a real iPhone from Windows or Linux, and exactly how xcross implements it.
---

Debug runs get the same `r` and `R` workflow as `flutter run` on a Mac. xcross reimplements Flutter's DevFS protocol itself: a persistent `frontend_server` produces incremental kernels, which are uploaded to the app and applied through the Dart VM Service.

```keys
r | Hot reload: recompile changed `lib/` files, apply, rebuild widgets
R | Hot restart: full program, fresh isolate, state reset
q / Q | Quit
Ctrl-C / Ctrl-D | Quit (a second Ctrl-C hard-kills if cleanup hangs)
```

```sh
xcross flutter run        # debug is the default, hot reload included
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross flutter run</div>

```text
  App  com.example.app debug/JIT, hot reload
  Hot reload ready — r reload  ·  R restart  ·  q quit
r
✓ Reloaded 0.4s
R
✓ Restarted 1.9s
q
  Quitting
```

</div>

## When it is available

```matrix
Session | `r` / `R`
`flutter run` (debug) | yes, after `Hot reload ready`
`flutter run` before ready | `hot reload is still preparing; wait for "Hot reload ready".`
`flutter run --profile` / `--release` | `hot reload is not supported in <mode> mode`
`flutter install` | no session, no debugger
IDE launch (F5) | yes, through the [debug adapter](ide-integration.md)
```

Keys are live from the moment the app launches. A second `r` or `R` while one is in flight is ignored, so presses never overlap and corrupt compiler state.

## How a reload works

```flow
code | Watch | content hashes of `lib/**/*.dart`
cpu | Recompile | `frontend_server` incremental dill
download | Upload | gzip PUT into DevFS
refresh | reloadSources | root isolate only
eye | Reassemble | `ext.flutter.reassemble`
```

```steps
Detect changes | | Every `.dart` file under `lib/` is hashed (FNV-1a). Hidden directories and `build/` are skipped. Only files whose content changed are invalidated, so saving without edits is a no-op: `✓ Reloaded 0.0s`.
Recompile | | The long-lived `frontend_server` gets `recompile <entrypoint>` with the changed URIs and writes an incremental `.dill` holding only the delta.
Upload to DevFS | | The dill is gzipped and `PUT` to the VM Service HTTP endpoint with `dev_fs_name` and `dev_fs_uri_b64` headers, landing at `org-dartlang-devfs://.../main.dart.dill`.
reloadSources | | Called on the **root** Flutter isolate only, found via `_flutter.listViews`. Reloading every isolate can hit a worker that rejects and discards the whole delta.
Accept or reject | | On success the compiler `accept`s the delta as its new baseline. On rejection it `reject`s, and the terminal shows `Reload rejected (try 'R' to restart)`.
Reassemble | | `ext.flutter.reassemble` rebuilds the widget tree. Best effort: a failed repaint does not fail a reload that landed.
```

## How a restart works

`R` throws away app state and boots a fresh isolate from a complete program.

```steps
Reset the compiler | | `reset` first. Without it `frontend_server` emits a delta, and an isolate cannot boot from a partial program: it never becomes runnable and looks like a hang.
Full recompile | | A complete kernel for the entrypoint.
Upload | | To `main.dart.dill` and `main.dart.swap.dill` alternately. `runInView` will not reload an identical URI, so a fixed name would make every second restart a silent no-op.
Run in each view | | `_flutter.runInView` on every `FlutterView`, then wait for `IsolateRunnable` (up to 2 minutes) rather than trusting the RPC's own return.
```

## Session setup

<details>
<summary>What happens between launch and "Hot reload ready"</summary>

1. The build already compiled a kernel at `build/.../xcross-flutter-debug/.kernel/app.dill`. Hot reload keeps its own output at `.../xcross-flutter-debug/.hotreload/app.dill`.
2. After CoreDevice launches the app, xcross waits for the VM Service through the forwarded port and subscribes to its output streams, so `print` and `log()` reach your terminal.
3. `frontend_server` is spawned with `dart` (or `dartaotruntime` for an AOT snapshot) from the Flutter SDK's `bin/cache/dart-sdk`, the patched SDK root, your `package_config.json`, the same dart-defines as the launched build, and flutter_tools' debug options. It warm-starts with `--initialize-from-dill` from the build kernel when it exists.
4. `_createDevFS` creates the device filesystem. If one with the same name already exists, it is deleted and recreated.
5. An initial `compile` primes the incremental state. Nothing is uploaded: the app already runs its bundled kernel.
6. Source hashes are snapshotted as the baseline.
7. `frontend_server` is registered as the VM Service `compileExpression` service, so debugger evaluate and DevTools Inspector work.

</details>

<details>
<summary>Expression evaluation</summary>

Without a `compileExpression` service, every evaluate fails and DevTools treats the app as a profile build, disabling Inspector and Debugger. xcross answers the service by sending `compile-expression` to the same `frontend_server` and returning the kernel bytes. Registration is best effort: reload works without it.

</details>

<details>
<summary>The frontend_server line protocol</summary>

`frontend_server_kit` drives the compiler over stdin and stdout with Flutter's own protocol: `compile`, `recompile <entry> <boundary>` followed by changed URIs, `accept`, `reject`, `reset`, `compile-expression` and `quit`. Results come back as `result <boundary>` frames naming the output dill and an error count. File paths are mapped to `package:` URIs through `package_config.json`, because the VM matches breakpoints by `package:` URI, not absolute path.

</details>

## Limits

- Only `lib/` is watched. Changes in `test/`, `bin/`, `tool/`, assets or native code need a new `xcross flutter run`.
- Hot reload has the usual Dart limits. Changes that reload rejects (for example some type shape changes) need `R`.
- Native code (SwiftPM plugins, the runner) never reloads.

> [!WARNING]
> Over Wi-Fi, a phone that locks or leaves the network takes the session with it. xcross warns `lost the connection to the app on the device` and hot reload is gone for that session. Unlock and run again.

## Troubleshooting

<details>
<summary>"hot reload unavailable" right after launch</summary>

Setup failed and the session continues without reload. The full reason follows, ending with ``Run `xcross tunnel`, then start the app again.`` Restart the tunnel and the run. If the app keeps printing, its output now comes from the device log instead.

</details>

<details>
<summary>"frontend_server snapshot missing ... hot reload disabled."</summary>

The engine cache lacks the host `frontend_server`. Fetch it:

```sh
xcross flutter precache --mode debug
```

</details>

<details>
<summary>"devFS upload failed"</summary>

The PUT to the VM Service failed or timed out (connect 10 s, upload 120 s). The connection to the device dropped. Check the tunnel, then run again.

</details>

<details>
<summary>Reload says it worked but nothing changed</summary>

Only `lib/` is watched and only content changes count. Check the file is under `lib/` and saved. Code that runs once (for example `main()` or `initState`) needs `R`.

</details>

<details>
<summary>Restart hangs</summary>

xcross waits up to 2 minutes for the new isolate and then fails with `isolate never became runnable after runInView (2m)`. Quit with `q` and run again. Add `-v` to see per-phase timings (`recompile`, `devfs-upload`, `reloadSources`, `reassemble`).

</details>

## Related

```cards
play | flutter run | Flags, devices, build modes. | flutter-run.md
code | IDE debugging | Breakpoints, evaluate, DevTools. | ide-integration.md
wifi | Wireless | Reload over Wi-Fi. | wireless.md
help | How it works | The full pipeline. | how-it-works.md
```
