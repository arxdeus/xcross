---
title: Devices
description: Find, select, install to and launch on a real iPhone from Windows, Linux or macOS, over USB or Wi-Fi.
---

xcross talks to iPhones through [pymobiledevice3](https://github.com/doronz88/pymobiledevice3), so the same `run`, `install` and `tunnel` commands work on every host. This page covers how a device is found, how you pick one, and what happens between "signed app" and "app running on the phone".

```flow
usb | Discover | usbmuxd + tunneld
smartphone | Select | `-u`, `-d`, picker
download | Install | `apps install`
play | Launch | CoreDevice, suspended
code | Attach | gdb-remote + VM Service
```

```cards
usb | USB | Works with no setup beyond **Trust**. Installs go straight through `usbmuxd`.
wifi | Wi-Fi | Pair once, then run cable-free. | wireless.md
shield | RSD tunnel | iOS 17+ needs it to launch and debug. | tunnel.md
code | Debugging | Breakpoints, DevTools and hot reload from your IDE. | debugging.md
```

## List connected devices

Run `xcross inspect devices` to list iPhones connected over USB and Wi-Fi
devices with an active RSD tunnel. Add `--json` for newline-delimited JSON.
Add `--watch` to keep the command running and print changes when devices
connect or disconnect; press Ctrl+C to stop it. USB changes are reported as
they happen; active Wi-Fi tunnels are refreshed every five seconds. Watch mode
also supports `--json`, writing one device snapshot per change.

## Before the first run

```steps
Install pymobiledevice3 | | `xcross setup` handles it on supported hosts. See [setup](setup.md).
Connect over USB, unlock, tap **Trust** | | The trust dialog creates the lockdown pairing every later step relies on.
Enable Developer Mode on the iPhone | | **Settings › Privacy & Security › Developer Mode**, then reboot when asked.
Open the tunnel | xcross tunnel | Needs `sudo` (Linux, macOS) or an Administrator PowerShell (Windows).
Run | xcross flutter run
```

> [!IMPORTANT]
> Debugger-attached launching (`flutter run`, `compose run`) needs **iOS 17 or later**. On older iOS the run stops before building with `[device.ios_unsupported] <name> runs iOS <N>; xcross needs iOS 17 or later to install and launch.` On iOS 15 and 16, [`xcross install`](cli.md#install) still signs, installs, and launches `.ipa`/`.app` bundles using a user-supplied Developer Disk Image (`--ddi`, `XCROSS_DDI_DIR`, or `<config>/xcross/DeviceSupport`), and [`xcross flutter install`](#install-without-launching) works without launching.

## Selecting a device

Every device command (`install`, `flutter run`, `flutter install`, `compose run`, and `build --sign`) shares the same selectors.

| Flag                           | Meaning                                                                              |
| ------------------------------ | ------------------------------------------------------------------------------------ |
| `-u, --udid <UDID>`            | Exact device UDID. Wins if both selectors are set. Dashes are optional.              |
| `-d, --device-id <id or name>` | Flutter-style: matches a UDID **or** the device name.                                |
| `--usb`                        | Search USB-attached devices only.                                                    |
| `--wifi`                       | Search Wi-Fi devices only.                                                           |
| `--device-connection <mode>`   | `attached`, `wireless` or `both` (default `both`). `--usb` and `--wifi` override it. |

```flow vertical
smartphone | Selector given | must match exactly one device, else `No connected device matching "<selector>"`
check | One device found | used directly
usb | USB and Wi-Fi found | in `both` mode USB-attached devices win
layers | Several left, TTY | numbered picker: `Multiple devices connected. Choose one:`
alert | Several left, no TTY | error lists candidates: pass `--udid`
```

```sh tab="Flutter"
xcross flutter run                  # USB first, Wi-Fi fallback
xcross flutter run --wifi           # Wi-Fi only
xcross flutter run -u 00008030-000664292232802E
xcross flutter run -d "iPhone Mind"
```

```sh tab="Compose"
xcross compose run
xcross compose run --wifi
xcross compose run -u 00008030-000664292232802E
```

```sh tab="Signed build"
# A signed build needs a device for the development profile.
# It does not have to be connected when you pass --udid.
xcross flutter build --release --sign -u 00008030-000664292232802E
```

> [!TIP]
> In CI or any piped shell there is no picker. Always pass `-u` when more than one phone may be attached.

### Where devices come from

xcross merges two sources and drops duplicates (UDIDs are compared without dashes, because Linux `usbmuxd` sometimes reports them bare).

```matrix
Source | Finds | Used for
`pymobiledevice3 usbmux list` | USB devices (and network ones `usbmuxd` knows on macOS/Windows) | `--usb`, default search
tunneld REST API `127.0.0.1:49151` | Devices with an active RSD tunnel | Wi-Fi on Linux and Windows
```

On Linux the open-source `usbmuxd` only knows USB devices, and is often not running with no phone plugged in. For Wi-Fi searches an unreachable `usbmuxd` is therefore not an error. Wireless phones show up only once tunneld has found them over mDNS (`_remotepairing._tcp`) and built a tunnel. When a Wi-Fi search finds nothing, xcross starts tunneld itself and keeps polling.

## Install without launching

`xcross flutter install` builds, signs and installs a persistent app, then exits. No debugger, no VM Service.

```sh
xcross flutter install                 # release AOT build (default)
xcross flutter install --profile
xcross flutter install --app build/MyApp.app   # sign + install an existing bundle
```

| Flag           |                                                                |
| -------------- | -------------------------------------------------------------- |
| `--release`    | Ahead-of-time compiled release app (default).                  |
| `--profile`    | Ahead-of-time compiled profile app.                            |
| `--debug`      | Debug (JIT) app. It cannot launch without a debugger attached. |
| `--app <path>` | Install an existing `.app` instead of building the project.    |

Over USB the install goes straight through `usbmuxd` and **does not need `xcross tunnel`**. For a Wi-Fi device on Linux or Windows, the install is routed through the RSD tunnel (`apps install --tunnel <UDID>`), since `usbmuxd` cannot reach it.

## What `run` does on the device

```flow vertical
download | Install | `pymobiledevice3 apps install`, stale instance terminated first
key | Resolve the bundle id | `XCR-<identity>.<id>` wins over a bare `<id>`
play | Launch suspended | `developer dvt launch --suspended --kill-existing`
code | Attach | gdb-remote client over `com.apple.internal.dt.remote.debugproxy`
zap | Publish VM Service | device port `12345` forwarded to `ws://127.0.0.1:<port>/ws`
eye | Stream logs | `syslog` over plain usbmux, always on
```

<details>
<summary>Why the app launches suspended</summary>

iOS 17 replaced the old debug launch path with **CoreDevice** over an encrypted RSD tunnel. xcross launches the app stopped, attaches a minimal gdb-remote client (the protocol `debugserver` speaks) and only then resumes it. Attaching before the first instruction means no early crash or stop packet is lost, and the session can supervise the process for its whole life.

Debug and profile builds start with `--vm-service-port=12345`, `--disable-service-auth-codes` and `--disable-service-origin-check` (Dart 3.14 rejects tunnel `Host` headers otherwise). Profile builds add `--enable-dart-profiling`. IDE sessions add `--start-paused` so breakpoints bind before `main()`. Release builds have no VM Service.

</details>

<details>
<summary>Which installed build gets launched</summary>

A device can hold several builds of one app. An `XCR-<identity>.<base>` entry always wins over a bare `<base>` one, because the bare id is typically your App Store or TestFlight build. Those are signed without `get-task-allow` and cannot be debugged. If several team-qualified builds match, xcross warns `several installed builds match ...` and uses the first. Delete the stale ones on the phone. See [bundle identity](bundle-identity.md).

</details>

<details>
<summary>Crash reasons from the device log</summary>

The device log streams for the whole session, verbose or not. A native abort (uncaught `NSException`, misconfigured Firebase, failed plugin assertion) prints its reason there and nowhere else. xcross keeps a bounded ring buffer and prints the reason line (`Terminating app due to uncaught exception`, `Fatal error`, `assertion failed`, `FATAL EXCEPTION`) with the crash, or the last lines when none matched.

The log uses `syslog` over plain usbmux, not the session tunnel. It needs neither a tunnel nor a mounted DDI and streams immediately. Add `-v` to see every line the app logs, prefixed with `[device]`.

</details>

## Developer Disk Image

The DDI provides the debug services (`debugproxy`, `dvt`). xcross mounts it for you in two ways.

```matrix
Route | Command | Reaches
USB | `sudo pymobiledevice3 mounter auto-mount` | USB-attached phones
Tunnel | `pymobiledevice3 mounter auto-mount --rsd <host> <port>` | Any phone with an RSD tunnel, Wi-Fi included. No root.
```

`xcross tunnel` mounts over USB. A run that finds `debugproxy` missing mounts over the tunnel it already holds and retries once.

## Transports

How `run` reaches the device is picked automatically. `XCROSS_TUNNEL_MODE` forces one.

| `XCROSS_TUNNEL_MODE`       | Behaviour                                                                                 |
| -------------------------- | ----------------------------------------------------------------------------------------- |
| `auto` (default)           | Kernel tunnel via tunneld. Falls back to the userspace tunnel if it is unusable.          |
| `kernel` (alias `tunneld`) | Kernel tunnel only. Fails instead of falling back.                                        |
| `userspace`                | Userspace tunnel over usbmux with loopback relays. Never touches tunneld or a TUN device. |

The [tunnel page](tunnel.md) explains both in depth.

## Simulators

Running and launching are device-only. Simulator support is a **build target**:

```sh tab="Flutter"
xcross flutter build --target-platform simulator
```

```sh tab="Compose"
xcross compose build --target-platform simulator
```

Flutter simulator builds use the `ios-arm64_x86_64-simulator` engine slice and land in `build/xcross-ios-simulator/`. They are debug (JIT) only, like Flutter's own simulator builds (see [Build modes and targets](flutter-build.md#build-modes-and-targets)), and carry no entitlements. Device builds support debug, profile and release. Compose simulator builds also land in `build/xcross-ios-simulator/` across macOS, Linux and Windows (build-only off macOS).

## The role of pymobiledevice3

xcross never reimplements the device protocols. It drives `pymobiledevice3` and adds discovery, retries, transport choice and readable errors.

```cards
usb | `usbmux list` | Device discovery over usbmuxd.
download | `apps install` / `apps list` | Install and bundle lookup.
archive | `mounter auto-mount` | Developer Disk Image.
shield | `lockdown start-tunnel`, `remote tunneld` | RSD tunnels. | tunnel.md
play | `developer dvt launch` | Suspended launch, pid lookup, kill.
wifi | `lockdown remotepairing`, `remote pair-host` | Wireless pairing. | wireless.md
```

xcross finds it as the `pymobiledevice3` CLI on `PATH` (also `~/.local/bin`), or as a Python 3 that can `import pymobiledevice3`. tunneld prefers a Python **3.13 or newer**, because iOS 18.2+ only speaks the TCP tunnel protocol that needs it.

## Troubleshooting

<details>
<summary>No devices connected</summary>

Unlock the phone and tap **Trust**. On Linux check `usbmuxd`:

```sh
sudo systemctl start usbmuxd
pymobiledevice3 usbmux list --usb
```

On WSL, attach the phone with usbipd and set `USBMUXD_SOCKET_ADDRESS`. The Apple Mobile Device Service on Windows with `USBMUXD_SOCKET_ADDRESS=127.0.0.1:27015` is often more reliable than usbipd.

</details>

<details>
<summary>Developer Disk Image not mounted</summary>

The device does not expose `debugproxy`. Run:

```sh
xcross tunnel
```

If you just mounted it by hand, restart `pymobiledevice3 remote tunneld` so the RSD service list refreshes.

</details>

<details>
<summary>The app crashes right after launch with SIGABRT</summary>

Read the reason line xcross prints with the crash. Rerun with `-v` to see the full device log.

</details>

<details>
<summary>Debugger attach failed</summary>

The debug proxy was reachable but the attach failed. Keep the phone unlocked, run `xcross tunnel` again, then retry.

</details>

## Related

```cards
shield | Tunnel | Mount the DDI and bring the RSD tunnel up. | tunnel.md
wifi | Run over Wi-Fi | Pair once, drop the cable. | wireless.md
code | Debugging | DAP, VM Service, logs. | debugging.md
key | Bundle identity | Which App ID the phone gets. | bundle-identity.md
```
