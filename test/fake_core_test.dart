import 'package:hc_client/hc_client.dart';
import 'package:hc_client/testing.dart';
import 'package:test/test.dart';

import 'support/records.dart';
import 'support/waits.dart';

void main() {
  late FakeHcCore core;

  setUp(() async {
    core = await FakeHcCore.start();
    addTearDown(core.stop);
  });

  group('Given a core at seq 7 sending its heartbeat every 20 ms,', () {
    setUp(() {
      core
        ..seq = 7
        ..heartbeat = const Duration(milliseconds: 20);
    });

    test(
      'when a connection subscribes, '
      "then the first notification after the snapshot is hc's heartbeat at seq 7.",
      () async {
        final connection = await HcConnection.open(core.socketPath);
        addTearDown(connection.close);

        final subscription = await connection.subscribe(demo);
        final first = await untilDone(
          subscription.notifications.first,
          'the first notification',
        );

        expect(first, isA<HcHeartbeat>().having((beat) => beat.seq, 'seq', 7));
      },
    );

    test(
      'when a subscriber that had its heartbeat is dropped, '
      'then the core sends it no more.',
      () async {
        final subscriber = core.nextSubscriber();
        final connection = await HcConnection.open(core.socketPath);
        addTearDown(connection.close);
        await connection.subscribe(demo);
        final client = await subscriber;
        await until(() => client.heartbeats > 0, what: 'a first heartbeat');

        client.drop();
        final sent = client.heartbeats;
        await Future<void>.delayed(const Duration(milliseconds: 100));

        expect(client.heartbeats, sent);
      },
    );

    test(
      'when a connection subscribes and the core holds its reply for 100 ms, '
      'then the core sends it no heartbeat.',
      () async {
        core.holdSubscribeReply = true;
        final subscriber = core.nextSubscriber();
        final connection = await HcConnection.open(core.socketPath);
        addTearDown(connection.close);
        connection.subscribe(demo).ignore();
        final client = await subscriber;

        await Future<void>.delayed(const Duration(milliseconds: 100));

        expect(client.heartbeats, 0);
      },
    );
  });
}
