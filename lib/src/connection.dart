import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'errors.dart';
import 'frame.dart';
import 'notification.dart';
import 'paste_mode.dart';
import 'terminal.dart';
import 'viewer.dart';

/// One framed connection to an hc core: JSON-RPC on channel 0, and the
/// event subscription and each viewer on channels of their own, with credit.
///
/// It only ever connects to an existing socket, so it never starts a core.
final class HcConnection {
  HcConnection._(this._socket);

  /// The `hello` line, sent before the connection is framed.
  static const helloLine =
      '{"jsonrpc":"2.0","id":0,"method":"hello",'
      '"params":{"framed":true,"generation":1}}\n';

  /// The protocol generation this client speaks.
  static const generation = 1;

  /// The features [open] asks of a core unless told otherwise: framed
  /// mode and the event channel.
  static const defaultRequiredFeatures = {'framed', 'events'};

  /// Connects to the core at [socketPath] and shakes hands. Throws
  /// [HcUnavailableException] when nothing answers there, and
  /// [HcProtocolException] when the core speaks another protocol, or lacks
  /// one of [requiredFeatures], such as `status` for OSC 7501 reports.
  static Future<HcConnection> open(
    String socketPath, {
    Duration timeout = const Duration(seconds: 10),
    Set<String> requiredFeatures = defaultRequiredFeatures,
  }) async {
    final Socket socket;
    try {
      socket = await Socket.connect(
        InternetAddress(socketPath, type: InternetAddressType.unix),
        0,
        timeout: timeout,
      );
    } on SocketException catch (error) {
      throw HcUnavailableException('no core at $socketPath: ${error.message}');
    }
    final connection = HcConnection._(socket);
    try {
      connection._listen();
      connection.hello = await connection._handshake(
        timeout,
        requiredFeatures,
      );
      return connection;
    } catch (_) {
      connection.close();
      rethrow;
    }
  }

  final Socket _socket;
  final _decoder = HcFrameDecoder();
  final _plain = BytesBuilder(copy: false);
  final _pending = <int, Completer<Object?>>{};

  /// What a call whose reply opens a stream does with it, run as the reply
  /// is read, before the frames after it: a viewer's first ones may come in
  /// the same read.
  final _opens = <int, void Function(Object? result)>{};
  final _channels = <int, _Channel>{};
  final _viewers = <int, HcViewer>{};
  final _typists = <int, HcTypist>{};

  /// The viewers and typists this client closed, until hc's CLOSE says it
  /// let them go: what hc sent before that is dropped. Each completes with
  /// whether that CLOSE answers the client's own, rather than telling the
  /// program's end, or the connection going first.
  final _closing = <int, Completer<bool>>{};
  final _done = Completer<void>();
  Completer<Object?>? _hello;
  var _framed = false;
  var _nextId = 1;
  Object? _closeReason;

  /// What the core said in `hello`.
  late final HcHello hello;

  /// Completes when the connection is over, for whatever reason.
  Future<void> get done => _done.future;

  bool get isClosed => _done.isCompleted;

  /// Calls [method] and returns its `result`. Throws [HcException] for an
  /// error reply, and [HcUnavailableException] when the connection is or
  /// goes down, the reply takes longer than [timeout], or hc replies that
  /// it may have done what it was asked ([HcUnavailableException.sent]).
  Future<Object?> call(
    String method,
    Map<String, Object?> params, {
    Duration timeout = const Duration(seconds: 30),
  }) => _call(method, params, timeout);

  Future<Object?> _call(
    String method,
    Map<String, Object?> params,
    Duration timeout, {
    void Function(Object? result)? opens,
  }) {
    if (isClosed) {
      return Future.error(
        const HcUnavailableException(
          'the connection to hc is closed',
          sent: false,
        ),
      );
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    if (opens != null) _opens[id] = opens;
    _write(
      HcFrame.rpc({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    return completer.future
        .timeout(
          timeout,
          onTimeout: () {
            _pending.remove(id);
            throw HcUnavailableException(
              '$method had no answer in ${timeout.inMilliseconds} ms',
            );
          },
        )
        .onError<HcException>(
          (error, _) => throw HcUnavailableException(error.message),
          test: (error) => !_looks.contains(method) && _mayHaveDone(error),
        );
  }

  /// The calls that only look at hc's terminals: with nothing for them to
  /// have done, their every error is a plain failure, to ask again.
  static const _looks = {
    'terminal.list',
    'terminal.get',
    'terminal.read',
    'terminal.wait',
  };

  /// Whether hc says it may have done what it was asked. Its kind doesn't
  /// tell, as a core that starts or stops answers `unavailable` too, having
  /// done nothing: only its words do.
  static bool _mayHaveDone(HcException error) =>
      (error.kind == 'unavailable' || error.kind == 'internal') &&
      _mayHaveDoneWords.any(error.message.contains);

  static const _mayHaveDoneWords = [
    // hc acts, then saves its terminals: that took more than 10 s, or, from
    // hc 0.1.22, failed.
    'the operation may already have completed',
    // The same up to hc 0.1.21, once a full disk ended what saves them: each
    // call acts and is answered so, until the core restarts.
    'cannot save terminals: ',
    // A call on a terminal of another machine: `lost the line to box during
    // the call`, and `box didn't answer within 30 s`.
    'during the call',
    "didn't answer",
    // `machine.exec`, whose command ran: `the core stopped during the exec`.
    'during the exec',
  ];

  /// Subscribes to the terminals carrying [labels]. The notifications that
  /// follow the snapshot arrive on [HcSubscription.notifications], in order,
  /// including any that arrived before the reply.
  Future<HcSubscription> subscribe(Map<String, String> labels) async {
    final result = await call('events.subscribe', {'labels': labels});
    if (result is! Map || result['channel'] is! int || result['seq'] is! int) {
      throw const HcProtocolException(
        'events.subscribe answered without a channel and seq',
      );
    }
    final channel = _channel(result['channel'] as int);
    return HcSubscription._(
      result['seq'] as int,
      terminalsFromJson(result['terminals']),
      channel.controller.stream,
    );
  }

  /// `terminal.attach`: a viewer of [terminal].
  ///
  /// With no [size], it watches: its [HcViewer.events] start with the
  /// screen as it is and follow it live, and it never types into the
  /// terminal or resizes it, whatever the other viewers do. [history] adds
  /// that many lines of scrollback before the first paint (on the main
  /// screen only).
  ///
  /// With a [size], it sizes the terminal instead, can type into it, and
  /// takes no output: see [HcViewer.resize] and [HcViewer.input]. [history]
  /// then has no use and must stay 0. Throws [RangeError] for a size outside
  /// 1 to 65535.
  ///
  /// [caller] names the terminal calling, if one does: hc refuses a
  /// terminal attaching to itself. Throws [HcException] as hc refuses, such
  /// as `not_found` or `finished`, and as [call] does.
  Future<HcViewer> attach(
    String terminal, {
    ({int cols, int rows})? size,
    int history = 0,
    String? caller,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (size != null) {
      _checkSize(size.cols, size.rows);
      if (history != 0) {
        throw ArgumentError.value(
          history,
          'history',
          'a sizing viewer takes no output',
        );
      }
    }
    return _attach(
      {
        'terminal': terminal,
        if (size == null) ...{
          'observe': true,
          'resize_notifications': true,
          'history': history,
          // hc needs a viewer's size, but a watching one's never counts.
          'cols': 80,
          'rows': 24,
        } else ...{
          'observe': false,
          'cols': size.cols,
          'rows': size.rows,
        },
        'caller': ?caller,
      },
      timeout,
      (channel, result) {
        final record = result['terminal'];
        return _viewers[channel] = HcViewer._(
          this,
          channel,
          record is Map ? record.cast<String, Object?>() : const {},
          sizing: size != null,
          resizeNotifications: result['resize_notifications'] == true,
        );
      },
    );
  }

  /// `terminal.attach`, to type into [terminal] and decide on Enter apart,
  /// where `terminal.send` pastes and presses Enter in one call: see
  /// [HcTypist].
  ///
  /// It completes once hc painted the terminal, which says whether its
  /// program asks for bracketed paste. Nothing is typed by then, so whatever
  /// it throws, nothing went in: [HcException] as hc refuses, such as
  /// `not_found` or `finished`; [HcProtocolException] for a core that takes
  /// no automatic input there, or whose paint never ended [within] it; and
  /// [HcUnavailableException] as [call] does.
  ///
  /// [caller] names the terminal calling, if one does: hc refuses one that
  /// attaches to itself.
  Future<HcTypist> typist(
    String terminal, {
    String? caller,
    Duration within = const Duration(seconds: 10),
  }) async {
    final watch = Stopwatch()..start();
    final typist = await _attach(
      {
        'terminal': terminal,
        'observe': false,
        // hc sizes a terminal to no side of 0, and a viewer that comes back
        // never counts until it's active, which automatic input isn't: so
        // the terminal keeps its size, whoever else is attached.
        'resumed': true,
        'cols': 0,
        'rows': 0,
        'caller': ?caller,
      },
      within,
      (channel, result) {
        if (result['automatic_input'] != true) {
          throw FormatException('hc takes no automatic input into $terminal');
        }
        return _typists[channel] = HcTypist._(this, channel);
      },
    );
    try {
      await typist._painted.future.timeout(
        within - watch.elapsed,
        onTimeout: () => throw HcProtocolException(
          'hc sent no whole paint of $terminal in ${within.inMilliseconds} ms',
        ),
      );
    } catch (_) {
      unawaited(typist.close());
      rethrow;
    }
    return typist;
  }

  /// Calls `terminal.attach` with [params], and gives what [open] makes of
  /// the channel hc's answer opens.
  Future<T> _attach<T extends Object>(
    Map<String, Object?> params,
    Duration timeout,
    T Function(int channel, Map<Object?, Object?> result) open,
  ) async {
    T? opened;
    Object? failure;
    var abandoned = false;
    try {
      await _call(
        'terminal.attach',
        params,
        timeout,
        opens: (result) {
          if (result is! Map || result['channel'] is! int) return;
          final channel = result['channel'] as int;
          // An answer that came after the call gave up: no one watches it.
          if (abandoned) return unawaited(_closeViewer(channel));
          try {
            opened = open(channel, result);
          } on FormatException catch (error) {
            failure = HcProtocolException(error.message);
            unawaited(_closeViewer(channel));
          }
        },
      );
    } catch (_) {
      abandoned = true;
      rethrow;
    }
    if (failure case final failure?) throw failure;
    return opened ??
        (throw const HcProtocolException(
          'terminal.attach answered without a channel',
        ));
  }

  /// Ends the connection. Pending calls fail with [HcUnavailableException].
  void close([Object? reason]) {
    _closeReason ??= reason;
    _socket.destroy();
    _finish();
  }

  void _listen() {
    _socket.listen(
      _onBytes,
      onError: (Object error) => close(error),
      onDone: close,
      cancelOnError: true,
    );
    // A write to a socket the core already closed, such as the credit for
    // its last event, fails here, not in add: it ends the connection.
    unawaited(
      _socket.done.then<void>(
        (_) {},
        onError: (Object error) => close(error),
      ),
    );
  }

  Future<HcHello> _handshake(
    Duration timeout,
    Set<String> requiredFeatures,
  ) async {
    _hello = Completer<Object?>();
    _socket.write(helloLine);
    final reply = await _hello!.future.timeout(
      timeout,
      onTimeout: () => throw const HcUnavailableException(
        'hc did not answer hello',
      ),
    );
    if (reply is! Map) {
      throw const HcProtocolException('hello answered without a result');
    }
    final hello = HcHello.fromJson(reply.cast<String, Object?>());
    if (hello.generation != generation) {
      throw HcProtocolException(
        'hc speaks protocol generation ${hello.generation}, '
        'this client $generation',
      );
    }
    final missing = requiredFeatures.difference(hello.features);
    if (missing.isNotEmpty || !hello.framed) {
      throw HcProtocolException(
        'hc lacks ${missing.isEmpty ? 'framed mode' : missing.join(', ')}',
      );
    }
    return hello;
  }

  void _onBytes(Uint8List chunk) {
    try {
      var bytes = chunk;
      if (!_framed) {
        final newline = bytes.indexOf(0x0a);
        if (newline < 0) {
          _plain.add(bytes);
          return;
        }
        _plain.add(Uint8List.sublistView(bytes, 0, newline));
        _framed = true;
        _onHello(utf8.decode(_plain.takeBytes()));
        bytes = Uint8List.sublistView(bytes, newline + 1);
      }
      final credits = <int, int>{};
      for (final frame in _decoder.add(bytes)) {
        _onFrame(frame, credits);
      }
      for (final entry in credits.entries) {
        _write(HcFrame.credit(entry.key, entry.value));
      }
    } on Object catch (error) {
      close(error);
    }
  }

  void _onHello(String line) {
    final hello = _hello;
    if (hello == null || hello.isCompleted) return;
    final message = jsonDecode(line);
    if (message is Map && message['error'] is Map) {
      hello.completeError(
        HcException.fromJson((message['error'] as Map).cast()),
      );
    } else {
      hello.complete(message is Map ? message['result'] : null);
    }
  }

  void _onFrame(HcFrame frame, Map<int, int> credits) {
    if (frame.channel == 0) {
      if (frame.kind == HcFrameKind.data) _onReply(frame.payload);
      if (frame.kind == HcFrameKind.close) close('hc closed the connection');
      return;
    }
    final closing = _closing[frame.channel];
    if (closing != null) {
      if (frame.kind == HcFrameKind.close) {
        _closing.remove(frame.channel);
        // hc answers a client's CLOSE with a bare one, and tells a
        // program's end with why.
        closing.complete(frame.payload.isEmpty);
      }
      return;
    }
    if (_typists[frame.channel] case final typist?) {
      if (frame.kind == HcFrameKind.data) {
        credits[frame.channel] =
            (credits[frame.channel] ?? 0) + frame.payload.length;
      }
      typist._onFrame(frame);
      return;
    }
    final viewer = _viewers[frame.channel];
    if (viewer != null) {
      if (viewer.sizing && frame.kind == HcFrameKind.data) {
        // A sizing viewer takes no output. Credited as it comes, it leaves
        // hc no backlog to hold, and nothing for the program's end to wait
        // behind: hc sends the end once the output before it is out.
        credits[frame.channel] =
            (credits[frame.channel] ?? 0) + frame.payload.length;
      } else {
        viewer._onFrame(frame);
      }
      return;
    }
    final channel = _channel(frame.channel);
    switch (frame.kind) {
      case HcFrameKind.data:
        credits[frame.channel] =
            (credits[frame.channel] ?? 0) + frame.payload.length;
        for (final line in channel.lines.add(frame.payload)) {
          final message = jsonDecode(line);
          if (message is Map) {
            channel.controller.add(
              HcNotification.fromJson(message.cast<String, Object?>()),
            );
          }
        }
      case HcFrameKind.close:
        channel.controller.addError(
          HcUnavailableException(
            'hc closed channel ${frame.channel}: '
            '${utf8.decode(frame.payload, allowMalformed: true)}',
          ),
        );
        unawaited(channel.controller.close());
    }
  }

  void _onReply(Uint8List payload) {
    final message = jsonDecode(utf8.decode(payload));
    if (message is! Map || message['id'] is! int) return;
    final error = message['error'];
    final opens = _opens.remove(message['id']);
    if (opens != null && error is! Map) opens(message['result']);
    final completer = _pending.remove(message['id']);
    if (completer == null) return;
    if (error is Map) {
      completer.completeError(HcException.fromJson(error.cast()));
    } else {
      completer.complete(message['result']);
    }
  }

  _Channel _channel(int number) => _channels.putIfAbsent(number, _Channel.new);

  /// Sends CLOSE for [channel] and lets its viewer or typist go: completes
  /// when hc says it let go too, true, or when the program or the
  /// connection ends first, false.
  Future<bool> _closeViewer(int channel) {
    _viewers.remove(channel);
    _typists.remove(channel);
    if (isClosed) return Future.value(false);
    final closing = _closing[channel] ??= Completer<bool>();
    _write(HcFrame(channel, HcFrameKind.close, Uint8List(0)));
    return closing.future;
  }

  /// Sends [bytes] typed on [channel], as frames of [kind].
  void _type(int channel, int kind, List<int> bytes) {
    final all = Uint8List.fromList(bytes);
    // hc ends a connection that sends a frame above its limit.
    for (var at = 0; at < all.length; at += HcFrame.maxPayload) {
      final end = at + HcFrame.maxPayload;
      _write(
        HcFrame(
          channel,
          kind,
          Uint8List.sublistView(all, at, end < all.length ? end : all.length),
        ),
      );
    }
  }

  void _write(HcFrame frame) {
    if (isClosed) return;
    try {
      _socket.add(frame.encode());
    } on Object catch (error) {
      close(error);
    }
  }

  void _finish() {
    if (_done.isCompleted) return;
    final reason = _closeReason ?? 'hc closed the connection';
    final error = HcUnavailableException(
      'the connection to hc closed: $reason',
    );
    final hello = _hello;
    if (hello != null && !hello.isCompleted) hello.completeError(error);
    for (final completer in _pending.values) {
      completer.completeError(error);
    }
    _pending.clear();
    _opens.clear();
    for (final viewer in [..._viewers.values]) {
      viewer._fail(error);
    }
    _viewers.clear();
    for (final typist in _typists.values) {
      typist._fail(error);
    }
    _typists.clear();
    for (final closing in _closing.values) {
      closing.complete(false);
    }
    _closing.clear();
    for (final channel in _channels.values) {
      if (channel.controller.isClosed) continue;
      channel.controller.addError(error);
      unawaited(channel.controller.close());
    }
    _done.complete();
  }
}

/// A subscription's snapshot, and what follows it.
final class HcSubscription {
  HcSubscription._(this.seq, this.terminals, this.notifications);

  /// Events after this sequence follow.
  final int seq;
  final List<HcTerminal> terminals;

  /// Events, heartbeats and `missed`, in order. Ends with an
  /// [HcUnavailableException] when the channel or the connection closes.
  final Stream<HcNotification> notifications;
}

/// One viewer of a terminal, from [HcConnection.attach]. A watching one
/// brings the terminal's output, its resizes and its end, in order. A
/// [sizing] one sizes the terminal and types into it, and brings only its
/// end.
final class HcViewer {
  HcViewer._(
    this._connection,
    this._channel,
    Map<String, Object?> record, {
    required this.sizing,
    required this.resizeNotifications,
  }) : terminal = HcTerminal.fromJson(record),
       cols = record['cols'] is int ? record['cols'] as int : 0,
       rows = record['rows'] is int ? record['rows'] as int : 0 {
    _controller = StreamController<HcViewerEvent>(
      // A listener that cancels lets the viewer go, without waiting on hc.
      onCancel: () => unawaited(close()),
    );
    // Credit goes back as the listener takes each output, not as it comes
    // in: a listener that pauses holds hc back, and past hc's limit gets a
    // fresh paint in place of what it missed.
    events = _controller.stream.map((event) {
      if (event is HcOutput && !_ended && !_connection.isClosed) {
        _connection._write(HcFrame.credit(_channel, event.bytes.length));
      }
      return event;
    });
  }

  final HcConnection _connection;
  final int _channel;
  late final StreamController<HcViewerEvent> _controller;
  var _ended = false;
  Future<void>? _closed;

  /// The terminal as it was when the viewer attached.
  final HcTerminal terminal;

  /// The terminal's size when the viewer attached, in cells: for a sizing
  /// viewer, the size it attached with.
  final int cols;
  final int rows;

  /// Whether this viewer sizes its terminal, attached with a size, rather
  /// than watching it.
  final bool sizing;

  /// Whether [events] carry each [HcResize]: for a watching viewer, always
  /// for a terminal on this core. For one on another machine whose core
  /// can't relay them, and for a sizing viewer, they don't, and [cols] and
  /// [rows] are all the viewer knows of its size.
  final bool resizeNotifications;

  /// What hc sends this viewer: an [HcResize] and the first paint, then the
  /// live output. A single-subscription stream: listen once, at once.
  ///
  /// It ends after an [HcEnd] when the program ends, when [close] is
  /// called or the listener cancels, and with an [HcUnavailableException]
  /// when the connection goes or hc ends the stream for another reason.
  ///
  /// A sizing viewer's events bring only that end: it takes no output, and
  /// needs no listener. What hc sends it is credited as it comes and
  /// dropped, so hc keeps no backlog for it, and its end never waits
  /// behind one.
  late final Stream<HcViewerEvent> events;

  /// Sizes the terminal at [cols] × [rows] cells, for a sizing viewer.
  ///
  /// The terminal takes the size of the sizing viewer that attached or
  /// resized last. When that one goes, it takes the last size of the one
  /// before, and with none left, hc's headless size (200 × 120 unless set).
  /// Watching viewers see each new size as an [HcResize], then a fresh
  /// paint.
  ///
  /// Throws [StateError] for a watching viewer, which never sizes, and
  /// [RangeError] for a size outside 1 to 65535. Does nothing once the
  /// viewer has ended.
  void resize(int cols, int rows) {
    if (!sizing) {
      throw StateError(
        'a watching viewer never sizes its terminal: attach with a size',
      );
    }
    _checkSize(cols, rows);
    if (_ended) return;
    _connection._write(HcFrame.resize(_channel, cols, rows));
  }

  /// Types [bytes] into the terminal, for a sizing viewer, as a terminal
  /// emulator sends a key press or a paste: every byte as it is, `?`,
  /// AltGr's characters and control bytes included. A named key goes as the
  /// bytes a terminal sends for it in the program's modes, which a watching
  /// viewer's output sets: Enter `\r`, Backspace `\x7f`, up `\x1b[A`, or
  /// `\x1bOA` once the program asked for application cursor keys. A paste
  /// goes between `\x1b[200~` and `\x1b[201~` once it asked for bracketed
  /// paste.
  ///
  /// hc takes it as a person typing. It makes this viewer the one that
  /// sizes the terminal, as [resize] does, and the `send` and `keys` calls
  /// into the terminal wait until the typing pauses, 3 s unless hc's
  /// `HC_QUIET_MS` says otherwise. While one of those goes in, hc holds
  /// what this types and lets it in after.
  ///
  /// Throws [StateError] for a watching viewer, whose input hc drops. Does
  /// nothing once the viewer has ended.
  void input(List<int> bytes) {
    if (!sizing) {
      throw StateError(
        'a watching viewer never types into its terminal: attach with a size',
      );
    }
    if (_ended) return;
    _connection._type(_channel, HcFrameKind.data, bytes);
  }

  /// Lets the terminal go: [events] ends, and hc drops the viewer, which
  /// for a sizing one hands the size back as [resize] says. Completes once
  /// hc says it did, or the connection is over.
  Future<void> close() => _closed ??= _close();

  Future<void> _close() async {
    if (_ended) return;
    _ended = true;
    unawaited(_controller.close());
    await _connection._closeViewer(_channel);
  }

  void _onFrame(HcFrame frame) {
    if (_ended) return;
    switch (frame.kind) {
      case HcFrameKind.data:
        _controller.add(HcOutput(frame.payload));
      case HcFrameKind.resize when frame.payload.length == 4:
        final size = ByteData.sublistView(frame.payload);
        _controller.add(
          HcResize(
            size.getUint16(0, Endian.little),
            size.getUint16(2, Endian.little),
          ),
        );
      case HcFrameKind.close:
        _connection._viewers.remove(_channel);
        _ended = true;
        if (frame.payload.isEmpty) {
          _controller.addError(
            const HcUnavailableException('hc ended the viewer\'s stream'),
          );
        } else {
          _controller.add(HcEnd.fromPayload(frame.payload));
        }
        unawaited(_controller.close());
    }
  }

  void _fail(Object error) {
    if (_ended) return;
    _ended = true;
    _controller.addError(error);
    unawaited(_controller.close());
  }
}

/// Types into a terminal, from [HcConnection.typist], with the words and
/// their Enter apart, so that a program looks at the terminal between them:
/// `terminal.send` presses its Enter 200 ms after its paste whatever
/// happened meanwhile, and one on a dialog that opened then answers it.
///
/// ```dart
/// final typist = await gateway.typist('t7');
/// typist.paste('Explain this repository.');
/// await Future<void>.delayed(const Duration(milliseconds: 200));
/// final now = await gateway.get('t7');
/// if (now.status?.state != 'blocked') typist.enter();
/// await typist.close();
/// ```
///
/// hc takes what it types as what a terminal answers by itself, never as a
/// person's keys (AUTOMATIC_INPUT, hc 0.1.18 on). So it leaves alone the
/// terminal's size and every other viewer, and no `send` or `keys` waits for
/// it. Nor does it wait: `send` still holds for a person's unfinished draft,
/// refuses a `blocked` program and wraps another terminal's message, where a
/// typist does none of these, and what another client sends between its paste
/// and its Enter joins its words. A template's own `submit` key isn't read.
final class HcTypist {
  HcTypist._(this._connection, this._channel);

  final HcConnection _connection;
  final int _channel;
  final _modes = HcPasteMode();
  final _painted = Completer<void>()..future.ignore();
  Future<bool>? _closed;
  var _ended = false;

  /// Whether nothing more goes in: its program or the connection ended, or
  /// [close] was called.
  bool get ended => _ended || _closed != null;

  /// Pastes [text] as `terminal.send` does: between the marks of a bracketed
  /// paste when the program asks for them, as its output last said, and with
  /// no Enter after it. The mark that ends a paste is left out of [text].
  /// Does nothing once it [ended], nor for an empty [text].
  void paste(String text) {
    final words = text.replaceAll('\x1b[201~', '');
    if (ended || words.isEmpty) return;
    _type(
      utf8.encode(_modes.bracketed ? '\x1b[200~$words\x1b[201~' : words),
    );
  }

  /// Presses Enter. Does nothing once it [ended].
  void enter() {
    if (!ended) _type(const [0x0d]);
  }

  /// Lets the terminal go. Completes with whether hc took all it typed: hc
  /// reads what a client sends in order, so its answer to this comes once it
  /// took everything before it for the program: at once, or behind a send of
  /// hc's own under way in the terminal. False when the program or the
  /// connection ended first: what was typed last may have gone in or not.
  Future<bool> close() => _closed ??= _ended
      ? Future.value(false)
      : _connection._closeViewer(_channel);

  void _type(List<int> bytes) =>
      _connection._type(_channel, HcFrameKind.automaticInput, bytes);

  void _onFrame(HcFrame frame) {
    switch (frame.kind) {
      case HcFrameKind.data:
        _modes.add(frame.payload);
        if (_modes.painted && !_painted.isCompleted) _painted.complete();
      case HcFrameKind.close:
        _connection._typists.remove(_channel);
        _fail(
          frame.payload.isEmpty
              ? const HcUnavailableException('hc ended the typist\'s stream')
              : const HcException('finished', 'the program ended'),
        );
    }
  }

  void _fail(Object error) {
    _ended = true;
    if (!_painted.isCompleted) _painted.completeError(error);
  }
}

/// A size hc takes: a RESIZE frame carries each side in 16 bits, and hc
/// ignores a side of 0.
void _checkSize(int cols, int rows) {
  RangeError.checkValueInInterval(cols, 1, 0xffff, 'cols');
  RangeError.checkValueInInterval(rows, 1, 0xffff, 'rows');
}

final class _Channel {
  final lines = HcLineBuffer();
  final controller = StreamController<HcNotification>();
}
