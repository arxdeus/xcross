---
title: Run over Wi-Fi
description: Pair an iPhone once, then run Flutter or Compose Multiplatform apps without a USB cable.
---

Pair once, then drop the cable.

```sh
xcross tunnel --wifi
```

`--wifi` picks the best path automatically:

```flow vertical
usb | USB attached | pairs through the cable, then unplug
refresh | Saved pairing | reconnects the known device
wifi | Nothing saved | advertises a pair-host (iOS 27+)
```

Then run over Wi-Fi:

```sh tab="Flutter"
xcross flutter run --wifi
```

```sh tab="Compose"
xcross compose run --wifi
```

```cards
check | Any iOS 17+ | USB-bootstrapped pairing works on every supported version.
wifi | Cable-free on iOS 27+ | Device-initiated pairing with a 6-digit code.
refresh | Survives restarts | Saved pairing records reconnect on the next run.
layers | Any host | Windows, Linux, WSL and macOS go through the same tunneld path.
```

## Recommended first pairing: USB

Works on every iOS 17+ version.

```steps
Connect over USB, unlock, tap **Trust**
Pair and open the tunnel | xcross tunnel --wifi | Wait for `Device ready — paired over USB, wireless RSD tunnel up`.
Unplug and run | xcross flutter run --wifi
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross tunnel --wifi</div>

```text
  Wireless  iPhone Mind found on USB — pairing wireless services over lockdown
✓ Pairing wireless services over USB
✓ Enabling Wi-Fi connections
✓ Device ready — paired over USB, wireless RSD tunnel up
  Next  unplug USB, then xcross flutter run --wifi
```

</div>

Under the hood this runs two commands over the trusted USB connection:

```sh
pymobiledevice3 lockdown remotepairing --pair --udid <UDID>
pymobiledevice3 lockdown wifi-connections on --udid <UDID>
```

The first writes a separate RemotePairing record that tunneld uses, with no PIN. The second keeps the phone discoverable after you unplug it. xcross deliberately does not run classic `lockdown pair`: some Linux usbmuxd versions reject rewriting an existing pair record with `BadDevError`.

## Pair without USB on iOS 27+

```steps
Run the tunnel | xcross tunnel --wifi | It prints a name like `xcross-my-host-a1b2`.
On the iPhone | | **Settings › Developer › Paired Macs › Other Devices**
Tap the exact printed name | | If a saved pairing failed, a fresh suffixed name appears. Delete the stale one.
Enter the 6-digit code | | Shown in the terminal.
```

<div class="doc-screen">
  <div class="doc-screen-bar"><span class="dot"></span><span class="dot"></span><span class="dot"></span> xcross tunnel --wifi</div>

```text
  Wireless  to pair, on the iPhone (iOS 27+): Settings > Developer > Paired Macs > "Other Devices" > "xcross-my-host-a1b2"

  Enter this code on the iPhone: 482913

ℹ the iPhone connected — pairing…
✓ Paired with iPhone Mind
✓ Device ready — DDI mounted, wireless RSD tunnel up
  Next  xcross flutter run --wifi
```

</div>

> [!NOTE]
> This is the path xcross prints in its hints. The README names it **Settings › Privacy and Security › Developer Mode › Paired Devices › Other Devices**. If your iOS build labels it differently, look for the **Other Devices** list.

<details>
<summary>Why the name gets a random suffix</summary>

The advertised name is your host name with an `xcross-` prefix. A fresh advertisement uses new keys, so to the phone it is a different host. If it reused the old name, it would sit next to the stale entry in the phone's list, and tapping the stale entry does nothing at all. The suffix makes the new entry unmistakable.

If you tap an old entry anyway, xcross catches the failed resume and tells you to delete it under Paired Macs and tap the new one.

</details>

## How `--wifi` decides

```flow vertical
usb | USB phone present? | bootstrap RemotePairing over lockdown, open the tunnel
archive | Saved `remote_<UDID>.plist`? | `no USB device — reconnecting to N saved wireless devices`
alert | None reconnects | `saved wireless devices did not reconnect — starting fresh pairing`
wifi | Nothing saved | `remote pair-host` right away
check | Tunnel up | mount the Developer Disk Image over RSD
```

`xcross flutter run --wifi` bootstraps too. With the phone on USB it switches on Wi-Fi connections and lets tunneld pair through the cable. With no USB and no record, it starts device-initiated pairing in the terminal. When nothing is found it assumes the phone dropped the pairing and offers a fresh one. Records live in pymobiledevice3's home folder, see [pairing records](tunnel.md#pairing-records).

## Device selection

| Flag        | Searches                       |
| ----------- | ------------------------------ |
| none        | USB first, falls back to Wi-Fi |
| `--wifi`    | Wi-Fi only                     |
| `--usb`     | USB only                       |
| `-u <UDID>` | one exact device               |

`--device-connection attached|wireless|both` is the long form. Full rules on [Devices](devices.md#selecting-a-device).

## Network checklist

```cards
wifi | Same subnet | No guest isolation, NAT, or VPN in between.
eye | mDNS allowed | UDP 5353 must pass.
smartphone | Phone unlocked | Screen on during pairing.
shield | Elevated shell | `sudo` or Administrator for the tunnel.
```

> [!WARNING]
> mDNS does not cross NAT. A VM or WSL needs **bridged** networking to see wireless phones.

> [!IMPORTANT]
> Wi-Fi tunnels on iOS 18.2+ need tunneld on **Python 3.13+**. xcross warns `no python >= 3.13 with pymobiledevice3 found` when it cannot find one. USB is unaffected.

## Limits

```matrix
 | USB | Wi-Fi
Install without `xcross tunnel` | yes | no: needs the RSD tunnel
Userspace tunnel fallback | yes | no
Hot reload, breakpoints (debug builds) | yes | yes
Profile and release (AOT) runs | yes | yes
```

Hot reload and breakpoints need a debug (JIT) build, on either transport. Profile and release builds are AOT-compiled and run the same over USB or Wi-Fi. See [Build modes](flutter-build.md#build-modes-and-targets).

A phone in Wi-Fi power save can stall the RemoteXPC handshake. If hot reload reports `lost the connection to the app on the device`, unlock the phone and run again.

## Troubleshooting

Start with `xcross tunnel --wifi -v`.

<details>
<summary>Saved device does not reconnect</summary>

Wait for the retry to finish. xcross then advertises a fresh name. On iOS 27+ tap it, on older iOS reconnect USB and rerun.

</details>

<details>
<summary>Host shows on the iPhone, but no code appears</summary>

You tapped an older entry. Tap the exact name printed by the current run, and check UDP 5353 is open.

</details>

<details>
<summary>No wireless device connected</summary>

With saved records: unlock the iPhone, keep its screen on, and check it is on the same network. To refresh the pairing, connect it over USB and rerun `xcross tunnel --wifi`.

Without records on iOS 17 to 26: device-initiated pairing needs iOS 27+. Connect USB once and rerun.

</details>

<details>
<summary>An iPhone is advertising, but this host is not paired with it</summary>

The phone is visible but has no pairing with you. Plug it in over USB and rerun with `--wifi`, or pair by hand:

```sh
pymobiledevice3 remote pair
```

</details>

<details>
<summary>this pymobiledevice3 has no `remote pair-host` command</summary>

Update pymobiledevice3, or pair over USB instead.

</details>

<details>
<summary>USB connected but not detected (Linux / WSL)</summary>

```sh
sudo systemctl start usbmuxd
pymobiledevice3 usbmux list --usb
```

On WSL, check the phone is attached with usbipd and `USBMUXD_SOCKET_ADDRESS` is set.

</details>

## Related

```cards
shield | Tunnel | Elevation, logs, host specifics. | tunnel.md
smartphone | Devices | Selection, install and launch. | devices.md
code | Debugging | Breakpoints over Wi-Fi. | debugging.md
```
