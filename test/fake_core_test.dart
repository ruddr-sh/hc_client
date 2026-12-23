import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:hc_client/hc_client.dart';
import 'package:hc_client/testing.dart';
import 'package:test/test.dart';

import 'support/records.dart';
import 'support/temp.dart';
import 'support/viewers.dart';
import 'support/waits.dart';

void main() {
  group('Given a core at seq 7 sending its heartbeat every 20 ms,', () {
    late FakeHcCore core;

    setUp(() async {
      core = await FakeHcCore.start();
      addTearDown(core.stop);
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

  // `sun_path` less its NUL.
  final limit = Platform.isMacOS ? 103 : 107;

  group(
    'Given a core that answers an attach with a paint after it, on channel 5, and takes what is typed there only once let to,',
    () {
      late FakeHcCore core;
      late HcConnection connection;
      final typed = <String>[];
      late Completer<void> letTo;

      setUp(() async {
        typed.clear();
        letTo = Completer<void>();
        core = await FakeHcCore.start();
        addTearDown(core.stop);
        core
          ..onCall = ((method, params) => FakeHcReply(
            attachResult(5, demoRecord('t1')),
            after: [outputFrame(5, '\x1b[?2004h\x1b[?9001l')],
          ))
          ..onTyped = (channel, bytes) {
            typed.add('$channel ${utf8.decode(bytes)}');
            return letTo.future;
          };
        connection = await HcConnection.open(core.socketPath);
        addTearDown(connection.close);
      });

      test(
        'when a typist types "ls" there, '
        'then the core hears it typed on channel 5, as that paint has it typed.',
        () async {
          final typist = await connection.typist('t1');

          typist.paste('ls');
          await until(() => typed.isNotEmpty, what: 'the paste');

          expect(typed, ['5 \x1b[200~ls\x1b[201~']);
        },
      );

      test(
        'when a typist presses Enter and closes, '
        'then its close is answered only once the core let that Enter in.',
        () async {
          final typist = await connection.typist('t1');
          var closed = false;

          typist.enter();
          final closing = typist.close().then((_) => closed = true);
          await connection.call('terminal.get', const {});
          final before = closed;
          letTo.complete();
          await untilDone(closing, 'the close');

          expect([before, closed], [false, true]);
        },
      );
    },
  );

  group('Given a temporary folder where the core\'s socket would take one '
      'byte more than this system takes,', () {
    late Directory folder;

    setUpAll(() {
      folder = longTemp(limit + 1, tail: '/core.sock');
      addTearDown(() => folder.delete(recursive: true));
    });

    group('when a core starts in it,', () {
      late FakeHcCore core;

      setUpAll(() async {
        core = await IOOverrides.runZoned(
          FakeHcCore.start,
          getSystemTempDirectory: () => folder,
        );
        addTearDown(core.stop);
      });

      test('then it listens on its socket.', () {
        expect(
          FileSystemEntity.typeSync(core.socketPath),
          FileSystemEntityType.unixDomainSock,
        );
      });

      test('then its socket is in a short folder outside that one.', () {
        expect(core.socketPath.startsWith(folder.path), isFalse);
        expect(core.socketPath.length, lessThanOrEqualTo(limit));
      });
    });

    test('when a core starts in it and stops, '
        'then its short folder is gone.', () async {
      final core = await IOOverrides.runZoned(
        FakeHcCore.start,
        getSystemTempDirectory: () => folder,
      );
      final socketFolder = File(core.socketPath).parent;

      await core.stop();

      expect(socketFolder.existsSync(), isFalse);
    });
  });

  test('Given a temporary folder where the core\'s socket would take just '
      'what this system takes, '
      'when a core starts in it, '
      'then its socket is in that folder.', () async {
    final folder = longTemp(limit, tail: '/core.sock');
    addTearDown(() => folder.delete(recursive: true));

    final core = await IOOverrides.runZoned(
      FakeHcCore.start,
      getSystemTempDirectory: () => folder,
    );
    addTearDown(core.stop);

    expect(core.socketPath.startsWith(folder.path), isTrue);
    expect(core.socketPath.length, limit);
  });
}
