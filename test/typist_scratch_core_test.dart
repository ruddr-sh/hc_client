@Tags(['hc'])
@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:convert';

import 'package:hc_client/hc_client.dart';
import 'package:hc_client/testing.dart';
import 'package:test/test.dart';

import 'support/records.dart';
import 'support/viewers.dart';
import 'support/waits.dart';

/// Types into programs of a real hc core of the test's own, a paste and its
/// Enter apart: `dart test -P hc`. hc takes a typist's words as what a
/// terminal answers by itself, so the day it narrows what it lets through
/// that way, the first group says so.
void main() {
  late ScratchCore core;
  late HcGateway gateway;

  setUpAll(() async {
    core = await ScratchCore.start();
    addTearDown(core.stop);
    gateway = HcGateway(socketPath: core.socketPath, filter: demo);
    addTearDown(gateway.stop);
    gateway.start();
    await gateway.firstTry;
  });

  /// A program that says [modes], then "ready", and shows as hex the first
  /// [count] bytes it reads, once it read them all.
  Future<String> reads(int count, {required String modes}) async {
    final terminal = await gateway.run(
      argv: [
        'sh',
        '-c',
        "stty raw -echo; printf '$modes'ready; "
            "head -c $count | od -An -v -tx1 -w$count; printf done; sleep 60",
      ],
      cwd: core.home,
      labels: demo,
    );
    await untilRead(gateway, terminal.address, 'ready');
    return terminal.address;
  }

  /// [text] as [reads]' program shows it.
  String hex(String text) => [
    for (final byte in utf8.encode(text))
      byte.toRadixString(16).padLeft(2, '0'),
  ].join(' ');

  test(
    'Given a program that asks for bracketed paste, '
    'when a typist pastes two lines and presses Enter, '
    'then the program reads the paste between its marks, then Enter.',
    () async {
      const pasted = '\x1b[200~um só\nteste 🚀\x1b[201~';
      final address = await reads(
        utf8.encode(pasted).length + 1,
        modes: r'\033[?2004h',
      );

      final typist = await gateway.typist(address);
      typist
        ..paste('um só\nteste 🚀')
        ..enter();
      final took = await untilDone(typist.close(), 'hc to let the typist go');
      await untilRead(gateway, address, 'done');

      final screen = (await gateway.read(address, lines: 0)).text;
      expect([took, screen], [true, contains(hex('$pasted\r'))]);
    },
  );

  test('Given a program that never asked for bracketed paste, '
      'when a typist pastes "ls" and presses Enter, '
      'then the program reads "ls", then Enter.', () async {
    final address = await reads(3, modes: '');

    final typist = await gateway.typist(address);
    typist
      ..paste('ls')
      ..enter();
    await typist.close();
    await untilRead(gateway, address, 'done');

    final screen = (await gateway.read(address, lines: 0)).text;
    expect(screen, contains(hex('ls\r')));
  });

  group(
    'Given a terminal a person sizes at 100 × 30, and one who watches it,',
    () {
      late String address;
      late HcViewer person;
      late Watched watched;

      setUpAll(() async {
        address = await reads(3, modes: '');
        person = await gateway.attach(address, size: (cols: 100, rows: 30));
        watched = Watched(await gateway.attach(address));
        await watched.untilOutputHas('ready');
      });

      tearDownAll(() => person.close());

      group(
        'when a typist types into it, and a key is pressed right after,',
        () {
          late Duration waited;

          setUpAll(() async {
            final typist = await gateway.typist(address);
            typist
              ..paste('l')
              ..enter();
            await typist.close();
            final watch = Stopwatch()..start();
            await gateway.keys(address, const ['s']);
            waited = watch.elapsed;
            await watched.untilOutputHas('done');
          });

          test('then the terminal kept the person\'s size throughout.', () {
            expect(watched.events.whereType<HcResize>(), [
              const HcResize(100, 30),
            ]);
          });

          test(
            'then the key waited for no pause, as one after a person\'s typing waits 3 s for.',
            () {
              expect(waited, lessThan(const Duration(seconds: 3)));
            },
          );
        },
      );
    },
  );

  group('Given a terminal no person sizes, and one who watches it,', () {
    late String address;
    late Watched watched;
    late HcResize size;

    setUpAll(() async {
      address = await reads(3, modes: '');
      watched = Watched(await gateway.attach(address));
      await watched.untilOutputHas('ready');
      size = watched.events.whereType<HcResize>().single;
    });

    test('when a typist types into it, '
        'then the terminal keeps the size it had.', () async {
      final typist = await gateway.typist(address);
      typist
        ..paste('ls')
        ..enter();
      await typist.close();
      await watched.untilOutputHas('done');

      expect(watched.events.whereType<HcResize>(), [size]);
    });
  });

  group('Given a program at work on a real core,', () {
    late String address;

    setUpAll(() async {
      address = await reads(4, modes: r'\033]7501;app=demo:state=working\a');
      await until(
        () => gateway.terminals[address]?.status?.state == 'working',
        what: 'hc to hear it works',
      );
    });

    group('when it\'s sent "no" only if idle, then typed "yes" and Enter,', () {
      late Object refusal;
      late String screen;

      setUpAll(() async {
        refusal = await gateway
            .send(address, 'no', onlyIf: 'idle')
            .then<Object>((sent) => sent, onError: (Object error) => error);
        final typist = await gateway.typist(address);
        typist
          ..paste('yes')
          ..enter();
        await typist.close();
        await untilRead(gateway, address, 'done');
        screen = (await gateway.read(address, lines: 0)).text;
      });

      test('then hc refused the first for its status.', () {
        expect(
          refusal,
          isA<HcException>().having(
            (error) => error.kind,
            'kind',
            'status_mismatch',
          ),
        );
      });

      test('then the program read "yes" and Enter alone.', () {
        expect(screen, contains(hex('yes\r')));
      });
    });
  });

  test('Given a terminal that has finished, '
      'when a typist is asked for, '
      'then hc refuses it as finished.', () async {
    final address = await reads(3, modes: '');
    await gateway.kill(address);

    await expectLater(
      gateway.typist(address),
      throwsA(
        isA<HcException>().having((error) => error.kind, 'kind', 'finished'),
      ),
    );
  });
}

/// Waits until [address]'s screen shows [text].
Future<void> untilRead(HcGateway gateway, String address, String text) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (!(await gateway.read(address, lines: 0)).text.contains(text)) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('waited for "$text" on $address');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
