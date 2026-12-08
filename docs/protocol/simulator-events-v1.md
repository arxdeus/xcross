---
title: Simulator events, protocol v1
description: NDJSON events and commands for xcross simulator runs.
---

`xcross flutter run --sim <profile>` opens the local simulator and forwards its
SimControl events. Set `XCROSS_EVENTS=ndjson` in the xcross process environment
to write one JSON object per line to stdout. Each object has `v: 1`, a `type`,
and the fields supplied by the simulator. In this mode xcross reserves stdout
for events and suppresses the usual banner and update hint. Without the
environment variable, xcross prints readable status lines instead.

The simulator can emit `sim_ready`, `sim_started`, `sim_first_frame`,
`sim_state`, `sim_screenshot`, `sim_exited`, `sim_error`, and `sim_ack` events.
The CLI may also emit `notice`, `log`, and `error` records. Consumers should
ignore unknown event types and fields so newer simulator builds can add data.

While a run is active, send one JSON command per line to xcross stdin. A command
has `v: 1`, an `id`, a `cmd`, and optional `args`. The CLI forwards it to the
simulator and returns an acknowledgement or error event carrying the same id.
Malformed commands receive an error and do not end the simulator run.

`xcross sim devices --json` is a separate one-shot query. It writes one
`sim_devices` object containing the device profiles reported by the simulator.
