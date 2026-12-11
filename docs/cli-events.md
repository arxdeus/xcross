---
title: Machine-readable CLI events
description: Consume build, progress, artifact, doctor, and error events from xcross.
---

Set `XCROSS_EVENTS=ndjson` to have xcross write one versioned JSON object per line to stdout. The default human-readable output remains unchanged when the variable is unset.

```sh tab="POSIX"
XCROSS_EVENTS=ndjson xcross flutter build --ipa
```

```powershell tab="PowerShell"
$env:XCROSS_EVENTS = 'ndjson'; xcross flutter build --ipa
```

Every object has `v: 1` and a `type`. Current event types are:

| Type | Fields |
| --- | --- |
| `log` | `level`, `message`; direct output also includes `stream`, and step output can include `step` |
| `warning`, `error` | `code`, `message`, `hint`; `code` and `hint` can be null |
| `step` | `name`, `status` (`start`, `done`, or `failed`), optional `message` and `elapsedMs` |
| `progress` | `label`, `fraction` (null when total is unknown), `current`, `total` (can be null), `unit` |
| `artifact` | `kind` (`app`, `ipa`, or `framework`), `path` |
| `check` | `section`, `name`, `status`, `message`, `path` (can be null) from doctor checks |
| `done` | `exitCode` |

The stream is ASCII-only NDJSON, so each event is a single UTF-8 line even when its message contains non-ASCII text. Consumers should ignore event types they do not recognize and use the `v` field to select a protocol version.

Commands that own machine-readable stdout (`completion`, `flutter dap`, and `inspect ... --json`) and tool aliases (`ld`, `clang`, `plutil`, `xcross-swiftpm-manifest`) ignore `XCROSS_EVENTS=ndjson` so their stdout is not altered.
