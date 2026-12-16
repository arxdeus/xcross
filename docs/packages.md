---
title: Packages
description: Know what each of the seven Dart packages in the xcross monorepo does, what it exposes, and how they fit together.
---

xcross is a Dart workspace of seven packages. Six are reusable libraries with no knowledge of Flutter or Compose. The seventh, `xcross`, composes them into the CLI.

```flow
wrench | `cli_kit` | host model · processes · logs
archive | `darwin_sdk_kit` | Xcode.xip → SDK
lock | `apple_developer_kit` | login · provisioning · sign
smartphone | `dart_mobile_device` | tunnel · launch · gdb-remote
zap | `frontend_server_kit` | incremental kernel
image | `image_codec` | SVG · PDF · HEIC · AVIF → pixels
```

All six feed `xcross`, which owns the CLI, both packers, the SwiftPM engine, the DAP server and the bundled `xcrun`.

## Dependency graph

```text
xcross 2.1.3
 ├─ apple_developer_kit 1.0.0 ─┐
 ├─ darwin_sdk_kit 1.0.0 ──────┤
 ├─ dart_mobile_device 1.0.0 ──┼─ cli_kit 1.0.0
 ├─ frontend_server_kit 1.0.0 ─┘
 ├─ image_codec 1.0.0
 └─ cli_kit 1.0.0
```

`cli_kit` is the only foundation. The four domain kits depend on it and never on each other. `image_codec` depends on no other kit. Only `xcross` sees all of them.

## Layout every package follows

```matrix
Folder | Holds | May depend on
`shared/` | platform-neutral logic, models, interfaces | other `shared/` code
`host/<os>/` | Linux, macOS or Windows implementations | `shared/`, `host/shared/`
`target/<device>/` | `iphone` or `simulator` specifics | `shared/`, `target/shared/`
`composition/` | concrete wiring, host detection | everything
`src/` | the same split, for `@internal` code | same rules
```

The folders are enforced by [`repo_analyzer`](#tool-repo-analyzer). A new file is classified by its path, so adding a component never needs a registry edit.

## cli_kit

> Shared CLI utilities: logging and spinners, process runners, downloads, and host privilege helpers.

```cards
cpu | Host model | `PlatformHostInterface` with `WindowsHostInterface`, `LinuxHostInterface`, `MacOSHostInterface` subtypes.
wrench | Processes | `ProcessRunner`, `ProcessExecutor`, `CapturedProcess`, `ProcessToolLookup`.
eye | Output | `Log`, `StreamLogOutput`, `Step`, `ProgressBar`, an `AnsiTui` renderer.
download | Downloads | `Downloader` with `DownloadNotFoundError` for a clean 404.
```

- **Host facets**: every host exposes `HostEnvironmentInterface`, `HostFileSystemInterface`, `HostPathsInterface`, `HostProcessInterface`, `HostPermissionsInterface` and `HostPrivilegesInterface`. Code takes the facet it needs, not `dart:io`.
- **Composition**: `composition/native_host.dart` has `detectPlatformHostSnapshot()`. It reads `Platform` once and returns a `NativeHostSnapshot` (host, `Abi`, resolved executable, hostname, locale, CPU count).
- **Targets**: `PlatformTargetInterface` is the root of Apple target identities that other kits extend.
- Dependencies: `cli_util`, `meta`, `path`, `posix`, `pure`.

## darwin_sdk_kit

> Resolve and install Darwin/iOS SDK artifact bundles from `Xcode.xip` on Linux and Windows, plus `ld64.lld` discovery.

```cards
archive | Archive readers | `XcodeXipExtractor` and `CpioReader` (xar, pbzx and cpio in pure Dart). | darwin-sdk.md
layers | SDK model | `DarwinSdk` and `DarwinSdkRepository` locate installed SDK bundles.
wrench | `.tbd` patching | `TbdBundlePatch` rewrites text stubs so `ld64.lld` links against them.
cpu | Toolchain | `DarwinToolchainResolver` finds `clang`, `ld64.lld` and Swift for a host.
```

- **Targets**: `IosTarget`, `IPhoneTarget` and `SimulatorTarget`, with build platforms `IPhoneBuildPlatform` and `SimulatorBuildPlatform` under `target/iphone` and `target/simulator`.
- Errors surface as `DarwinSdkError`, and linker failures caused by stubs as `TbdLinkerDiagnostic`.
- Dependencies: `archive`, `async`, `cli_kit`, `xml`.

## apple_developer_kit

> Apple Developer tooling for Dart: GrandSlam/anisette login, App Store Connect provisioning, and in-process codesigning.

```cards
key | GrandSlam | `GrandSlamClient`, `GrandSlamSession`, two-factor errors, `GrandSlamAppTokenExchange`. | authentication.md
wifi | Anisette | `AnisetteProvider` and `OmnisetteAnisetteProvider` over an `OmnisetteSocket`. | authentication.md
settings | Provisioning | `DeveloperServicesClient`, `DevelopmentProvisioningClient`, `AscClient`, `AscProvisioning`. | bundle-identity.md
lock | Signing | `BundleSigner`, `AdHocSigner` and `SigningAsset` sign Mach-O in Dart. | code-signing.md
shield | At-rest secrets | `LocalCipher`, `GrandSlamSessionStore`, `AscCredentials`. | security.md
check | Capabilities | `AscCapabilities` with `CapabilityRefused` and `AppGroupsUnsupported`. | entitlements.md
```

- **HTTP**: `AppleHttpClientFactory` adds Apple's two root CAs to the trust store for Apple traffic, because Dart's Linux and Windows roots may not chain GrandSlam. See [Security](security.md#network-endpoints).
- **Host code**: per-OS machine identity (`/etc/machine-id`, `IOPlatformUUID`, `MachineGuid`) and file permissions live in `src/host/<os>`.
- **Composition**: `composition/apple_host.dart` builds the host services for the current OS.
- Dependencies: `basic_utils`, `cli_kit`, `crypto`, `http`, `pointycastle`, `propertylistserialization`, `pure`, `web_socket_channel`.

## dart_mobile_device

> iOS device transport for Dart: `pymobiledevice3` wrappers, RSD tunnels, port forwarding, and a GDB remote debug proxy.

```cards
smartphone | Devices | `Pymd`, `PymdDevices`, `PymdDeviceResolver`, `Device`, `DeviceTransportResolver`. | devices.md
usb | Tunnels | `TunneldInvocation`, `TunnelAvailability`, `TunnelError`, `TunnelPrivilegeError`. | tunnel.md
eye | Debug | `GdbRemoteClient` speaks the protocol `debugserver` speaks. | debugging.md
refresh | Networking | `PortForwarder` and `DeviceSockets` bring the VM Service to localhost.
check | Preparation | `DevicePreparation`, `DeviceDiagnostics`, `OsVersion`.
code | Console | `DeviceConsole` for prompts during pairing.
```

- **Host code**: `host/linux`, `host/macos`, `host/windows` hold the per-OS device and tunnel policy (`DeviceHostPolicy`).
- Dependencies: `cli_kit` only. Everything device-side goes through the `pymobiledevice3` executable, configurable as `tools: pymobiledevice3:`.

## frontend_server_kit

> Drive a persistent `frontend_server` subprocess for incremental kernel compile, hot reload, and expression evaluation (including Flutter targets).

```cards
zap | Session | `FrontendServerSession` keeps compile state between reloads. | hot-reload.md
settings | Options | `FrontendServerOptions` and `CompilerProcessFactory` start the compiler.
code | Transport | `CompilerTransport` speaks the stdin/stdout protocol.
package | Package URIs | `PackageUris` and `PackageUriLoader` read `package_config.json`.
```

Failures raise `FrontendServerException`. Dependencies: `async`, `cli_kit`, `package_config`.

## image_codec

> Pure-Dart image decoding: SVG and PDF rasterization, HEIC, HEIF and AVIF decoding, and ICC color conversion to sRGB. No native code.

```cards
image | Bitmaps | `BitmapSource` decodes PNG, JPEG, GIF, BMP, TIFF, WebP, TGA, ICO and the HEIF family to premultiplied BGRA, honoring EXIF orientation and ICC profiles.
layers | Vectors | `VectorImage` with `SvgImage` (renders like `actool`'s CoreSVG) and `PdfImage` (first page, shadings, soft masks, embedded-font text).
cpu | HEIF | `HeifDecoder` with a pure-Dart HEVC intra decoder for HEIC/HEIF and an AV1 decoder for AVIF: grids, alpha, transforms, PQ/HLG to SDR.
```

- **Limits**: 16384 px on a side and 64 megapixels. Bad input throws a `FormatException` naming the file, and undrawable features go to `onWarning`.
- Dependencies: `archive`, `image`, `meta`, `xml`.

## xcross

> Build, run, and hot-reload Flutter iOS apps natively from Linux and Windows with official Swift and LLVM toolchains. The same CLI also builds Compose Multiplatform iOS apps.

```flow vertical
code | `bin/xcross.dart`, `bin/xcrun.dart` | thin entry points
wrench | `lib/src/composition/` | `XcrossHostContext`, `HostOperations`, `XcrossApplication`, `XcrossRuntime`
cpu | `lib/src/host/{linux,macos,windows,shared}/` | compose, flutter, runtime, sdk, setup, swiftpm, update, xcrun
layers | `lib/src/shared/` | apple, auth, cache, cli, compose, config, dap, device, flutter, sdk, swiftpm, update
smartphone | `lib/src/target/{iphone,simulator,shared}/` | device and simulator build features
```

- **CLI**: `XcrossCli.run()` and `XcrossCli.buildRunner()` build the `args` command tree. See [CLI reference](cli.md).
- **Build features**: `composeBuildFeatures()` returns `IPhoneBuildFeatures` or `SimulatorBuildFeatures` for `--target-platform iphone|simulator`.
- **Flutter target policies**: `IPhoneFlutterTarget` and `SimulatorFlutterTarget`.
- **Everything is `@internal`**: `xcross` exposes no public library API. Its public surface is the CLI.
- Notable third-party dependencies: `dds` and `vm_service` (DAP, hot reload), `image` and `image_codec` (pure-Dart `actool`), `yaml_edit` (config editing), `ffi`, `completion`.

## Running tests

CI runs [hottest](https://github.com/passsy/hottest) with a fresh worker per test file so packages don't share mutable state between files. From the workspace root, install the same version as `.github/actions/setup-hottest` and run a package's suite:

```sh
dart pub get
dart pub global activate hottest 0.2.0
(cd packages/xcross && dart pub global run hottest --isolate-files)
```

Replace `xcross` with the package you are working on. For a faster local loop, run `dart pub global run hottest --watch` in that package directory.

## Tool: repo analyzer

`tool/repo_analyzer` is an analyzer plugin enabled for every workspace package through the root `analysis_options.yaml`:

```yaml
plugins:
  repo_analyzer:
    path: tool/repo_analyzer
```

It replaced an older `tool/architecture` guard that needed every composition file and public declaration listed by hand. It derives everything from conventions:

| Concern                 | Convention                                                                                                              |
| ----------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| Composition roots       | `lib/[src/]composition/**`, `bin/`, `tool/`, `hook/`                                                                    |
| Host ownership          | `lib/[src/]host/<os>/**` (`host/shared` is shared)                                                                      |
| Target ownership        | `lib/[src/]target/<device>/**`, also nested below `host/<os>/`                                                          |
| Platform identity types | `PlatformHostInterface`, `PlatformTargetInterface`, `*PlatformInterface` and subtypes                                   |
| Services                | native effect handles, HTTP clients, hosts, abstract interfaces with `void`/`Future` commands, and anything holding one |
| Visibility              | public top-level declarations in `lib/src/`, `*_test.dart`, `tool/`, `bin/`, `hook/` must be `@internal`                |
| Fixtures                | packages nested under another package's `test/` or `example/` are skipped                                               |

<details>
<summary>What the rules catch, in plain words</summary>

- **No platform branching in shared code**: `platform_branch`, `platform_identity_bool`, `hidden_platform_detection` and `ambient_platform_state` reject `Platform.isWindows` checks and boolean "is this Windows" flags outside composition. Pick a host implementation instead.
- **No hidden effects**: `native_acquisition`, `ambient_network`, `global_service` and `hidden_dependency` reject code that grabs `stdout`, opens an `HttpClient` or keeps a service in a global. Services are injected.
- **Correct edges**: `composition_edge` and `concrete_platform_edge` stop shared code from importing composition or a concrete OS host. `target_host_bound` keeps target code host-neutral.
- **Thin entry points**: `thin_entrypoint` keeps `bin/` free of logic.
- **Layout and visibility**: `library_layout`, `missing_internal`, `private_type`, `direct_import`.

</details>

```sh
(cd tool/repo_analyzer && dart pub global run hottest --isolate-files)
dart analyze --fatal-warnings
```

> [!TIP]
> After changing a rule, restart the analysis server (or rerun `dart analyze`) so the plugin snapshot rebuilds.

## Lint baseline

The root `analysis_options.yaml` includes `package:arxdeus_lints/analysis_options/recommended.yaml`, adds `avoid_private_typedef_functions` and `unnecessary_await_in_return`, excludes generated `*.g.dart`, `*.freezed.dart`, `*.gr.dart`, `*.gen.dart`, and formats at `page_width: 80` with `trailing_commas: automate`.

## License

Every source file carries `SPDX-License-Identifier: AGPL-3.0-only`. The workspace is licensed under [AGPL-3.0](../LICENSE).

## Related

```cards
layers | Architecture | Pipelines and composition in depth. | architecture.md
shield | Security | What the kits store and verify. | security.md
play | How it works | The user-facing walkthrough. | how-it-works.md
```
