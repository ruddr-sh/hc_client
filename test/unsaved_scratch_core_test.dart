@Tags(['hc'])
@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:hc_client/hc_client.dart';
import 'package:hc_client/testing.dart';
import 'package:test/test.dart';

import 'support/records.dart';
import 'support/viewers.dart';
import 'support/waits.dart';

/// A real hc core of the test's own whose disk takes no save:
/// `dart test -P hc`. hc has no kind for "I may have done it", so it's read
/// by its words: the day hc changes them, this says so.
void main() {
  group(
    'Given a program that echoes what it reads, on a core whose disk hangs,',
    () {
      late HcGateway gateway;
      late String address;
      late Watched watched;

      setUpAll(() async {
        final core = await ScratchCore.start();
        addTearDown(core.stop);
        gateway = HcGateway(socketPath: core.socketPath, filter: demo);
        addTearDown(gateway.stop);
        gateway.start();
        await gateway.firstTry;
        final terminal = await gateway.run(
          argv: ['sh', '-c', 'stty -echo; echo ready; cat'],
          cwd: core.home,
          labels: demo,
        );
        address = terminal.address;
        watched = Watched(await gateway.attach(address));
        await watched.untilOutputHas('ready');
        final release = await _hangSaves(core);
        addTearDown(release);
      });

      group('when a message is sent to it and it is labelled, each once,', () {
        late List<Object> errors;
        late Object readError;
        late String seen;

        setUpAll(() async {
          // The label is what hc has to save; what comes after waits for it.
          final labelling = _errorOf(gateway.label(address, {'demo.a': 'b'}));
          final sending = _errorOf(gateway.send(address, 'hello'));
          await watched.untilOutputHas('hello');
          final reading = _errorOf(gateway.read(address));
          errors = [await labelling, await sending];
          readError = await reading;
          seen = watched.text;
        });

        test('then whether hc did either is unknown.', () {
          expect(
            errors,
            everyElement(
              isA<HcUnavailableException>()
                  .having((e) => e.sent, 'sent', true)
                  .having((e) => e.message, 'message', contains('may already')),
            ),
          );
        });

        test('then the program read the message, once.', () {
          expect('hello'.allMatches(seen), hasLength(1));
        });

        test(
          'then reading it fails with hc\'s own error, as it only looked.',
          () {
            expect(readError, isA<HcException>());
          },
        );
      });
    },
  );
}

/// Makes [core]'s next save hang, as on a disk that doesn't answer: hc
/// writes a temporary file beside its terminals, and opening a pipe to write
/// waits for a reader. The function it gives lets it go.
Future<Future<void> Function()> _hangSaves(ScratchCore core) async {
  final saved = Directory(core.home).parent
      .listSync(recursive: true)
      .firstWhere((entry) => entry.path.endsWith('/terminals.json'));
  final pipe = '${saved.parent.path}/terminals.tmp';
  await until(() => !File(pipe).existsSync(), what: 'the last save to end');
  final made = await Process.run('mkfifo', [pipe]);
  if (made.exitCode != 0) throw StateError('no pipe: ${made.stderr}');
  return () async {
    final aside = await File(pipe).rename('$pipe.aside');
    await Process.run('timeout', ['5', 'cat', aside.path]);
  };
}

Future<Object> _errorOf(Future<Object?> call) => call.then<Object>(
  (_) => fail('the call went through'),
  onError: (Object error) => error,
);
