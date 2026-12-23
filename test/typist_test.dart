import 'dart:async';
import 'dart:convert';

import 'package:hc_client/hc_client.dart';
import 'package:hc_client/testing.dart';
import 'package:test/test.dart';

import 'support/records.dart';
import 'support/viewers.dart';
import 'support/waits.dart';

/// A typist types a paste and its Enter apart (HcTypist), as automatic
/// input; a stand-in core tells what it sent. typist_scratch_core_test.dart
/// holds it to a real one.
void main() {
  late FakeHcCore core;
  late HcGateway gateway;
  late FakeHcClient client;

  /// What the core answers an attach to t1 with, on channel 2.
  late Map<String, Object?> answer;
  var seq = 0;

  setUp(() async {
    core = await FakeHcCore.start();
    addTearDown(core.stop);
    core.terminals = [demoRecord('t1')];
    answer = attachResult(2, demoRecord('t1'), resizeNotifications: false);
    core.onCall = (method, params) => method == 'terminal.attach'
        ? answer
        : throw FakeHcError('unknown_method', method);
    gateway = HcGateway(
      socketPath: core.socketPath,
      filter: demo,
      minBackoff: const Duration(milliseconds: 10),
      maxBackoff: const Duration(milliseconds: 40),
    );
    addTearDown(gateway.stop);
    final subscribed = core.nextSubscriber();
    final resynced = next<HcResync>(gateway);
    gateway.start();
    client = await subscribed;
    await resynced;
  });

  /// Pushes [frames], then a label on t1, and waits for the gateway to see
  /// the label: every frame before it was read by then.
  Future<void> pushAndSettle(List<HcFrame> frames) async {
    seq++;
    final marked = next<HcChanged>(
      gateway,
      (change) => change.terminal.labels['demo.mark'] == '$seq',
    );
    client.pushFrames(frames);
    client.pushLine(
      event(seq, 'labels', 't1', {
        'labels': {...demo, 'demo.mark': '$seq'},
      }),
    );
    await marked;
  }

  /// What the client typed on channel 2, frame by frame.
  List<String> typed() => [
    for (final frame in client.typed[2] ?? const <List<int>>[])
      utf8.decode(frame),
  ];

  group('Given a terminal whose program asks for bracketed paste,', () {
    const paint = '\x18\x1b[?2004lwords\x1b[?2004h\x1b[?9001l';

    setUp(() {
      core.afterReply['terminal.attach'] = [outputFrame(2, paint)];
    });

    group(
      'when a typist pastes "a", a line break and "é", presses Enter and closes,',
      () {
        late bool took;

        setUp(() async {
          final typist = await gateway.typist('t1', caller: 't9');
          typist
            ..paste('a\né')
            ..enter();
          took = await untilDone(typist.close(), 'hc to let the typist go');
        });

        test(
          'then it attached as a viewer that came back, with no size to give.',
          () {
            final (method, params) = core.calls.last;
            expect(method, 'terminal.attach');
            expect(params, {
              'terminal': 't1',
              'observe': false,
              'resumed': true,
              'cols': 0,
              'rows': 0,
              'caller': 't9',
            });
          },
        );

        test('then hc got the paste between its marks, then Enter apart.', () {
          expect(typed(), ['\x1b[200~a\né\x1b[201~', '\r']);
        });

        test('then it typed nothing as a person.', () {
          expect(client.inputs, isEmpty);
        });

        test('then it credited the paint.', () {
          expect(client.credits[2], paint.length);
        });

        test('then closing tells hc took it all.', () {
          expect(took, isTrue);
        });
      },
    );

    test('when a typist pastes a text that holds the mark a paste ends with, '
        'then that mark is left out, so the text stays one paste.', () async {
      final typist = await gateway.typist('t1');

      typist.paste('one\x1b[201~two');
      await typist.close();

      expect(typed(), ['\x1b[200~onetwo\x1b[201~']);
    });

    test('when a typist pastes an empty text, '
        'then hc gets nothing.', () async {
      final typist = await gateway.typist('t1');

      typist.paste('');
      await typist.close();

      expect(typed(), isEmpty);
    });

    test('when it turns it off in output cut in the middle of the sequence, '
        'and a typist attached before then pastes "ls", '
        'then hc gets "ls" with no marks.', () async {
      final typist = await gateway.typist('t1');

      await pushAndSettle([
        outputFrame(2, 'more\x1b[?25l\x1b[?20'),
        outputFrame(2, '04l'),
      ]);
      typist.paste('ls');
      await typist.close();

      expect(typed(), ['ls']);
    });

    group(
      'when the program ends, and its typist then pastes, presses Enter and closes,',
      () {
        late HcTypist typist;
        late bool took;

        setUp(() async {
          typist = await gateway.typist('t1');
          await pushAndSettle([
            closeFrame(2, {'reason': 'exited'}),
          ]);
          typist
            ..paste('ls')
            ..enter();
          took = await untilDone(typist.close(), 'the typist to close');
        });

        test('then hc got nothing.', () {
          expect(typed(), isEmpty);
        });

        test('then the typist has ended, and hc didn\'t say it took it.', () {
          expect((typist.ended, took), (true, false));
        });
      },
    );

    test('when the program ends as a typist that pressed Enter closes, '
        'then closing doesn\'t say hc took it.', () async {
      core.echoClose = false;
      final typist = await gateway.typist('t1');

      typist.enter();
      final took = typist.close();
      client.pushFrames([
        closeFrame(2, {'reason': 'exited'}),
      ]);

      expect(await untilDone(took, 'the typist to close'), isFalse);
    });

    test('when the connection goes as a typist that pressed Enter closes, '
        'then closing doesn\'t say hc took it.', () async {
      core.echoClose = false;
      final typist = await gateway.typist('t1');

      typist.enter();
      final took = typist.close();
      client.drop();

      expect(await untilDone(took, 'the typist to close'), isFalse);
    });

    test('when a typist closed, and it then pastes and presses Enter, '
        'then hc gets nothing.', () async {
      final typist = await gateway.typist('t1');

      await typist.close();
      typist
        ..paste('ls')
        ..enter();
      await gateway.list();

      expect(typed(), isEmpty);
    });
  });

  test('Given a terminal whose program never asked for bracketed paste, '
      'when a typist pastes two lines, '
      'then hc gets them as they are.', () async {
    core.afterReply['terminal.attach'] = [
      outputFrame(2, '\x18\x1b[?2004lwords\x1b[?9001l'),
    ];
    final typist = await gateway.typist('t1');

    typist.paste('a\nb');
    await typist.close();

    expect(typed(), ['a\nb']);
  });

  group(
    'Given a core whose paint comes in two pieces, the paste mode in the second,',
    () {
      setUp(() {
        core.afterReply['terminal.attach'] = [
          outputFrame(2, '\x18\x1b[?2004lwo'),
        ];
      });

      test('when the first alone came, '
          'then the typist isn\'t given yet, nor until the second.', () async {
        HcTypist? given;
        final giving = gateway.typist('t1').then((typist) => given = typist);

        await until(
          () => core.calls.any((call) => call.$1 == 'terminal.attach'),
          what: 'the attach',
        );
        await pushAndSettle([outputFrame(2, 'r')]);
        final early = given;
        await pushAndSettle([outputFrame(2, 'ds\x1b[?2004h\x1b[?9001l')]);
        final typist = await untilDone(giving, 'the typist');
        typist.paste('ls');
        await typist.close();

        expect(
          [early, typed()],
          [
            null,
            ['\x1b[200~ls\x1b[201~'],
          ],
        );
      });

      group('when the second never comes,', () {
        late Object error;

        setUp(() async {
          error = await gateway
              .typist('t1', within: const Duration(milliseconds: 200))
              .then<Object>((typist) => typist, onError: (Object e) => e);
          await until(() => client.closes.isNotEmpty, what: 'its CLOSE');
        });

        test('then it fails as a core that broke the protocol.', () {
          expect(error, isA<HcProtocolException>());
        });

        test('then it let the terminal go, with nothing typed.', () {
          expect(
            [client.closes, typed()],
            [
              [2],
              isEmpty,
            ],
          );
        });
      });
    },
  );

  test(
    'Given a core that takes no automatic input into t1, '
    'when a typist is asked for, '
    'then it fails as a core that broke the protocol, and lets go.',
    () async {
      answer = attachResult(2, demoRecord('t1'), automaticInput: false);

      await expectLater(
        gateway.typist('t1'),
        throwsA(isA<HcProtocolException>()),
      );
      await until(() => client.closes.isNotEmpty, what: 'its CLOSE');
      expect(client.closes, [2]);
    },
  );

  test('Given a core that refuses t1 as finished, '
      'when a typist is asked for, '
      'then it fails with that refusal.', () async {
    core.onCall = (method, params) =>
        throw FakeHcError('finished', 't1 has finished');

    await expectLater(
      gateway.typist('t1'),
      throwsA(
        isA<HcException>().having((error) => error.kind, 'kind', 'finished'),
      ),
    );
  });

  test('Given a gateway not connected, '
      'when a typist is asked for, '
      'then it fails with HcUnavailableException, never sent.', () async {
    final idle = HcGateway(socketPath: core.socketPath);

    await expectLater(
      idle.typist('t1'),
      throwsA(
        isA<HcUnavailableException>().having(
          (error) => error.sent,
          'sent',
          isFalse,
        ),
      ),
    );
  });
}
