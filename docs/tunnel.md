---
title: Tunnel
description: Bring up the iOS 17+ RSD tunnel and Developer Disk Image with one command, on Windows, Linux, WSL or macOS.
---

iOS 17 moved debug launching behind **CoreDevice**, which only answers over an encrypted RSD (Remote Service Discovery) tunnel. `xcross tunnel` mounts the Developer Disk Image and brings that tunnel up, then leaves it running for every later `run`.

```sh tab="USB"
xcross tunnel
```

```sh tab="Wi-Fi"
xcross tunnel --wifi
```

```flow
shield | Elevate | sudo / Administrator
refresh | tunneld | REST on `127.0.0.1:49151`
archive | Mount DDI | `mounter auto-mount`
zap | Lockdown tunnel | `lockdown start-tunnel`
check | Device ready | DDI mounted, RSD tunnel up
```

## When to run it

```cards
usb | Once per reconnect | After plugging the phone in, rebooting it, or rebooting the host.
refresh | Idempotent | Every step checks first and reuses what is already running.
play | Optional for run | `run` repairs a missing tunnel itself, but `xcross tunnel` avoids the wait and sudo prompt mid-build.
download | Not for USB install | `xcross flutter install` (next release, after 2.1.3) over USB uses usbmuxd and skips the tunnel.
```

## Usage

```sh tab="Linux / macOS"
xcross tunnel          # asks for your sudo password once
xcross flutter run
```

```powershell tab="Windows"
# In PowerShell opened with "Run as administrator"
xcross tunnel
xcross flutter run
```

```sh tab="Wi-Fi"
xcross tunnel --wifi
# unplug, then
xcross flutter run --wifi
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross tunnel</div>

```text
Confirming sudo access - you may be asked for your password once
✓ Starting RSD tunnel daemon
✓ Mounting Developer Disk Image
✓ Starting lockdown RSD tunnel
✓ Device ready — DDI mounted, RSD tunnel up
  Next  xcross flutter run -u <UDID>
```

</div>

## Flags

| Flag            |                                                                                                                                         |
| --------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `--wifi`        | Set up a wireless device: bootstrap pairing over USB when attached, otherwise reconnect a saved device or advertise pairing on iOS 27+. |
| `-v, --verbose` | Global. Traces every `pymobiledevice3` command and the pairing protocol lines.                                                          |

## How it works

`xcross tunnel` automates three `pymobiledevice3` commands and keeps them alive in the background.

```steps
Check pymobiledevice3 | | Fails with `pymobiledevice3 is required but was not found.` otherwise.
Elevate | | POSIX runs `sudo -v` once. Windows checks for an Administrator token.
Start tunneld | pymobiledevice3 remote tunneld --protocol tcp | Skipped if its REST API already answers.
Mount the Developer Disk Image | sudo pymobiledevice3 mounter auto-mount
Start the lockdown tunnel | sudo pymobiledevice3 lockdown start-tunnel | Skipped when tunneld already has a tunnel or one is already running.
```

The processes outlive the command. Their output goes to log files in the system temp directory:

| File                      | Process                                 |
| ------------------------- | --------------------------------------- |
| `xcross-tunneld.log`      | `pymobiledevice3 remote tunneld`        |
| `xcross-start-tunnel.log` | `pymobiledevice3 lockdown start-tunnel` |

<details>
<summary>Why both tunneld and a lockdown tunnel</summary>

**tunneld** is the discovery service. It exposes the active tunnels on `http://127.0.0.1:49151/` and creates new ones on demand (`GET /start-tunnel?udid=`, the iOS 17.4+ lockdown path). It is also the only component that finds Wi-Fi phones on Linux and Windows, by browsing `_remotepairing._tcp` over mDNS.

tunneld can only build a tunnel once the DDI is mounted and a lockdown tunnel exists. That is the part `xcross tunnel` adds. xcross starts the lockdown tunnel only when tunneld does not already list one: on Windows a second `lockdown start-tunnel` creates another WinTun adapter for the same device and breaks IPv6 RSD connectivity (`WinError 10013`).

The lockdown tunnel counts as ready when it prints `tunnel created`, `RSD Address` or `RSD Port`. It gets 60 seconds.

</details>

<details>
<summary>Why Python 3.13 matters</summary>

iOS 18.2 removed the QUIC tunnel protocol. The TCP protocol tunneld uses needs Python 3.13's native TLS-PSK. xcross searches for a `python3.14`, `python3.13`, `python3`, `python` or `py` that is 3.13+ and can import pymobiledevice3, including the interpreter behind a pipx or venv `pymobiledevice3` CLI. Without one it warns:

```text
no python >= 3.13 with pymobiledevice3 found — wireless (Wi-Fi) tunnels will likely fail on iOS 18.2+ ...
```

USB devices are unaffected.

</details>

## Kernel vs userspace tunnel

`run` reaches the device in one of two ways.

```matrix
 | Kernel tunnel | Userspace tunnel
Built by | tunneld + `lockdown start-tunnel` | `pymobiledevice3 --userspace`, per session
Needs elevation | yes | no
Network device | TUN / WinTun interface | loopback relays over usbmux
Wi-Fi | yes | no: usbmux only
Setup cost | once, shared by every run | a full RemoteXPC handshake per relay
```

In the default `auto` mode a run uses the kernel tunnel and falls back to userspace with a warning:

```text
no Administrator rights for the kernel RSD tunnel — continuing over the userspace tunnel (usbmux + loopback).
For the kernel tunnel, run `xcross tunnel` once from an elevated terminal.
```

Force a mode with `XCROSS_TUNNEL_MODE=auto|kernel|userspace` (`tunneld` is an alias for `kernel`).

## Self-repair during run

You can forget `xcross tunnel`. When tunneld has no tunnel for the device, a run prints `tunneld has no RSD tunnel for this device — mounting the Developer Disk Image and starting one (what xcross tunnel does)` and runs the same idempotent steps. If `debugproxy` is still missing, it mounts the DDI through the tunnel itself (`mounter auto-mount --rsd <host> <port>`, no root) and retries once.

## Wi-Fi mode

`--wifi` adds pairing in front of the same tunnel. Full walkthrough on [Run over Wi-Fi](wireless.md).

```flow vertical
usb | USB phone attached | `lockdown remotepairing --pair` + `lockdown wifi-connections on`
refresh | Saved pairing records | reconnect the saved devices first
wifi | Nothing reconnects | advertise a fresh `remote pair-host` (iOS 27+)
archive | Tunnel up | mount the DDI over the RSD tunnel
```

### Pairing records

Wireless pairing lives apart from the USB trust record, as `remote_<UDID>.plist` in pymobiledevice3's home folder.

| Host           | Location                                                                                                            |
| -------------- | ------------------------------------------------------------------------------------------------------------------- |
| Windows, macOS | `~/.pymobiledevice3`                                                                                                |
| Linux          | `~/.pymobiledevice3` if it exists, else `$XDG_DATA_HOME/pymobiledevice3` (default `~/.local/share/pymobiledevice3`) |

Delete a record to make xcross forget a phone. Remove the matching `xcross-...` entry on the phone too.

## Host specifics

```cards
shield | Windows | Run from an Administrator PowerShell. WinTun provides the kernel tunnel.
lock | Linux | `sudo` once per run. `usbmuxd` must be running for USB.
layers | WSL | USB over usbipd, or the Windows Apple Mobile Device Service through `USBMUXD_SOCKET_ADDRESS`.
smartphone | macOS | `sudo` once. usbmuxd ships with the OS.
```

<details>
<summary>Windows: Administrator rights</summary>

Without them `xcross tunnel` stops with:

```text
xcross needs Administrator rights to create the Windows RSD tunnel.
Open PowerShell with "Run as administrator", then run:
    xcross tunnel
```

Elevated commands are printed without `sudo`, for example `pymobiledevice3 lockdown start-tunnel`. IDE sessions without rights fall back to the userspace tunnel.

</details>

<details>
<summary>Linux: usbmuxd and sudo</summary>

xcross runs elevated steps as `sudo -n env USBMUXD_SOCKET_ADDRESS=<addr> pymobiledevice3 ...` so root talks to the same usbmuxd. It uses `USBMUXD_SOCKET_ADDRESS` when set, else `/var/run/usbmuxd`.

If usbmuxd is not reachable:

```sh
sudo systemctl start usbmuxd
```

</details>

<details>
<summary>WSL: getting the phone into Linux</summary>

usbipd often fails at the tunnel step. The more reliable route is the Apple Mobile Device Service on Windows plus:

```sh
export USBMUXD_SOCKET_ADDRESS=127.0.0.1:27015
```

Wi-Fi needs mDNS (UDP 5353), which does not cross NAT, so WSL needs bridged networking for wireless devices.

</details>

## Troubleshooting

Add `-v` and read the two log files above first.

<details>
<summary>Cannot reach the tunneld REST API on 127.0.0.1:49151</summary>

tunneld is not running. Run `xcross tunnel`, or start it in another terminal and leave it:

```sh
sudo pymobiledevice3 remote tunneld -p tcp
```

</details>

<details>
<summary>tunneld did not come up</summary>

Start it manually with the command above and check `xcross-tunneld.log`. A `QuicProtocolNotSupportedError` there means tunneld runs on Python below 3.13. Install pymobiledevice3 on Python 3.13+.

</details>

<details>
<summary>lockdown start-tunnel did not report a tunnel within 60s</summary>

Keep the phone unlocked and trusted, then retry:

```sh
sudo pymobiledevice3 lockdown start-tunnel
```

</details>

<details>
<summary>Device is not connected</summary>

usbmuxd lost the phone. Unplug and replug the cable (or unlock and re-trust the phone), then rerun `xcross tunnel`.

</details>

<details>
<summary>sudo authentication failed</summary>

xcross could not confirm sudo. Run the printed steps yourself in an interactive shell:

```sh
sudo pymobiledevice3 mounter auto-mount
sudo pymobiledevice3 lockdown start-tunnel
```

</details>

## Related

```cards
wifi | Run over Wi-Fi | Pairing without the cable. | wireless.md
smartphone | Devices | Discovery, selection, install, launch. | devices.md
code | Debugging | What runs over the tunnel. | debugging.md
wrench | Troubleshooting | Everything else. | troubleshooting.md
```
