# hc_client

[![GitHub](https://img.shields.io/badge/GitHub-marcelomendoncasoares-181717.svg?style=flat&logo=github)](https://github.com/marcelomendoncasoares)
[![Pub Package](https://img.shields.io/pub/v/hc_client.svg)](https://pub.dev/packages/hc_client)
[![Dart SDK Version](https://badgen.net/pub/sdk-version/hc_client)](https://pub.dev/packages/hc_client)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](https://github.com/ruddr-sh/hc_client/blob/main/LICENSE)
[![CI](https://github.com/ruddr-sh/hc_client/actions/workflows/ci.yaml/badge.svg?branch=main)](https://github.com/ruddr-sh/hc_client/actions/workflows/ci.yaml)

An unofficial Dart client for [herdr-core](https://herdr.dev/core) (`hc`),
[herdr](https://herdr.dev)'s terminal runtime that keeps coding agents and
other programs running, and reports what they're doing. It isn't made by
herdr's maintainers.

It came out of Ruddr's server, which runs every one of its agents through it,
and it depends only on the Dart SDK.

## What it gives you

- **`HcGateway`**, a connection that lasts. It reconnects with backoff, takes
  a connection for dead when hc's 15-second heartbeat stops, and keeps a
  mirror of the terminals you follow. After every event, reconnect, `missed`
  snapshot and core restart, the mirror equals hc's, and each change arrives
  as an `HcChange`: `HcResync`, `HcAdded`, `HcChanged` or `HcRemoved`.
- **Typed calls** on terminals: `run`, `get`, `list`, `send`, `keys`,
  `interrupt`, `kill`, `rm`, `label` and `read`. `call` reaches any other
  method of hc's API (`hc schema` prints it).
- **`attach`**, a viewer that only watches: a terminal's screen as it is,
  then its live output, colours included, for a terminal emulator to draw.
  It never types or resizes, whatever the terminal's other viewers do.
  Attached with a `size`, a viewer sizes the terminal instead, types into it
  as a person would, and takes no output.
- **`typist`**, a paste and its Enter apart. `send` presses Enter 200 ms after
  its paste whatever happened meanwhile, even on a dialog that opened. With a
  typist you look at the terminal in between, then press it or don't.
- **`watchOutput`**, when a terminal starts printing and when it stops, for
  the terminals you name: `HcPrinting`, then `HcQuiet` with when it last
  printed. hc reports nothing of a terminal's output itself, so the watch
  asks it with `terminal.wait`.
- **`acrossRestart`**, a restart of the core that no call fails for. It runs
  what restarts it, such as `hc update`, and the calls that find no core
  meanwhile wait for the next one.
- **`HcConnection`**, one framed connection to a core: JSON-RPC requests, and
  the event subscription on its own channel, with credit.
- **Typed errors.** `HcException` carries hc's stable `kind`, such as
  `not_found` or `blocked`, for a call hc refused. `HcUnavailableException`
  is for one whose outcome is unknown, or that never left the client, and
  says which. `HcProtocolException` means the core speaks another protocol.
- **Fakes for tests**, in `package:hc_client/testing.dart`: `FakeHcCore`, a
  core in the test's own process that answers at exact points, and
  `ScratchCore`, a real core of the test's own that never reaches yours.

## Install

```sh
dart pub add hc_client
```

## Use

```dart
import 'dart:io';

import 'package:hc_client/hc_client.dart';

Future<void> main() async {
  final gateway = HcGateway(
    // Where hc itself finds its core: HC_SOCKET, else under
    // $XDG_RUNTIME_DIR, else under its state folder, as on macOS.
    socketPath: hcSocketPath(Platform.environment),
    // Follow only the terminals that carry these labels; leave it out to
    // follow them all.
    filter: {'app': 'demo'},
  );
  gateway.changes.listen((change) {
    if (change case HcChanged(:final terminal, type: 'status')) {
      print('${terminal.address}: ${terminal.status?.state}');
    }
  });
  gateway.start();
  await gateway.firstTry;

  final agent = await gateway.run(
    argv: ['claude'],
    cwd: '/path/to/project',
    labels: {'app': 'demo'},
  );
  await gateway.send(agent.address, 'Explain this repository.');
}
```

To watch a terminal, as a terminal emulator would draw it:

```dart
final viewer = await gateway.attach(agent.address);
await for (final event in viewer.events) {
  switch (event) {
    case HcResize(:final cols, :final rows):
      print('the terminal is $cols × $rows');
    case HcOutput(:final bytes):
      stdout.add(bytes); // the screen first, then what it prints
    case HcEnd(:final reason):
      print('it ended: $reason');
  }
}
```

The viewer ends after `HcEnd`, on `viewer.close()` or a cancelled listener,
and with `HcUnavailableException` when the connection goes: attach again once
the gateway is back. Typing stays on `send` and `keys`.

To size a terminal and type into it, as the window that shows it would:

```dart
final sizer = await gateway.attach(
  agent.address,
  size: (cols: 120, rows: 40),
);
sizer.resize(100, 30); // as the window narrows
sizer.input(utf8.encode('?')); // as you type
await sizer.close(); // the size goes back
```

The terminal takes the size of the sizing viewer that attached or resized
last. As that one closes, it takes the last size of the one before, and with
none left, hc's headless size, 200 × 120 unless set. Watching viewers get
each new size as `HcResize`, then a fresh paint. A sizing viewer takes no
output: the client credits what hc sends it and drops it, so hc holds no
backlog for it, and its `events` bring only the program's end.

A sizing viewer also types: `input` sends bytes as a terminal emulator
would, each key in the program's modes and a paste bracketed when it asked.
hc takes them as a person typing. The viewer becomes the one whose size
counts, as after `resize`, and `send` and `keys` into the terminal wait until
the typing pauses, 3 s by default. So send named keys as bytes too: a key
sent with `keys` lands after what was typed after it.

To type a message and look again before its Enter, so that it never answers a
permission the agent asked for meanwhile:

```dart
final typist = await gateway.typist(agent.address);
typist.paste('Explain this repository.');
await Future<void>.delayed(const Duration(milliseconds: 200));
final now = await gateway.get(agent.address);
if (now.status?.state != 'blocked') typist.enter();
final took = await typist.close(); // whether hc took all of it
```

hc takes a typist's words as what a terminal answers by itself, not as a
person's keys. They change no size, and no `send` or `keys` waits for them.
But a typist does less than `send`: it doesn't wait for someone's unfinished
draft, refuse a blocked program or wrap another terminal's message, and what
another client sends between its paste and its Enter joins its words.

To know when a terminal prints, as a list of terminals marks one that printed
while you looked away:

```dart
final watch = gateway.watchOutput(shell.address);
watch.changes.listen((change) {
  switch (change) {
    case HcPrinting(:final atMs):
      print('it started printing at $atMs');
    case HcQuiet(:final lastOutputMs):
      print('it stopped; it last printed at $lastOutputMs');
  }
});
```

What the watch costs and misses:
- **Cost.** A quiet terminal costs one call that hc holds for up to 3 minutes,
  then another. A printing one costs a short call every 5 s, however much it
  prints. Only the terminals you name are watched, and a watch never types
  into its terminal or marks anything seen.
- **`HcQuiet` comes late.** It arrives 5 to 10 s after the last print, and
  the time it gives can be up to 5 s early. Set `quiet` to change the 5 s.
- **Blocked or error.** A program that reports either through OSC 7501
  counts as quiet until it prints again.
- **Gaps.** What a terminal prints while the gateway is disconnected, or
  printed before the watch started, isn't seen.

The watch asks again after a reconnect, and ends when its terminal finishes,
on `cancel()`, or when the gateway stops.

`example/hc_client_example.dart` follows a core's terminals and prints each
status as it changes: `dart run example/hc_client_example.dart app=demo`.

## Configure

| Setting | Default | What it does |
| --- | --- | --- |
| `socketPath` | required | The core's socket; `hcSocketPath` finds it as `hc` does |
| `filter` | `{}`, every terminal | The labels a terminal must carry to be followed |
| `requiredFeatures` | `framed`, `events` | The features a core must offer at each connect |
| `heartbeatTimeout` | 45 s | How long a quiet event channel lasts before the gateway reconnects |
| `minBackoff`, `maxBackoff` | 250 ms, 15 s | The first and longest wait between connection attempts |
| `connectTimeout` | 10 s | How long to wait for the socket and the handshake |
| `log` | none | Where connection news goes |

Each call also takes its own `timeout`. By default `run` waits 60 s, `send`
`HcGateway.sendTimeout`, 75 s, and the others `HcGateway.defaultTimeout`,
30 s. From hc 0.1.20, a send to a terminal holding someone's draft can take
hc up to 65.2 s to answer: `sendTimeout` says why.

## Compatibility

Tested against hc 0.1.18 and 0.1.23, protocol generation 1. At each
connect, the client checks the core's `hello`: its generation, framed mode
and the features you require. hc's API only grows, so an event type or
notification the client doesn't know is let through unchanged, never
treated as an error. The client never starts a core: it connects to one
that's already running.

## Test

```sh
dart test          # the gateway and the mirror against FakeHcCore
dart test -P hc    # also against a real core of the test's own
```

`-P hc` needs `hc` on PATH, or `HC_BIN` naming one. Its `ScratchCore` runs
with its own `HC_SESSION` and XDG folders and a clean environment, so it never
reaches the core you work in.

## License

Apache-2.0, as [hc's own](https://github.com/herdrdev/herdr-core). See
[LICENSE](LICENSE) and [NOTICE](NOTICE).
