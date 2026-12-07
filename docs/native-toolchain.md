---
title: Native toolchain
description: How xcross picks clang, ld64.lld and Swift on Linux and Windows, and the xcrun and Apple tool shims that make iOS builds work without Xcode.
---

Xcode ships one coherent set of Apple tools. On Linux and Windows xcross assembles the same set from stock LLVM and the swift.org toolchain, checks that each tool can really target iOS, and hides the differences behind an `xcrun` shim.

```flow
eye | Find | `PATH`, `toolchains.llvm`, known dirs
zap | Probe | real iOS link and compile
check | Select | stock LLVM first
wrench | Shim | `xcrun`, `ld`, `strip`, `libtool`, ...
cpu | Build | Swift, clang, native assets
```

```matrix
Tool | Used for | Minimum | Comes from
`swift`, `swiftc` | Swift sources, SwiftPM | 6.4 on Linux / Windows | swift.org, swiftly, or Xcode on macOS
`clang`, `clang++` | C, C++, Objective-C | 20 (`xcross setup`), and what the SDK's libc++ needs | stock LLVM
`ld64.lld` | Mach-O linking | 19 recommended | stock LLVM lld
`llvm-ar`, `llvm-libtool-darwin` | static archives | | stock LLVM
`llvm-lipo`, `llvm-otool` / `llvm-objdump`, `llvm-install-name-tool`, `llvm-strip` | Mach-O inspection and edits | | stock LLVM
```

Install them with [`xcross setup`](setup.md), then check with `xcross flutter doctor` or `xcross compose doctor`.

## Where xcross looks

```steps
`toolchains.llvm` and `toolchains.swift` | | Directories from the [config](configuration.md). `xcross setup` fills them in for keg-only or off-`PATH` installs.
`PATH` | | Version-manager shims are skipped for `ld64.lld`: a real linker resolves to an lld flavor.
Known install directories | | Linux: every `/usr/lib/llvm-*/bin`, newest first. Windows: `LLVM\bin` under `ProgramFiles`, `ProgramW6432`, `ProgramFiles(x86)` and `LOCALAPPDATA\Programs`. macOS: none.
```

Child processes can be pinned through the config's `environment`: only `PATH`, `CC`, `CXX`, `SWIFT_EXEC`, `SWIFT_EXEC_MANIFEST`, `JAVA_HOME`, `FLUTTER_ROOT`, `KONAN_DATA_DIR`, `LIBRARY_PATH`, `C_INCLUDE_PATH` and `CPLUS_INCLUDE_PATH` are passed through.

## ld64.lld

Every candidate is tested before it is used. xcross links an empty arm64 iOS object into a dylib with `-platform_version`. A linker that answers `does not support linking for platform`, `unknown platform` or `missing or unsupported -arch`, or crashes, is skipped. Only positive evidence of failure counts, so an unfamiliar message never locks you out of your own toolchain.

```cards
check | Stock LLVM first | Linkers beside a `swift` binary go last. The Swift toolchain's own lld cannot link Mach-O for iOS on Windows.
alert | lld 18 and older | They miswire `_objc_msgSend$<selector>` stubs. xcross repairs the output and warns once. lld 19+ needs no repair.
wrench | arm64e.x1 | Xcode 27 `.tbd` stubs are rewritten at SDK install so released lld reads them.
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross flutter build ios</div>

```text
Using /usr/bin/ld64.lld: ld64.lld 18.1 miswires Objective-C selector stubs (`_objc_msgSend$<selector>`). xcross repairs the output it produces, so builds still run, but the repair is not needed at all on lld 19 or newer. Install lld 19+ — `xcross setup` does that where the distribution ships it.
```

</div>

<details>
<summary>Why lld 19 matters</summary>

Up to LLVM 18, `ObjCStubsSection::setUp` scaled every synthesized `__objc_selrefs` addend by the output alignment of `__objc_methname`. One input object with an alignment above 1 sends every stub's selector to the wrong string, a silent runtime failure in any Objective-C plugin. LLVM 19 rewrote the stubs. For older linkers xcross rewrites the selector references after linking, preserving the chained-fixup metadata dyld needs (dropping it crashed apps in `dyld4::PrebuiltObjC` before `main`).

</details>

## clang

The same rules apply: stock LLVM first, the Swift toolchain's sibling clang last (it is built for its host targets, and the Windows 6.3.3 one fast-fails on an Xcode 26 sysroot). Each candidate is probed with `-###` against the iPhoneOS sysroot. The driver resolves the toolchain, reads the SDK settings and computes the deployment target, then prints instead of running, so one process with no output files proves it works.

xcross also reads `_LIBCPP_VERSION` from the SDK's libc++ headers. libc++ supports the two clang releases before its own, so the libc++ 21 in Xcode 26 needs clang 19 or newer. An older clang is used last, with:

```text
clang 18 is older than the clang 19 the Darwin SDK libc++ headers require, so C++ sources will not compile. Install clang 19 or newer and put it on PATH, or set CC/CXX.
```

So clang 19 is the hard floor for parsing those headers. `xcross setup` and the installers ask for clang 20, the recommended version (the `apt.sh` minimum), which is why [Requirements](requirements.md) lists clang 20+.

Apple clang numbers its releases differently and always matches its own SDK, so it is never reported as too old.

## Swift

```cards
code | Selected `swift` | The `swift` on `PATH`, or `toolchains.swift`. `SWIFT_EXEC` / `SWIFT_EXEC_MANIFEST` in `environment` pin the compiler.
refresh | swiftly and other proxies | xcross asks the driver (`swift -print-target-info`) where the real toolchain is, so proxied `swift` works without reordering `PATH`.
layers | Sibling clang | The clang next to `swift` supplies the builtin headers the [Darwin SDK](darwin-sdk.md) is patched with.
shield | Stamped SDK | The SDK records the Swift it was installed with. Doctors warn when `swift` changes.
```

On Linux and Windows, `setup`, `sdk install` and the doctors require Swift 6.4 or newer. On macOS xcross uses the Swift paired with Xcode.

## The xcrun shim

Release archives ship `bin/xcrun` next to `bin/xcross`. Flutter's native-assets hooks (`native_toolchain_c`) and SwiftPM call `xcrun` as on a Mac, from a sanitized environment, and the shim answers them from the Darwin SDK and the resolved LLVM.

| Probe                                                  | Answer                                                                                                                                                                                                                      |
| ------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `xcrun --version`                                      | `xcrun version 72.`                                                                                                                                                                                                         |
| `xcrun --sdk iphoneos --show-sdk-path`                 | The installed iPhoneOS SDK. `iphonesimulator` likewise.                                                                                                                                                                     |
| `xcrun --sdk macosx --show-sdk-path`                   | An existing empty directory, so probes for SDKs the build does not use stay quiet.                                                                                                                                          |
| `xcrun --show-sdk-version`, `--show-sdk-platform-path` | From the installed SDK.                                                                                                                                                                                                     |
| `xcrun --find <tool>` / `xcrun <tool> …`               | `clang`, `clang++` → Darwin clang. `ld` → `ld64.lld`. `ar` → `llvm-ar` beside that clang. `lipo`, `install_name_tool`, `strip` → `llvm-*`. `otool` → `llvm-otool`, else `llvm-objdump`. Other names → `llvm-<name>` lookup. |

Arguments after the tool name belong to the tool, even when they look like xcrun options. The last `--sdk` wins, as with real xcrun. Without an SDK the shim answers `xcrun: no Darwin SDK installed` and asks you to run `xcross sdk install`.

> [!NOTE]
> On Windows, `PATH` lookup can spell `clang.exe` as `clang.EXE`. The shim returns the lowercase spelling because `native_toolchain_c` matches compilers case-sensitively.

## Apple tool shims

For native assets and SwiftPM builds xcross writes a small directory of Apple-named tools and puts it first on the child `PATH`. Each shim re-enters xcross, which forwards to the real tool recorded in a `<shim>.path` sidecar or in its `XCROSS_APPLE_TOOL_*` variable.

| Shim                     | Variable                                     | Forwards to                                                                         |
| ------------------------ | -------------------------------------------- | ----------------------------------------------------------------------------------- |
| `clang`, `clang++`, `cc` | `XCROSS_APPLE_TOOL_CLANG`, `_CLANGXX`, `_CC` | Darwin clang (`cc` is the host compiler for build tools)                            |
| `ld`                     | `XCROSS_APPLE_TOOL_LD`                       | `ld64.lld`                                                                          |
| `ar`, `libtool`          | `XCROSS_APPLE_TOOL_AR`, `_LIBTOOL`           | `llvm-ar`, `llvm-libtool-darwin`                                                    |
| `strip`                  | `XCROSS_APPLE_TOOL_STRIP`                    | `llvm-strip`. GNU strip on Linux cannot read Mach-O (`file format not recognized`). |
| `dsymutil`               | `XCROSS_APPLE_TOOL_DSYMUTIL`                 | `dsymutil`, or a silent no-op when the LLVM install has none                        |
| `plutil`                 |                                              | A built-in subset, e.g. setting `MinimumOSVersion` like `plutil -replace`           |

A missing mapping fails loudly with `error: missing trusted tool mapping <VARIABLE>` instead of falling back to whatever is on `PATH`.

<details>
<summary>Mach-O handling without Apple tools</summary>

- `libtool -static`, as Kotlin/Native calls it, is rewritten to an equivalent `llvm-ar` call when `llvm-libtool-darwin` is missing (the official LLVM Windows installer ships only `llvm-ar`).
- Universal (fat) binaries are read directly: the arm64 slice is located in the fat header without `lipo`.
- Swift back-deployment dylibs are thinned to the app's own slices before signing, because the xcross signer signs thin Mach-O only.
- Product dylibs are linked with `-headerpad_max_install_names` so their install names can be rewritten to framework paths afterwards, as Xcode does.

</details>

## PATH shadowing

Native-assets hooks and other child processes run `clang`, `clang++` and `ld64.lld` from `PATH`. If your config's `environment.PATH` lists a directory (such as a Swift toolchain's `bin`) ahead of the tools the doctor selected, those children silently pick a host-only toolchain. `xcross config validate` warns:

```text
environment.PATH entry <dir> puts <dir>/clang ahead of /usr/lib/llvm-20/bin/clang, the clang `xcross flutter doctor` selects for iOS. …
```

Remove the entry unless that tool can target iOS.

## Troubleshooting

<details>
<summary>"No 'ld64.lld' that can link for iOS"</summary>

Every linker found failed the iOS probe; the message lists each with its reason. Install stock LLVM lld 19 or newer with `xcross setup`, then put `ld64.lld` on `PATH` or add its directory to `toolchains.llvm`.

```yaml
toolchains:
  llvm: /usr/lib/llvm-20/bin
```

</details>

<details>
<summary>"Failed to find clang with xcrun"</summary>

The hook could not run the `xcrun` shim. Check that `xcrun` sits next to `xcross` (it is in every release archive), or set `tools.xcrun`. On older Linux and macOS releases, update with `xcross update`.

</details>

<details>
<summary>"xcrun not configured. Set tools.xcrun or configure an xcross launcher with a bundled xcrun sibling."</summary>

You run xcross from a source checkout or a custom wrapper. Point `tools.xcrun` at a built `xcrun`.

</details>

<details>
<summary>C++ fails on `__builtin_clzg` or other unknown builtins</summary>

Your clang is older than the SDK's libc++. Install clang 20 (`xcross setup` on Linux pulls it from apt.llvm.org when the distro is too old), or set `CC`/`CXX` in `environment`.

</details>

<details>
<summary>"Could not locate the selected Swift executable `swift` on PATH."</summary>

Install Swift, open a new shell, and check `swift --version`. With swiftly, make sure its `env.sh` is sourced in your shell profile.

</details>

## Related

```cards
archive | Darwin SDK | The sysroot all these tools target. | darwin-sdk.md
package | SwiftPM | Where the shims are used most. | swiftpm.md
wrench | Setup | Install LLVM and Swift. | setup.md
settings | Configuration | `toolchains`, `tools`, `environment`. | configuration.md
```
