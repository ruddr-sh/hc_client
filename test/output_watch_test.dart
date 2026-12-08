import 'dart:async';

import 'package:hc_client/hc_client.dart';
import 'package:test/test.dart';

import 'package:hc_client/testing.dart';
import 'support/records.dart';
import 'support/waits.dart';

void main() {
  late FakeHcCore core;
  late HcWaits waits;

  setUp(() async {
    core = await FakeHcCore.start();
    addTearDown(core.stop);
    waits = HcWaits(core);
  });

  group('Given a gateway following t1, a terminal that prints nothing,', () {
    late HcGateway gateway;

    setUp(() async {
      core.terminals = [demoRecord('t1')];
      gateway = await connectedGateway(core);
    });

    group('when it starts watching t1\'s output,', () {
      late HcOutputWatch watch;
      late WaitCall first;

      setUp(() async {
        watch = gateway.watchOutput('t1');
        first = await waits.next();
      });

      test('then it asks hc to wait for t1\'s next print, '
          'held for 3 minutes.', () {
        expect(first.params, {'terminal': 't1', 'output': '', 'timeout': 180});
      });

      test('then t1 is not printing, with no print seen yet.', () {
        expect(watch.printing, isFalse);
        expect(watch.lastOutputMs, isNull);
      });
    });

    test(
      'when hc\'s wait times out, '
      'then the watch asks again, held as long, and reports nothing.',
      () async {
        final watch = gateway.watchOutput('t1');
        final changes = collect(watch);

        (await waits.next()).answer('timeout');
        final again = await waits.next();

        expect(again.params, {'terminal': 't1', 'output': '', 'timeout': 180});
        expect(changes, isEmpty);
      },
    );

    group('when t1 prints,', () {
      late HcOutputWatch watch;
      late List<HcOutputChange> changes;
      late DateTime answered;
      late WaitCall following;

      setUp(() async {
        watch = gateway.watchOutput(
          't1',
          quiet: const Duration(milliseconds: 200),
        );
        changes = collect(watch);
        final first = await waits.next();
        answered = DateTime.now();
        first.answer('output');
        following = await waits.next();
      });

      test('then it reports t1 printing, when hc answered.', () {
        expect(changes, [
          isA<HcPrinting>()
              .having((change) => change.terminal, 'terminal', 't1')
              .having(
                (change) => change.atMs,
                'atMs',
                inInclusiveRange(
                  answered.millisecondsSinceEpoch,
                  following.arrivedAt.millisecondsSinceEpoch,
                ),
              ),
        ]);
      });

      test('then t1 is printing, last at that moment.', () {
        expect(watch.printing, isTrue);
        expect(watch.lastOutputMs, (changes.single as HcPrinting).atMs);
      });

      test('then it waits the quiet time before asking again.', () {
        expect(
          following.arrivedAt.difference(answered),
          greaterThanOrEqualTo(const Duration(milliseconds: 200)),
        );
      });

      test('then it asks hc to hold that wait only for the quiet time.', () {
        expect(following.params, {
          'terminal': 't1',
          'output': '',
          'timeout': 0.2,
        });
      });
    });

    test('when asked to watch with no quiet time, '
        'then it refuses.', () {
      expect(
        () => gateway.watchOutput('t1', quiet: Duration.zero),
        throwsArgumentError,
      );
    });
  });

  group('Given a gateway watching t1 while it prints,', () {
    late HcGateway gateway;
    late HcOutputWatch watch;
    late List<HcOutputChange> changes;
    late WaitCall printing;

    setUp(() async {
      core.terminals = [demoRecord('t1')];
      gateway = await connectedGateway(core);
      watch = gateway.watchOutput(
        't1',
        quiet: const Duration(milliseconds: 50),
        hold: const Duration(minutes: 1),
      );
      changes = collect(watch);
      (await waits.next()).answer('output');
      printing = await waits.next();
    });

    group('when t1 prints again, then nothing for the quiet time,', () {
      late DateTime answered;
      late DateTime askedAgain;
      late WaitCall next;

      setUp(() async {
        answered = DateTime.now();
        printing.answer('output');
        final quietTime = await waits.next();
        askedAgain = quietTime.arrivedAt;
        quietTime.answer('timeout');
        next = await waits.next();
      });

      test('then it reports t1 quiet, last printing at its second print.', () {
        expect(changes, [
          isA<HcPrinting>(),
          isA<HcQuiet>()
              .having((change) => change.terminal, 'terminal', 't1')
              .having(
                (change) => change.lastOutputMs,
                'lastOutputMs',
                inInclusiveRange(
                  answered.millisecondsSinceEpoch,
                  askedAgain.millisecondsSinceEpoch,
                ),
              ),
        ]);
      });

      test('then t1 is no longer printing.', () {
        expect(watch.printing, isFalse);
      });

      test('then it waits for t1\'s next print, held for the hold time.', () {
        expect(next.params, {'terminal': 't1', 'output': '', 'timeout': 60});
      });
    });

    test('when its program reports blocked, '
        'then the watch reports t1 quiet.', () async {
      printing.answer('status');
      await until(() => changes.length == 2, what: 'the quiet change');

      expect(changes.last, isA<HcQuiet>());
    });

    group('when t1 finishes,', () {
      var closed = false;

      setUp(() async {
        closed = false;
        watch.changes.listen(null, onDone: () => closed = true);
        waits.state = 'finished';
        printing.answer('exit');
        await untilDone(watch.done, 'the watch to end');
      });

      test('then it reports t1 quiet.', () {
        expect(changes, [isA<HcPrinting>(), isA<HcQuiet>()]);
      });

      test('then the watch ends, its changes closed.', () {
        expect(closed, isTrue);
      });
    });

    test('when hc no longer knows t1, '
        'then the watch reports it quiet and ends.', () async {
      printing.fail('not_found');
      await untilDone(watch.done, 'the watch to end');

      expect(changes, [isA<HcPrinting>(), isA<HcQuiet>()]);
    });
  });

  group('Given a gateway watching t1, a kept terminal,', () {
    late HcGateway gateway;
    late HcOutputWatch watch;

    setUp(() async {
      core.terminals = [demoRecord('t1')];
      gateway = await connectedGateway(core);
      watch = gateway.watchOutput(
        't1',
        quiet: const Duration(milliseconds: 50),
      );
    });

    test('when its program is lost while hc starts its new shell, '
        'then the watch waits for its next print again.', () async {
      waits.state = 'live';

      (await waits.next()).answer('exit');
      final again = await waits.next();

      expect(again.params, {'terminal': 't1', 'output': '', 'timeout': 180});
      expect(watch.printing, isFalse);
    });
  });

  group('Given a gateway watching t1,', () {
    late HcGateway gateway;
    late HcOutputWatch watch;

    setUp(() async {
      core.terminals = [demoRecord('t1')];
      gateway = await connectedGateway(core);
      watch = gateway.watchOutput(
        't1',
        quiet: const Duration(milliseconds: 50),
      );
      await waits.next();
    });

    test('when the connection drops while hc holds the wait, '
        'then the watch asks again once the gateway is back.', () async {
      final back = next<HcResync>(gateway);

      await core.restart(seq: 0, terminals: [demoRecord('t1')]);
      await back;
      final again = await waits.next();

      expect(again.params, {'terminal': 't1', 'output': '', 'timeout': 180});
    });

    group('when the watch is cancelled while hc holds its wait,', () {
      var closed = false;

      setUp(() async {
        closed = false;
        watch.changes.listen(null, onDone: () => closed = true);
        await untilDone(watch.cancel(), 'the watch to end');
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });

      test('then it asks hc nothing more.', () {
        expect(waits.waiting, 0);
      });

      test('then its changes close.', () {
        expect(closed, isTrue);
      });
    });

    test('when the gateway stops, '
        'then the watch ends.', () async {
      await gateway.stop();

      await untilDone(watch.done, 'the watch to end');
    });
  });

  group('Given a gateway following t1, a terminal that keeps printing,', () {
    late HcGateway gateway;

    setUp(() async {
      core.terminals = [demoRecord('t1')];
      gateway = await connectedGateway(core);
    });

    test(
      'when a watch is cancelled after t1 printed 300 times, '
      'then as few callbacks wake on its cancel as after one print.',
      () async {
        final afterOne = await callbacksOnCancel(gateway, waits, prints: 1);
        final afterMany = await callbacksOnCancel(gateway, waits, prints: 300);

        expect(afterMany, afterOne);
      },
    );
  });

  group('Given a gateway following t1 and t2, watching neither,', () {
    late HcGateway gateway;

    setUp(() async {
      core
        ..seq = 1
        ..terminals = [demoRecord('t1'), demoRecord('t2')];
      gateway = await connectedGateway(core);
    });

    test('when their statuses change, '
        'then it never asks hc to wait on them.', () async {
      final changed = next<HcChanged>(
        gateway,
        (change) => change.terminal.address == 't2',
      );

      core
        ..push(event(2, 'status', 't1', {'status': working, 'reported': true}))
        ..push(event(3, 'status', 't2', {'status': working, 'reported': true}));
      await changed;

      expect(
        [
          for (final (method, _) in core.calls)
            if (method == 'terminal.wait') method,
        ],
        isEmpty,
      );
    });
  });
}

const working = {'state': 'working'};

/// A gateway on [core], through its first resync.
Future<HcGateway> connectedGateway(FakeHcCore core) async {
  final gateway = HcGateway(
    socketPath: core.socketPath,
    filter: demo,
    minBackoff: const Duration(milliseconds: 10),
    maxBackoff: const Duration(milliseconds: 40),
  );
  addTearDown(gateway.stop);
  final resync = next<HcResync>(gateway);
  gateway.start();
  await resync;
  return gateway;
}

/// How many callbacks wake when a watch on t1 is cancelled while hc holds
/// its wait, after hc answered [prints] of its waits with a print: those the
/// watch left waiting on its end, and those that end it.
Future<int> callbacksOnCancel(
  HcGateway gateway,
  HcWaits waits, {
  required int prints,
}) async {
  var ran = 0;
  final counted = Zone.current.fork(
    specification: ZoneSpecification(
      run: <R>(self, parent, zone, f) {
        ran++;
        return parent.run(zone, f);
      },
      runUnary: <R, T>(self, parent, zone, f, arg) {
        ran++;
        return parent.runUnary(zone, f, arg);
      },
      runBinary: <R, T1, T2>(self, parent, zone, f, arg1, arg2) {
        ran++;
        return parent.runBinary(zone, f, arg1, arg2);
      },
    ),
  );
  final watch = counted.run(
    () => gateway.watchOutput('t1', quiet: const Duration(milliseconds: 1)),
  );
  for (var print = 0; print < prints; print++) {
    (await waits.next()).answer('output');
  }
  await waits.next();
  final before = ran;
  await untilDone(watch.cancel(), 'the watch to end');
  return ran - before;
}

/// [watch]'s changes as they come.
List<HcOutputChange> collect(HcOutputWatch watch) {
  final changes = <HcOutputChange>[];
  watch.changes.listen(changes.add);
  return changes;
}

/// hc's side of `terminal.wait`, answered by the test one call at a time,
/// and `terminal.get`, answering a terminal in [state].
final class HcWaits {
  HcWaits(FakeHcCore core) {
    core.onCall = (method, params) {
      if (method == 'terminal.get') {
        return demoRecord(params['terminal'] as String, state: state);
      }
      if (method != 'terminal.wait') {
        throw FakeHcError('unknown_method', method);
      }
      final call = WaitCall._(params);
      _calls.add(call);
      final arrival = _arrival;
      _arrival = null;
      arrival?.complete();
      return call._reply.future;
    };
  }

  /// The state `terminal.get` answers.
  String state = 'live';

  final _calls = <WaitCall>[];
  Completer<void>? _arrival;

  /// The waits asked for that no [next] took yet.
  int get waiting => _calls.length;

  /// The next wait the watch asks hc for.
  Future<WaitCall> next({
    Duration within = const Duration(seconds: 5),
  }) async {
    while (_calls.isEmpty) {
      await (_arrival ??= Completer<void>()).future.timeout(
        within,
        onTimeout: () =>
            throw TimeoutException('waited for a terminal.wait', within),
      );
    }
    return _calls.removeAt(0);
  }
}

/// One `terminal.wait` the watch asked for, held until answered.
final class WaitCall {
  WaitCall._(this.params);

  final Map<String, Object?> params;
  final arrivedAt = DateTime.now();
  final _reply = Completer<Object?>();

  /// Answers it as hc does, ending for [reason].
  void answer(String reason) => _reply.complete({
    'children': <Object?>[],
    'ended': reason != 'timeout',
    'exit_code': null,
    'reason': reason,
    'signal': null,
    'status': null,
    'terminal': params['terminal'],
    'turn': 0,
  });

  /// Answers it with hc's error of [kind].
  void fail(String kind) =>
      _reply.completeError(FakeHcError(kind, '$kind: ${params['terminal']}'));
}
