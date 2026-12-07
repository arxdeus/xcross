---
title: Swift macros
description: Expand SwiftUI, #Preview and FoundationModels macros on Linux and Windows with the bundled Open Apple Macros server.
---

Apple's own macros (SwiftUI's, `#Preview`, FoundationModels') run as compiler plugins that ship only inside Xcode. xcross brings an open-source implementation, the **Open Apple Macros** server, so Swift code that uses them compiles on any host.

```flow
code | Your Swift | `@State`, `#Preview`, ...
cpu | swiftc | `-load-plugin-executable`
package | OpenAppleMacrosServer | Apple-only macro modules
check | Expanded source | compiled for iOS
```

```cards
zap | Prebuilt | Release archives ship the server in `lib/`. No swift-syntax build on first use.
layers | Any Swift | It speaks the versioned plugin protocol, so one build serves every host toolchain.
refresh | Source fallback | Without a bundled server, xcross builds the pinned revision once and caches it.
settings | Replaceable | `tools.OpenAppleMacrosServer` points at your own build.
```

## What it covers

The server implements these Apple-only modules, and xcross registers every module it serves:

| Module                   | Covers                                                                |
| ------------------------ | --------------------------------------------------------------------- |
| `SwiftUIMacros`          | SwiftUI's macros, including the `State` macros staged sources rely on |
| `PreviewsMacros`         | `#Preview`, including UIKit and widget previews                       |
| `FoundationModelsMacros` | The FoundationModels framework's macros                               |

The open-source macros that come with the Swift toolchain itself (`SwiftMacros`, `ObservationMacros`, `FoundationMacros`) keep coming from your toolchain. xcross puts the toolchain's plugin directory first, so those win, and the server answers only the Apple modules.

On macOS, every other Apple macro module the Darwin SDK ships (`SwiftDataMacros`, `AppIntentsMacros`, `TipKitMacros`, `FinanceMacros`, `MMIOMacros`) expands with Apple's own plugins from the SDK, hosted by your toolchain's `swift-plugin-server`. The SDK ships those plugins as macOS dylibs, so on Linux and Windows only the modules above are available.

## How it works

Every Swift compile xcross drives for iOS gets these extra arguments:

```text
-plugin-path <toolchain plugin directory>
-load-plugin-executable <server>#FoundationModelsMacros,PreviewsMacros,SwiftUIMacros
-external-plugin-path <SDK platform>/Developer/usr/lib/swift/host/plugins#<toolchain>/usr/bin/swift-plugin-server
```

The compiler takes each macro module from the first of these that provides it: the toolchain, then the server, then Apple's SDK plugins. The last pair is only added when the SDK has plugins this host can load and the toolchain has a `swift-plugin-server`. For SwiftPM builds the arguments are forwarded with `-Xswiftc`; the Compose SwiftUI Runner gets them directly. The compiler starts the server on demand and talks to it over Swift's versioned compiler plugin message protocol.

```flow vertical
settings | `tools.OpenAppleMacrosServer` | used when configured, and must exist
package | `<prefix>/lib/` beside `bin/xcross` | the server a release archive ships
refresh | Build from source | pinned revision, cached per toolchain
```

<details>
<summary>The source fallback build</summary>

`dart run`, `dart pub global activate` and other builds without a bundled server fetch the pinned revision of the OpenAppleMacros repository with a shallow `git fetch --depth 1`, build the `OpenAppleMacrosServer` product with `swift build --configuration release`, and publish it under:

```text
<cache>/xcross/open-apple-macros/<identity>/OpenAppleMacrosServer
```

The identity hashes the revision, the host Swift compiler version, the OS and the architecture, so a toolchain upgrade rebuilds once. The log says `Building OpenAppleMacrosServer from source (one time); release bundles ship it prebuilt.`

</details>

## The submodule

The server's source lives in the `third_party/OpenAppleMacros` git submodule (`branch = xcross` of the OpenAppleMacros fork). The release workflow builds the server from it with a pinned Swift toolchain and packs it into every archive: `lib/OpenAppleMacrosServer.exe` on Windows, with the Swift runtime DLLs it loads, and `lib/OpenAppleMacrosServer` on Linux and macOS. A test pins the submodule commit to the revision the source fallback fetches, so both paths always build the same code.

```sh
git submodule update --init third_party/OpenAppleMacros   # only for xcross contributors
```

## Using your own server

```yaml
tools:
  OpenAppleMacrosServer: /opt/macros/OpenAppleMacrosServer
```

A configured path that does not exist fails the build with `Configured OpenAppleMacrosServer does not exist: <path>`.

> [!NOTE]
> Macros only expand Swift you compile. In a Flutter app that is SwiftPM plugins and Swift packages. The project's own `AppDelegate.swift` is not compiled by xcross. In Compose, SwiftUI hosts and their packages use the same server.

## Troubleshooting

<details>
<summary>Swift reports an external macro implementation it cannot find</summary>

The compiler could not reach the server. Check that `lib/OpenAppleMacrosServer` (`.exe` on Windows) exists in the install prefix, beside the `bin/` folder that holds `xcross` (reinstall or `xcross update` if not), or that `tools.OpenAppleMacrosServer` points at a working build.

</details>

<details>
<summary>`@Model`, `@AppIntent` or `@Parameter` fails on Linux or Windows</summary>

SwiftData, AppIntents and TipKit macros only expand with Apple's own plugins, which run on macOS. The server does not implement them yet, so on Linux and Windows the compiler reports that it cannot find the macro implementation. Build that code on a macOS host.

</details>

<details>
<summary>The first build stops at "Building OpenAppleMacrosServer from source"</summary>

You run xcross without a bundled server. The one-time build needs network (git) and a few minutes for swift-syntax. Later builds reuse the cache. Install a release archive to skip it entirely.

</details>

## Related

```cards
package | SwiftPM | Where most macro expansion happens. | swiftpm.md
cpu | Native toolchain | The Swift toolchain the server plugs into. | native-toolchain.md
layers | Compose SwiftUI | SwiftUI hosts for Compose apps. | compose-swiftui.md
settings | Configuration | `tools` entries. | configuration.md
```
