---
title: Hot reload
description: Update a running Flutter app on your iPhone, choose between reload and restart, and troubleshoot a stalled session.
---

Start a [Flutter debug session](flutter-run.md), wait for `Hot reload ready`, then save your Dart edits. Press a key in the terminal running the app. For DartNative, see [dn run](dartnative-run.md#hot-reload).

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

Wait for each reload or restart to finish. A second keypress while one is in progress is ignored.

## Choose reload, restart or rebuild

| What changed? | What to do |
| --- | --- |
| Text, layout or a widget's `build` method | Press `r`. The UI updates without resetting the app's current state. |
| Startup code, `main()` or `initState()` | Press `R`. The app starts again and loses its in-memory state. |
| A native plugin, assets, build flags or iOS code | Press `q` and start `xcross flutter run` again. |

For example, navigate to a screen with a text field and type a value. Change a label in that screen's Dart file, save and press `r`. The label should change while the field keeps its value. Press `R` to check the app's initial screen instead.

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
help | How it works | Build, install or run an app. | how-it-works.md
```
