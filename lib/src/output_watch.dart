part of 'gateway.dart';

/// What a watched terminal's output did, on [HcOutputWatch.changes].
sealed class HcOutputChange {
  const HcOutputChange(this.terminal);

  /// The terminal's address.
  final String terminal;
}

/// The terminal started printing, at [atMs], ms since the epoch.
final class HcPrinting extends HcOutputChange {
  const HcPrinting(super.terminal, this.atMs);

  final int atMs;

  @override
  String toString() => 'HcPrinting($terminal, $atMs)';
}

/// The terminal stopped printing: it printed nothing for the watch's
/// [HcOutputWatch.quiet], its program reported blocked or error, or it
/// ended. It last printed at [lastOutputMs], ms since the epoch, as far as
/// the watch saw, which can be up to [HcOutputWatch.quiet] early.
final class HcQuiet extends HcOutputChange {
  const HcQuiet(super.terminal, this.lastOutputMs);

  final int lastOutputMs;

  @override
  String toString() => 'HcQuiet($terminal, $lastOutputMs)';
}

/// Tells when one terminal starts printing and when it stops, from
/// [HcGateway.watchOutput], with hc's `terminal.wait` for the terminal's next
/// print.
///
/// A quiet terminal costs one call that hc holds for up to [hold], then
/// another. A printing one costs a short call every [quiet], however much it
/// prints. The watch never types into the terminal, marks it seen or leaves
/// a note about it.
///
/// - **[HcQuiet] comes late.** It comes between [quiet] and twice that after
///   the last print, and its time can be up to [quiet] early.
/// - **Programs reporting blocked or error.** A program that reports blocked
///   or error through OSC 7501 ends hc's wait at once, so it counts as quiet,
///   asked about again every [quiet] until it prints.
/// - **Gaps.** What the terminal prints while the gateway is disconnected,
///   or printed before the watch started, isn't seen.
///
/// The watch ends once the terminal finishes or is removed, on [cancel], or
/// when its gateway stops.
final class HcOutputWatch {
  HcOutputWatch._(this._gateway, this.terminal, this.quiet, this.hold) {
    _done = _run();
  }

  final HcGateway _gateway;

  /// The terminal's address.
  final String terminal;

  /// How long the terminal prints nothing before it counts as quiet.
  final Duration quiet;

  /// How long hc holds each call while the terminal is quiet.
  final Duration hold;

  final _changes = StreamController<HcOutputChange>.broadcast(sync: true);
  var _cancelled = false;

  /// What the watch waits on now, a call, a pause or the connection, which
  /// [cancel] ends: one at a time, dropped once it ends, so nothing is left
  /// waiting on the watch's end.
  Completer<Object?>? _wake;
  late final Future<void> _done;
  var _printing = false;
  int? _lastOutputMs;

  /// [HcPrinting] and [HcQuiet], in turn, from when you listen. It closes
  /// when the watch ends.
  Stream<HcOutputChange> get changes => _changes.stream;

  /// Whether the terminal is printing, as of the last change.
  bool get printing => _printing;

  /// When the terminal last printed, ms since the epoch, as far as the watch
  /// saw; null until it prints.
  int? get lastOutputMs => _lastOutputMs;

  /// Completes when the watch ends.
  Future<void> get done => _done;

  /// Ends the watch. Its last call stays with hc until hc answers it, at
  /// most [hold] later.
  Future<void> cancel() {
    if (!_cancelled) {
      _cancelled = true;
      _wake?.complete(_cancelledMark);
    }
    return _done;
  }

  /// The client's own deadline on a call, beyond the time hc holds it.
  static const _margin = HcGateway.defaultTimeout;

  Duration get _retry =>
      quiet < const Duration(seconds: 1) ? quiet : const Duration(seconds: 1);

  Future<void> _run() async {
    try {
      watching:
      while (!_cancelled) {
        if (!_gateway.connected) {
          await _untilConnected();
          continue;
        }
        if (_printing) {
          // One call every [quiet], however much the terminal prints.
          await _pause(quiet);
          if (_cancelled) break;
        }
        final String? reason;
        try {
          reason = await _nextPrint(_printing ? quiet : hold);
        } on HcUnavailableException {
          await _pause(_retry);
          continue;
        } on HcException catch (error) {
          if (error.kind == 'not_found') {
            _stopped();
            break;
          }
          await _pause(quiet);
          continue;
        }
        switch (reason) {
          case null:
            break watching;
          case 'output':
            final now = DateTime.now().millisecondsSinceEpoch;
            _lastOutputMs = now;
            if (!_printing) {
              _printing = true;
              _changes.add(HcPrinting(terminal, now));
            }
          case 'timeout':
            _stopped();
          case 'exit':
            _stopped();
            if (await _over()) break watching;
            // A kept terminal waiting for its new shell.
            await _pause(quiet);
          default:
            // `status`: its program reported blocked or error.
            _stopped();
            await _pause(quiet);
        }
      }
    } finally {
      _gateway._watches.remove(this);
      await _changes.close();
    }
  }

  /// hc's reason for answering a wait for the terminal's next print, held
  /// for up to [holdFor]; null once the watch is cancelled.
  Future<String?> _nextPrint(Duration holdFor) async {
    final result = await _untilCancelled(
      _gateway.call('terminal.wait', {
        'terminal': terminal,
        'output': '',
        'timeout': holdFor.inMicroseconds / Duration.microsecondsPerSecond,
      }, timeout: holdFor + _margin),
    );
    if (identical(result, _cancelledMark)) return null;
    return result is Map && result['reason'] is String
        ? result['reason'] as String
        : '';
  }

  static const _cancelledMark = Object();

  /// What [work] gives, or [_cancelledMark] once the watch is cancelled,
  /// whichever comes first.
  Future<Object?> _untilCancelled(Future<Object?> work) async {
    final wake = _wake = Completer<Object?>();
    if (_cancelled) wake.complete(_cancelledMark);
    try {
      return await Future.any([work, wake.future]);
    } finally {
      _wake = null;
    }
  }

  void _stopped() {
    if (!_printing) return;
    _printing = false;
    _changes.add(HcQuiet(terminal, _lastOutputMs!));
  }

  /// After hc answered `exit`: whether the terminal finished or went, rather
  /// than being a kept one waiting for its new shell.
  Future<bool> _over() async {
    try {
      return (await _gateway.get(terminal)).state != 'live';
    } on HcException catch (error) {
      return error.kind == 'not_found';
    } on HcUnavailableException {
      return false;
    } on HcProtocolException {
      return false;
    }
  }

  Future<void> _pause(Duration duration) async {
    final elapsed = Completer<void>();
    final timer = Timer(duration, elapsed.complete);
    try {
      await _untilCancelled(elapsed.future);
    } finally {
      timer.cancel();
    }
  }

  Future<void> _untilConnected() async {
    final connected = Completer<void>();
    final subscription = _gateway.connectedChanges.listen((up) {
      if (up && !connected.isCompleted) connected.complete();
    });
    try {
      if (!_gateway.connected) await _untilCancelled(connected.future);
    } finally {
      await subscription.cancel();
    }
  }
}
