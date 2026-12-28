---
title: Architecture
description: See how xcross is put together, from the two build pipelines down to the layering rules CI enforces on every push.
---

A thin CLI over focused Dart packages. Two front ends (Flutter, Compose) share one back end (SDK, signing, device), and every package follows the same host / shared / target / composition layout.

```flow vertical
flutter | Flutter front end | engine cache · `frontend_server` · `gen_snapshot` · SwiftPM plugins
kotlin | Compose front end | Gradle klib · `konanc` framework · ObjC or SwiftUI runner
cpu | Native back end | Darwin SDK · `clang` · `ld64.lld` · `.app` assembly
lock | Signing | GrandSlam + anisette · provisioning · in-process codesign
smartphone | Device | RSD tunnel · CoreDevice launch · gdb-remote attach
```

## Pipelines

```text tab="Flutter"
xcross flutter run / build
   ├─ FlutterPacker
   │    ├─ IosEngineCache        engine artifacts pinned to the SDK's engine hash
   │    ├─ FlutterKernelCompiler frontend_server → app.dill
   │    ├─ DartAppFramework      iOS assets + kernel → App.framework
   │    ├─ FlutterAotSnapshotter AOT app.dill → gen_snapshot → App.framework/App + dSYM
   │    │    └─ IosGenSnapshotResolver  Flutter's gen_snapshot on macOS, xcross_gen_snapshot elsewhere
   │    ├─ Native assets         Dart build hooks → arm64 frameworks + manifest
   │    ├─ Native plugins        swift build → static link into Runner
   │    ├─ RunnerShim            clang / ld64.lld → Runner Mach-O
   │    └─ assemble              Flutter.framework + Info.plist + assets → .app
   ├─ in-process codesign → install
   └─ CoreDeviceLauncher         RSD tunnel → launch suspended → gdb-remote attach
        └─ HotReloadController   DevFS + VM Service ⇄ frontend_server
```

```text tab="Compose"
xcross compose run
   ├─ ComposePacker
   │    ├─ Resolving toolchain       JDK 21+ · Kotlin/Native prebuilt
   │    ├─ Compiling Kotlin sources  Gradle → klib
   │    ├─ Building <App>.framework  konanc (fingerprinted, skipped if unchanged)
   │    ├─ Swift packages            SwiftPM engine → AppPackageDependencies.framework
   │    ├─ Compiling Runner          ObjC or SwiftUI host → Mach-O
   │    └─ Assembling <App>.app
   ├─ in-process codesign → install
   └─ CoreDeviceLauncher             RSD tunnel → launch → native attach
        └─ ComposeWatchSession       r → rebuild if changed → reinstall → relaunch
```

## Flutter: engine and kernel

- **Engine**: downloads exactly what `flutter` would cache for your SDK's engine hash. The engine is never modified. On Linux and Windows, SDK iOS artifacts are reused only when the `FlutterEngine` revision matches, so a stale `precache` can't ship an "Invalid SDK hash" black screen.
- **Kernel**: `frontend_server` compiles your Dart to `app.dill`. Debug builds are JIT and need no `gen_snapshot`.
- **AOT**: profile and release builds compile a whole-program kernel. `FlutterAotSnapshotter` lets `gen_snapshot` write `App.framework/App`, then extracts its dSYM and strips it, as `flutter build ios` does.
- **Plugins**: On Windows and Linux, without `ios/Podfile`, xcross stages supported Flutter podspecs as Swift packages and statically links the plugin aggregate and generated registrant into Runner.
- **Dependencies**: since 2.0, SwiftPM resolves the whole plugin graph natively. An xcross manifest compiler applies host fixes to every manifest SwiftPM evaluates, without touching `Package.swift`.
- **Macros**: SwiftUI, `#Preview` and FoundationModels macros expand through the [Open Apple Macros](https://github.com/xtool-org/OpenAppleMacros) server. Release bundles ship it prebuilt. See [Swift macros](../swift-macros.md).
- **Assets**: a pure-Dart `actool` writes `Assets.car` and a pure-Dart `ibtool` compiles simple launch storyboards. Shaders compile with the host `impellerc`.

## Compose: Kotlin/Native

- **Toolchain**: `xcross compose setup` fetches the Kotlin/Native prebuilt matching your project from Maven Central and patches its host config for the Darwin SDK.
- **Framework**: `konanc` links the iOS framework. Inputs and flags are fingerprinted, so unchanged builds skip it.
- **Runner**: a generated ObjC host for `ComposeUIViewController`, or your SwiftUI `@main` with the Swift packages its Xcode target declares. `--entry auto|swift|kotlin` picks one.

## Shared back end

```cards
archive | Darwin SDK | `darwin_sdk_kit` unpacks `Xcode.xip` with pure-Dart xar, pbzx and cpio readers. | ../darwin-sdk.md
cpu | Native link | `clang` + `ld64.lld` against the SDK. No `xcodebuild`. | ../native-toolchain.md
package | SwiftPM engine | One engine builds Flutter plugins and Compose host packages. | ../swiftpm.md
lock | Signing | `apple_developer_kit`: GrandSlam login, provisioning, Mach-O signing in Dart. | ../code-signing.md
smartphone | Launch | `dart_mobile_device`: RSD tunnel, CoreDevice launch, gdb-remote. | ../tunnel.md
zap | Hot reload | `frontend_server_kit`: persistent incremental compiler. | ../hot-reload.md
```

## Flutter hot reload

```flow
code | Save | file watcher
cpu | Incremental compile | `frontend_server`
download | Upload | DevFS over VM Service
refresh | Reload | `reloadSources` + reassemble
```

`R` resets the compiler, uploads a full dill and restarts each `FlutterView`. The `frontend_server` is also registered as the VM Service's expression compiler, so debugger evaluate works on device.

## IDE debugging

`xcross_dap` is a DAP server over the same VM Service. VS Code reaches it through a shim that only intercepts `"xcross": true` configs, JetBrains through an LSP4IJ run configuration. See [IDE integration](../ide-integration.md).

## Layering

Every package splits its `lib/` the same way. The location of a file decides what it may import.

```cards
layers | `shared/` | Platform-neutral logic and interfaces. No `dart:io` acquisition, no OS checks.
cpu | `host/<os>/` | Code that only runs on `linux`, `macos` or `windows`. `host/shared` serves all hosts.
smartphone | `target/<device>/` | Code bound to an Apple target: `iphone` or `simulator`. `target/shared` serves both.
wrench | `composition/` | The only place that picks concrete hosts and wires services together.
```

```flow
cpu | `bin/xcross.dart` | thin entry point
settings | `createNativeXcrossContext()` | detect host once
layers | `composeXcrossHost()` | pick `Windows`/`Linux`/`MacOSXcrossHostContext`
code | `XcrossCli.run()` | commands get services injected
```

The entry point does almost nothing: it builds the native context, gives tool aliases (such as the bundled `xcrun`) a chance to handle the call, then runs the CLI. `bin/xcrun.dart` is the same shape and calls `context.xcrun.run(arguments)`.

<details>
<summary>How the composition root works</summary>

- `cli_kit`'s `detectPlatformHostSnapshot()` reads `Platform` exactly once and returns a `NativeHostSnapshot`: a `WindowsHost`, `LinuxHost` or `MacOSHost`, plus ABI, executable path, hostname, locale and CPU count.
- `composeXcrossHost()` switches on the host type and builds the matching `XcrossHostContext`. Each context receives every effect handle explicitly: `Log`, stdin and stdout, a `Downloader`, `DeviceSockets`, `DeviceConsole`, `SigningHttpClientFactory`, the Apple HTTP client and the VM Service output.
- `HostOperations` bundles the per-OS strategies: the setup script runner (`WindowsSetupScript` or `PosixSetupScript`), the Swift toolchain host, the Swift environment (`WindowsSwiftEnvironment` on Windows, the inherited environment on POSIX), the update policy and the Dart launcher rules.
- `composeBuildFeatures()` maps `--target-platform` to `IPhoneBuildFeatures` or `SimulatorBuildFeatures`, and refuses a simulator IPA with "Simulator builds cannot be packaged as an IPA."
- `XcrossApplication` holds the runtime, `Pymd` and `DeviceSockets`, and throws if they don't share one configured `ProcessRunner`.

</details>

## Architecture rules

The layering is not a convention on paper. `tool/repo_analyzer` is an analyzer plugin enabled in the root `analysis_options.yaml`, so `dart analyze`, IDEs and CI report the same diagnostics. It has no registries: every classification comes from where a file lives.

```matrix
Group | Rules
Platform composition | `platform_branch`, `platform_identity_bool`, `platform_registry`, `platform_visitor`, `platform_callback_dispatch`, `ambient_platform_state`, `hidden_platform_detection`, `native_acquisition`
Layering | `composition_edge`, `concrete_platform_edge`, `library_layout`, `thin_entrypoint`
Declarations and DI | `private_type`, `direct_import`, `missing_internal`, `global_service`, `hidden_dependency`, `ambient_network`, `target_host_bound`
```

Every rule is a warning, and CI runs `dart analyze --fatal-warnings`. Suppressing one takes `// ignore: repo_analyzer/<rule>` with a justification. See [Packages](packages.md#tool-repo-analyzer) for the conventions it derives.

## What CI verifies

```matrix
Workflow | Runs on | Checks
`architecture.yml` | every push and PR | `dart test` for `repo_analyzer`, `dart analyze --fatal-warnings`, all `.github/scripts/test_*.py`
`unit-tests.yml` | Linux x64/arm64, Windows x64/arm64 | package tests and a bundle smoke test of the shipped `xcrun`
`integration.yml` | Linux, Windows, macOS | real Flutter and Compose example builds, signing, Flutter simulator builds, AOT parity across hosts
`nix.yml` | Nix systems | flake checks and a Flutter example build in the Nix shell
`warm-darwin-sdk.yml` | manual | installs `Xcode.xip` with xcross and saves a per-host SDK cache
`release.yml` | tags | analyze, test, build, smoke-test, SLSA provenance attestation
`website.yml` | after a release, manual (any branch, tag or SHA), docs PRs (check only) | `check_docs.py`, site build and link check
```

The Python tests guard the workflows themselves. `test_architecture_workflow.py` rejects a disabled or mocked smoke run, an optional real build, or a weakened AOT parity check. `test_darwin_sdk_security.py` asserts the Darwin SDK is only restored from cache, never downloaded or uploaded as an artifact, and that fork jobs never see secrets. See [Security](../security.md).

## Packages

| Package               | Role                                                                         |
| --------------------- | ---------------------------------------------------------------------------- |
| `cli_kit`             | Host model, logging, spinners, TUI, process running, downloads               |
| `darwin_sdk_kit`      | Xcode archive extraction, SDK bundles, `.tbd` patching, `ld64.lld` discovery |
| `apple_developer_kit` | GrandSlam and anisette login, provisioning, codesign                         |
| `dart_mobile_device`  | `pymobiledevice3` wrappers, tunnels, port forwarding, gdb-remote             |
| `frontend_server_kit` | Incremental kernel compile, hot reload, expression evaluation                |
| `xcross`              | CLI, Flutter packer, Compose packer, SwiftPM engine, DAP, `xcrun`            |

The Open Apple Macros server is an external project ([xtool-org/OpenAppleMacros](https://github.com/xtool-org/OpenAppleMacros)) that release bundles ship prebuilt. Details per package: [Packages](packages.md).

## Related

```cards
package | Packages | APIs and dependencies of each package. | packages.md
shield | Security | Credentials, verification and endpoints. | ../security.md
play | How it works | The user-facing walkthrough. | ../how-it-works.md
code | CLI reference | Commands that drive these pipelines. | ../cli.md
```
