import 'package:hc_client/hc_client.dart';
import 'package:hc_client/testing.dart';
import 'package:test/test.dart';

import 'support/records.dart';

/// The answers in which hc says it may have done a call, in its own words of
/// each version: they aren't refusals, so none invites the same call again.
void main() {
  group('Given a gateway connected to a core,', () {
    late FakeHcCore core;
    late HcGateway gateway;

    setUp(() async {
      core = await FakeHcCore.start();
      addTearDown(core.stop);
      core.terminals = [demoRecord('t1')];
      gateway = HcGateway(socketPath: core.socketPath, filter: demo);
      addTearDown(gateway.stop);
      gateway.start();
      await gateway.firstTry;
    });

    /// What [call] fails with when the core answers [kind] and [message].
    Future<Object> failure(
      Future<Object?> Function() call, {
      required String kind,
      required String message,
    }) async {
      core.onCall = (_, _) => throw FakeHcError(kind, message);
      return call().then<Object>(
        (_) => fail('the call went through'),
        onError: (Object error) => error,
      );
    }

    final unknown = isA<HcUnavailableException>().having(
      (e) => e.sent,
      'sent',
      true,
    );

    test(
      'when a message is sent to t1, and saving the core\'s terminals takes too long, '
      'then whether it went is unknown.',
      () async {
        final error = await failure(
          () => gateway.send('t1', 'hello'),
          kind: 'unavailable',
          message:
              'registry persistence timed out; the operation may already have completed',
        );

        expect(error, unknown);
      },
    );

    test(
      'when t1 is labelled, and the core can\'t save its terminals on a full disk, '
      'then whether it was labelled is unknown.',
      () async {
        final error = await failure(
          () => gateway.label('t1', {'app': 'demo'}),
          kind: 'unavailable',
          message:
              'cannot save terminals: No space left on device (os error 28); the operation may already have completed',
        );

        expect(error, unknown);
      },
    );

    test(
      'when a message is sent to t1, and a full disk ended what saves the core\'s terminals, '
      'then whether it went is unknown.',
      () async {
        final error = await failure(
          () => gateway.send('t1', 'hello'),
          kind: 'internal',
          message: 'cannot save terminals: registry writer stopped',
        );

        expect(error, unknown);
      },
    );

    test(
      'when a message is sent to t1 on another machine, and the line to it drops, '
      'then whether it went is unknown.',
      () async {
        final error = await failure(
          () => gateway.send('box/t1', 'hello'),
          kind: 'unavailable',
          message: 'lost the line to box during the call',
        );

        expect(error, unknown);
      },
    );

    test(
      'when a message is sent to t1 on another machine, and that machine doesn\'t answer, '
      'then whether it went is unknown.',
      () async {
        final error = await failure(
          () => gateway.send('box/t1', 'hello'),
          kind: 'unavailable',
          message: "box didn't answer within 30 s",
        );

        expect(error, unknown);
      },
    );

    test(
      'when a command is run with machine.exec, and the core stops meanwhile, '
      'then what the command did is unknown.',
      () async {
        final error = await failure(
          () => gateway.call('machine.exec', {
            'argv': ['make'],
          }),
          kind: 'unavailable',
          message: 'the core stopped during the exec',
        );

        expect(error, unknown);
      },
    );

    test(
      'when a message is sent to t1, and the core refuses it as t1 is still starting, '
      'then the send fails with hc\'s own error.',
      () async {
        final error = await failure(
          () => gateway.send('t1', 'hello'),
          kind: 'unavailable',
          message: 't1 is still starting: its output has not settled',
        );

        expect(error, isA<HcException>());
      },
    );

    test(
      'when t1 is read, and saving the core\'s terminals takes too long, '
      'then the read fails with hc\'s own error, as it only looked.',
      () async {
        final error = await failure(
          () => gateway.read('t1'),
          kind: 'unavailable',
          message:
              'registry persistence timed out; the operation may already have completed',
        );

        expect(error, isA<HcException>());
      },
    );

    test(
      'when t1 on another machine is waited for, and that machine doesn\'t answer, '
      'then the wait fails with hc\'s own error, as it only looked.',
      () async {
        final error = await failure(
          () => gateway.call('terminal.wait', {'terminal': 'box/t1'}),
          kind: 'unavailable',
          message: "box didn't answer within 30 s",
        );

        expect(error, isA<HcException>());
      },
    );
  });
}
