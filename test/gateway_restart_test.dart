import 'dart:async';

import 'package:hc_client/hc_client.dart';
import 'package:hc_client/testing.dart';
import 'package:test/test.dart';

import 'support/records.dart';
import 'support/viewers.dart';
import 'support/waits.dart';

/// `HcGateway.acrossRestart`: the calls that find no core while it restarts
/// wait for the next one, and none is sent twice.
void main() {
  group(
    'Given a restart under way whose core went, with the gateway disconnected from it,',
    () {
      late FakeHcCore core;
      late HcGateway gateway;
      late Completer<String> restart;
      late Future<String> across;

      setUp(() async {
        core = await FakeHcCore.start();
        addTearDown(core.stop);
        gateway = await _connected(core);
        restart = Completer();
        across = gateway.acrossRestart(() => restart.future);
        across.ignore();
        await core.down();
        await until(() => !gateway.connected);
      });

      group(
        'when a message is sent to t1, and the next core comes up and types it at turn 4,',
        () {
          late HcSendResult sent;
          late bool restarting;
          late bool restartingAfter;
          late String gave;

          setUp(() async {
            core.onCall = (method, params) => {'turn': 4};
            final sending = gateway.send('t1', 'hello');
            restarting = gateway.restarting;
            await core.restart(seq: 0, terminals: [demoRecord('t1')]);
            sent = await sending;
            restart.complete('restarted');
            gave = await across;
            restartingAfter = gateway.restarting;
          });

          test('then the message went to the next core, once.', () {
            expect(
              [
                for (final (method, params) in core.calls)
                  if (method == 'terminal.send') params,
              ],
              [
                {'terminal': 't1', 'text': 'hello'},
              ],
            );
          });

          test('then the send gives that core\'s answer, at turn 4.', () {
            expect(sent.turn, 4);
          });

          test('then it says it restarts until the restart ended.', () {
            expect([restarting, restartingAfter], [true, false]);
          });

          test('then it gives what the restart gave.', () {
            expect(gave, 'restarted');
          });
        },
      );

      test(
        'when t1 is attached to, and the next core comes up, '
        'then the viewer attaches to t1 on that core.',
        () async {
          core.onCall = (method, params) => method == 'terminal.attach'
              ? attachResult(2, demoRecord('t1'))
              : throw FakeHcError('unknown_method', method);

          final attaching = gateway.attach('t1');
          await core.restart(seq: 0, terminals: [demoRecord('t1')]);
          final viewer = await attaching;

          expect(viewer.terminal.address, 't1');
        },
      );

      test(
        'when the restart fails, a message is sent to t1, and the core comes up, '
        'then the restart\'s error comes, and the message goes to that core.',
        () async {
          core.onCall = (method, params) => {'turn': 4};

          restart.completeError(StateError('no network'));
          final sending = gateway.send('t1', 'hello');
          await core.restart(seq: 0, terminals: [demoRecord('t1')]);
          final error = await _errorOf(across);
          await sending;

          expect(
            [
              '$error',
              core.calls.where((call) => call.$1 == 'terminal.send').length,
            ],
            ['Bad state: no network', 1],
          );
        },
      );

      test(
        'when a message is sent to t1, and the gateway stops, '
        'then the send fails, never sent.',
        () async {
          final sending = _errorOf(gateway.send('t1', 'hello'));
          await gateway.stop();
          final error = await sending;

          expect(
            error,
            isA<HcUnavailableException>().having((e) => e.sent, 'sent', false),
          );
        },
      );

      test(
        'when another restart is asked for, '
        'then it\'s refused, and never runs.',
        () async {
          var ran = false;

          final error = await _errorOf(
            gateway.acrossRestart(() async => ran = true),
          );

          expect([error, ran], [isStateError, false]);
        },
      );
    },
  );

  group(
    'Given a restart that ended with no core coming back, its calls held 100 ms after it,',
    () {
      late HcGateway gateway;

      setUp(() async {
        final core = await FakeHcCore.start();
        addTearDown(core.stop);
        gateway = await _connected(core);
        final restart = Completer<void>();
        final across = gateway.acrossRestart(
          () => restart.future,
          within: const Duration(milliseconds: 100),
        );
        across.ignore();
        await core.down();
        await until(() => !gateway.connected);
        restart.complete();
      });

      test(
        'when a message is sent to t1, and those 100 ms pass, '
        'then the send fails, never sent.',
        () async {
          final error = await _errorOf(gateway.send('t1', 'hello'));

          expect(
            error,
            isA<HcUnavailableException>().having((e) => e.sent, 'sent', false),
          );
        },
      );
    },
  );

  group('Given a restart under way whose core still answers,', () {
    late FakeHcCore core;
    late HcGateway gateway;

    setUp(() async {
      core = await FakeHcCore.start();
      addTearDown(core.stop);
      gateway = await _connected(core);
      final restart = Completer<void>();
      addTearDown(restart.complete);
      gateway.acrossRestart(() => restart.future).ignore();
    });

    test(
      'when a program is run, the core refuses it as it\'s stopping or restarting, and the next core comes up, '
      'then the program runs on the next core.',
      () async {
        final refused = Completer<void>();
        core.onCall = (method, params) {
          if (!refused.isCompleted) {
            refused.complete();
            throw FakeHcError(
              'unavailable',
              'no holder: the core is stopping or restarting',
            );
          }
          return demoRecord('t2');
        };

        final running = gateway.run(argv: ['claude']);
        await refused.future;
        await core.restart(seq: 0, terminals: const []);
        final terminal = await running;

        expect(
          [
            terminal.address,
            core.calls.where((call) => call.$1 == 'terminal.run').length,
          ],
          ['t2', 2],
        );
      },
    );

    test(
      'when a program is run, and the core says it may already have run, '
      'then it fails as sent, and the program is never run again.',
      () async {
        core.onCall = (method, params) => throw FakeHcError(
          'unavailable',
          'registry persistence timed out; the operation may already have completed',
        );

        final error = await _errorOf(gateway.run(argv: ['claude']));

        expect(
          [
            error,
            core.calls.where((call) => call.$1 == 'terminal.run').length,
          ],
          [
            isA<HcUnavailableException>().having((e) => e.sent, 'sent', true),
            1,
          ],
        );
      },
    );

    test(
      'when a message is sent to t1, the core goes before it answers, and the next one comes up, '
      'then the send fails as sent, and the next core never gets it.',
      () async {
        final asked = Completer<void>();
        core.onCall = (method, params) {
          if (method == 'terminal.send') asked.complete();
          return FakeHcCore.noReply;
        };

        final sending = _errorOf(gateway.send('t1', 'hello'));
        await asked.future;
        final back = next<HcResync>(gateway);
        await core.restart(seq: 0, terminals: [demoRecord('t1')]);
        final error = await sending;
        await back;

        expect(
          [
            error,
            core.calls.where((call) => call.$1 == 'terminal.send').length,
          ],
          [
            isA<HcUnavailableException>().having((e) => e.sent, 'sent', true),
            1,
          ],
        );
      },
    );
  });

  group('Given a gateway whose core went, with no restart under way,', () {
    late HcGateway gateway;

    setUp(() async {
      final core = await FakeHcCore.start();
      addTearDown(core.stop);
      gateway = await _connected(core);
      await core.down();
      await until(() => !gateway.connected);
    });

    test(
      'when a message is sent to t1, '
      'then the send fails, never sent, with the gateway still disconnected.',
      () async {
        final error = await _errorOf(gateway.send('t1', 'hello'));

        expect(
          [error, gateway.connected],
          [
            isA<HcUnavailableException>().having((e) => e.sent, 'sent', false),
            false,
          ],
        );
      },
    );
  });

  group('Given a gateway connected to a core, with no restart under way,', () {
    late FakeHcCore core;
    late HcGateway gateway;

    setUp(() async {
      core = await FakeHcCore.start();
      addTearDown(core.stop);
      gateway = await _connected(core);
    });

    test(
      'when a program is run, and the core refuses it as it\'s stopping, '
      'then that error comes, and the program is never run again.',
      () async {
        core.onCall = (method, params) =>
            throw FakeHcError('unavailable', 'the core is stopping');

        final error = await _errorOf(gateway.run(argv: ['claude']));

        expect(
          [
            error,
            core.calls.where((call) => call.$1 == 'terminal.run').length,
          ],
          [
            isA<HcException>().having((e) => e.kind, 'kind', 'unavailable'),
            1,
          ],
        );
      },
    );
  });
}

/// A gateway through its first resync with [core], retrying within 40 ms
/// (mechanics only).
Future<HcGateway> _connected(FakeHcCore core) async {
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

/// What [call] fails with; fails itself when it doesn't.
Future<Object> _errorOf(Future<Object?> call) async {
  try {
    await call;
  } on Object catch (error) {
    return error;
  }
  fail('it didn\'t fail');
}
