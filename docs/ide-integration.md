---
title: IDE integration
description: One command sets up VS Code or JetBrains to run, hot reload and debug on an iPhone.
---

One command per project, per IDE. Both drive the same debug adapter as the CLI.

```flow
code | Your IDE | F5 / Debug
wrench | xcross DAP | `xcross flutter dap`
zap | VM Service | breakpoints · reload
smartphone | iPhone | running app
```

> [!NOTE]
> IDE debugging (breakpoints, DevTools, hot reload buttons) is **Flutter** only today. Compose apps run from the terminal with [`xcross compose run --watch`](compose.md).

## Setup

```sh tab="VS Code"
xcross ide vscode
# then press F5 on "xcross: iOS device"
```

```sh tab="JetBrains"
xcross ide idea
# install LSP4IJ, then Debug "xcross: iOS device"
```

```steps
Install xcross for real | | Run the **installed** binary, not `dart run`. The generated files record its path.
Open the tunnel once | xcross tunnel | Optional over USB, needed for Wi-Fi. See [Tunnel](tunnel.md).
Generate the config | xcross ide vscode | Or `xcross ide idea`. Run it from the project root.
Start debugging | | Pick **xcross: iOS device** and press Debug.
```

## What each writes

```matrix
File | VS Code | JetBrains
`.vscode/xcross_dap.dart` shim | yes | no
`.vscode/launch.json` (merged) | yes | no
`.vscode/settings.json` (merged) | yes | no
`.run/xcross_ios_device.run.xml` | no | yes: never overwritten
```

## VS Code

Works in VS Code and its forks with the **Dart-Code** extension installed.

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross ide vscode</div>

```text
✓ Wrote .vscode/xcross_dap.dart
✓ Wrote /home/me/my_app/.vscode/launch.json
✓ Wrote /home/me/my_app/.vscode/settings.json
  Next  open the project in VS Code and press F5, then 'Hot Reload' / 'Restart' in the debug toolbar
```

</div>

The launch entry it upserts:

```json
{
  "name": "xcross: iOS device",
  "type": "dart",
  "request": "launch",
  "debuggerType": "flutter",
  "program": "lib/main.dart",
  "cwd": "${workspaceFolder}",
  "env": { "XCROSS": "true" },
  "args": []
}
```

When xcross has a config, `env` also gets `XCROSS_CONFIG` and `FLUTTER_ROOT`, the same values the shim carries. A second run says `Updated <path>` instead of `Wrote <path>` when it changes an existing file.

And the settings:

| Setting                     | Value                                                                              |
| --------------------------- | ---------------------------------------------------------------------------------- |
| `dart.customFlutterDapPath` | `.vscode/xcross_dap.dart` (Dart-Code starts the shim instead of Flutter's adapter) |
| `dart.promptToRunIfErrors`  | `false`                                                                            |

<details>
<summary>How the merge treats your files</summary>

`launch.json` and `settings.json` are read as JSON **or JSONC**: comments and trailing commas are fine. xcross finds its entry by name `xcross: iOS device`, a top-level `"xcross": true`, or `env.XCROSS == "true"`, and overwrites only the fields it manages. Your own keys, their order, your `env` and your `args` are kept. A legacy `"xcross": true` flag is migrated into `env`. Every other configuration is left alone.

A second run with nothing to change prints `Unchanged <path>` and does not write.

A file that is not valid JSON/JSONC, or not a JSON object, is never overwritten. The command stops with ``<path> is not valid JSON/JSONC (...) — fix it, then re-run `xcross ide vscode` `` or ``<path> must be a JSON object — fix it, then re-run `xcross ide vscode` ``. An empty file is treated as missing.

</details>

<details>
<summary>What the shim does</summary>

`.vscode/xcross_dap.dart` is a tiny Dart script with the absolute path of your `xcross` binary baked in. It runs `xcross flutter dap` and passes `--test` through for test sessions. The shim is always ours, so it is overwritten on every run. When xcross has a config, the shim also carries `XCROSS_CONFIG` and `FLUTTER_ROOT` so the IDE session sees the same setup as your terminal.

If the binary moved, the shim prints `xcross_dap: could not start xcross: <error>` followed by ``Reinstall xcross, then re-run `xcross ide vscode`.`` and exits with code 2.

</details>

## JetBrains

IntelliJ IDEA and Android Studio, through the [LSP4IJ](https://plugins.jetbrains.com/plugin/23257-lsp4ij) plugin's DAP run configurations.

```steps
Generate the run configuration | xcross ide idea | Writes `.run/xcross_ios_device.run.xml`.
Install LSP4IJ | | plugins.jetbrains.com/plugin/23257-lsp4ij
Debug **xcross: iOS device** | | Not Flutter's own Run button.
```

The run configuration starts `xcross flutter dap` over stdio, maps `*.dart` files to the adapter, and launches `lib/main.dart` from `$PROJECT_DIR$` with `env: {"XCROSS": "true"}` (plus `XCROSS_CONFIG` and `FLUTTER_ROOT` when xcross has a config). Breakpoints and stepping use the DAP and VM Service path. Restart maps to hot restart, and console `r`/`R` still work.

> [!WARNING]
> An existing `.run/xcross_ios_device.run.xml` is never overwritten. xcross prints `... already exists — merge this in yourself:` followed by the new content.

## Good to know

```cards
layers | Coexists with Flutter | Configs without `"env": {"XCROSS": "true"}` go to Flutter's own adapter.
smartphone | Several iPhones | Add `"args": ["--udid", "<UDID>"]` to the launch entry. Re-runs keep it.
wifi | Wireless | Add `"--wifi"` to `args` after `xcross tunnel --wifi`. | wireless.md
refresh | After upgrading xcross | Re-run `xcross ide vscode` to refresh the shim path.
alert | JetBrains Run button | Don't use Flutter's own button. It calls `flutter run`, which fails off-macOS.
zap | Profile and release | Add `"--profile"` or `"--release"` to `args` for an AOT build on the device. Hot reload buttons do nothing there. | flutter-build.md#build-modes-and-targets
```

## Troubleshooting

<details>
<summary>embedding ...: run xcross ide ... from the installed binary, not dart run</summary>

You ran the command from a source checkout. Install xcross and run `xcross ide vscode` (or `idea`) again, or F5 / Debug will not work.

</details>

<details>
<summary>F5 starts a normal Flutter session instead of xcross</summary>

The launch entry lost its marker. Rerun `xcross ide vscode` to restore `"env": {"XCROSS": "true"}` and the `dart.customFlutterDapPath` setting.

</details>

<details>
<summary>Other Flutter configs fail with "no Flutter SDK is configured"</summary>

Unmarked sessions fall back to `flutter debug-adapter`. Set `roots.flutterSdk`, `FLUTTER_ROOT` in the config environment, or `tools.flutter`. See [configuration](configuration.md).

</details>

<details>
<summary>Debug Console warns that the RSD tunnel daemon is not reachable</summary>

The session falls back to the slower userspace tunnel over USB. Run `xcross tunnel` once in an elevated terminal.

</details>

## Related

```cards
code | Debugging | Attach a debugger, read logs and investigate crashes. | debugging.md
refresh | Hot reload | What the toolbar buttons do. | hot-reload.md
shield | Tunnel | Required for Wi-Fi sessions. | tunnel.md
```
