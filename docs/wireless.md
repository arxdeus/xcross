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

## Recommended first pairing: USB

Works on every iOS 17+ version.

```steps
Connect over USB, unlock, tap **Trust**
Pair and open the tunnel | xcross tunnel --wifi | Wait for `Device ready — paired over USB, wireless RSD tunnel up`.
Unplug and run | xcross flutter run --wifi
```

## Pair without USB on iOS 27+

```steps
Run the tunnel | xcross tunnel --wifi | It prints a name like `xcross-my-host-a1b2`.
On the iPhone | | **Settings › Privacy and Security › Developer Mode › Paired Devices › Other Devices**
Tap the exact printed name | | If a saved pairing failed, a fresh suffixed name appears. Delete the stale one.
Enter the 6-digit code | | Shown in the terminal.
```

## Device selection

| Flag | Searches |
|---|---|
| none | USB first, falls back to Wi-Fi |
| `--wifi` | Wi-Fi only |
| `--usb` | USB only |
| `-u <UDID>` | one exact device |

## Network checklist

```cards
wifi | Same subnet | No guest isolation, NAT, or VPN in between.
eye | mDNS allowed | UDP 5353 must pass.
smartphone | Phone unlocked | Screen on during pairing.
shield | Elevated shell | `sudo` or Administrator for the tunnel.
```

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
<summary>USB connected but not detected (Linux / WSL)</summary>

```sh
sudo systemctl start usbmuxd
pymobiledevice3 usbmux list --usb
```

On WSL, check the phone is attached with usbipd and `USBMUXD_SOCKET_ADDRESS` is set.

</details>
