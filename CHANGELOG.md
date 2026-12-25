# Changelog

## 0.8.1

- `HcTerminal.lost` is true for a program that hc's own stop ended, as
  `hc server stop` does (`server_stop`). It read as the program's own end, so
  an app that brings back what a restart of hc ended left those down.

## 0.8.0

- Breaking: a call hc answers with an error that says it may have done it
  throws `HcUnavailableException` with `sent` true, no longer an
  `HcException`. A program that took it as a refusal typed the same words
  twice. hc says so when:
  - it acted, then couldn't save its terminals within 10 s, as on a slow
    disk, or at all, as on a full one;
  - another machine, where the terminal is, doesn't answer in time, or its
    line drops during the call;
  - the core stops during a `machine.exec`.
- `list`, `get`, `read` and `terminal.wait` only look, so theirs stays an
  `HcException`.

## 0.7.0

- `HcGateway.typist` and `HcConnection.typist` give an `HcTypist`, which
  types into a terminal with the words and their Enter apart: `paste`, then
  `enter` or nothing, then `close`. `terminal.send` presses its Enter 200 ms
  after its paste whatever happened meanwhile, so a dialog that opens in
  between takes that Enter as its answer. With a typist, a program looks at
  the terminal in between and decides. hc takes its words as what a terminal
  answers by itself (AUTOMATIC_INPUT, hc 0.1.18 on), so they leave the
  terminal's size alone, and no `send` or `keys` waits for them as for a
  person's typing.
- `HcGateway.send` takes `onlyIf`, hc's own `if`: `idle` or `working`. Any
  other status is refused with `status_mismatch`, nothing typed. Before a
  typist, `onlyIf: 'idle'` sends as usual to a program at rest, and for one at
  work waits for someone's unfinished draft and refuses.
- For tests of a typist, `FakeHcClient.typed` holds the AUTOMATIC_INPUT
  frames a client sent, as `inputs` holds a sizing viewer's.
  `FakeHcCore.onTyped` runs as each comes and can hold the CLOSE that
  follows, and a call can answer with a `FakeHcReply`, its result and the
  frames after it, such as the paint of the channel it opens.

## 0.6.1

- The repository moved to `ruddr-sh/hc_client`, and the package's links
  point there. The code is unchanged.

## 0.6.0

- `HcGateway.acrossRestart` runs a restart of the core, such as `hc update`,
  and holds the calls that find no core meanwhile. A call made while
  disconnected, or refused because the core is stopping, waits for the next
  connection and goes to the core that answers there, instead of throwing
  `HcUnavailableException` at once. The calls are held until the restart
  ends and the gateway is connected, 30 s after it by default. A call whose
  connection went before its answer still throws, `sent` true, as hc may
  have done it. `HcGateway.restarting` says whether calls are held. Outside
  a restart, nothing changes.

## 0.5.4

- `HcGateway.send` waits 75 s by default, `HcGateway.sendTimeout`, up from
  60 s. From hc 0.1.20, a send to a terminal where someone left a draft
  waits until 60 s after their last key, then pastes, waits 0.2 s before
  Enter and watches up to 5 s for the program to start, so hc can take
  65.2 s to answer. The call used to time out first while hc still typed
  the text in.

## 0.5.3

- `FakeHcCore.start` puts its socket in a short folder of its own, in
  `/dev/shm` or else `/tmp`, when a socket in the temporary folder would
  take more than the system's limit for a Unix socket's path, 107 bytes on
  Linux and 103 on macOS, as `ScratchCore` does. A run with a long
  `TMPDIR` used to fail at `start`. `stop` removes the folder.

## 0.5.2

- `FakeHcCore` sends hc's `heartbeat {seq}` on each subscriber's event
  channel, every 15 s from its subscribe reply on, as hc does; `heartbeat`
  sets how often. A gateway following a quiet fake used to take it for
  dead after its `heartbeatTimeout`, 45 s by default, and subscribe again,
  and the snapshot that came with it could pass a test whose change never
  arrived. It now stays on its connection, as it does on hc's.
  `FakeHcClient.heartbeats` counts the ones sent.

## 0.5.1

- `HcOutputWatch` no longer leaves a listener on its own end for each call
  and each pause. A watch on a terminal that kept printing gathered one of
  each every quiet time, about 17,000 of each a day at the default 5 s,
  held until the watch ended. It now waits on one thing at a time, which
  `cancel` ends, and lets it go when it ends.

## 0.5.0

- `HcGateway.watchOutput`: when a terminal starts printing (`HcPrinting`),
  and when it has printed nothing for a quiet time, 5 s by default
  (`HcQuiet`, with when it last printed). hc 0.1.18 reports nothing of a
  terminal's output, so the watch waits for the terminal's next print with
  `terminal.wait`. A quiet terminal costs one call that hc holds for up to
  3 minutes, then another. A printing one costs a short call every quiet
  time, however much it prints. Only the terminals named are watched. A
  watch asks again after a reconnect, and ends when its terminal finishes,
  on `cancel`, or when the gateway stops.

## 0.4.2

- `ScratchCore` runs on macOS as on Linux. `stop` waits for its core with
  `kill(pid, 0)` instead of `/proc`, and kills a core still running after
  10 seconds, one that never answers `hc server stop` included, where it
  used to wait on it forever. `start` keeps its sockets within the system's
  own limit, 103 bytes on macOS and 107 on Linux, moving them to a short
  folder when its temporary folder is too long.

## 0.4.1

- `hcSocketPath` finds the core's socket without `XDG_RUNTIME_DIR`, as hc
  does: in `/run/user/<uid>` when that folder exists, such as on a Linux ssh
  login, else in the session's state folder,
  `$XDG_STATE_HOME/herdr-core/<session>/<session>.sock`, or under
  `~/.local/state` without `XDG_STATE_HOME`, as on macOS. It no longer
  throws there. Paths with `HC_SOCKET` or `XDG_RUNTIME_DIR` are unchanged.
- `ScratchCore.socketPath` follows the same rule; a scratch core still sets
  `XDG_RUNTIME_DIR`, so its socket stays in a short folder of its own.

## 0.4.0

- `HcViewer.input`: a sizing viewer types into its terminal as a terminal
  emulator does, every byte as it is, `?`, AltGr's characters, control bytes
  and pastes included. hc takes it as a person typing: the viewer then sizes
  the terminal, as after `resize`, and `send` and `keys` into the terminal
  wait until the typing pauses. Input longer than a frame holds goes in
  several.
- `FakeHcClient.inputs` records the frames a client typed on each channel.

## 0.3.0

- `attach(terminal, size: (cols: …, rows: …))`: a sizing viewer, which sizes
  the terminal instead of watching it, and `HcViewer.resize` to change its
  size. The terminal takes the size of the sizing viewer that attached or
  resized last; as each closes, the one before takes over, and with none
  left, hc's headless size. `HcViewer.sizing` tells the two kinds apart.
- A sizing viewer takes no output. The client credits what hc sends it as it
  comes and drops it, so hc holds no backlog for it, and the program's end,
  which hc sends only after the output before it, still reaches its `events`.
- `HcFrame.resize` builds a RESIZE frame, and `FakeHcClient.resizes` records
  the sizes a client sent.

## 0.2.0

- First release on pub.dev.
- `attach`, on `HcGateway` and `HcConnection`: a viewer of a terminal that
  only watches, never typing or resizing. Its `events` bring the terminal's
  size (`HcResize`), its current screen and then its live output, colours
  included (`HcOutput`), and the program's end (`HcEnd`). Credit goes back
  as the listener takes the output, so a listener that pauses holds hc back.
  `close`, or cancelling the listener, lets hc drop the viewer.
- `FakeHcCore` answers stream channels: `afterReply` sends frames right after
  a method's reply, and each client records its stream `credits` and
  `closes`, which the core answers unless `echoClose` is false.

## 0.1.0

- First release, taken out of Ruddr's server: `HcConnection`, `HcGateway`
  with its mirror, the typed calls `run`, `get`, `list`, `send`, `keys`,
  `interrupt`, `kill`, `rm`, `label` and `read`, the raw `call`, and
  `FakeHcCore` and `ScratchCore` for tests.
- Every setting the server had fixed is now the caller's: the subscription's
  labels (`filter`, every terminal by default), the features a core must offer
  (`requiredFeatures`), and each call's timeout.
