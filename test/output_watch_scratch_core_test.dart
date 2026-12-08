@Tags(['hc'])
@Timeout(Duration(minutes: 2))
library;

import 'package:hc_client/hc_client.dart';
import 'package:test/test.dart';

import 'package:hc_client/testing.dart';
import 'support/records.dart';
import 'support/waits.dart';

/// Watches real terminals' output on a core of the test's own:
/// `dart test -P hc`.
void main() {
  group('Given a gateway following a scratch core,', () {
    late ScratchCore core;
    late HcGateway gateway;

    setUpAll(() async {
      core = await ScratchCore.start();
      addTearDown(core.stop);
      gateway = HcGateway(socketPath: core.socketPath, filter: demo);
      addTearDown(gateway.stop);
      final resync = next<HcResync>(gateway);
      gateway.start();
      await resync;
    });

    group('when it watches a terminal that waits 1 s, prints for 2 s, '
        'waits 5 s and ends,', () {
      late List<(HcOutputChange, DateTime)> changes;

      setUpAll(() async {
        final terminal = await gateway.run(
          argv: [
            'sh',
            '-c',
            r'sleep 1; i=0; while [ $i -lt 20 ]; do echo $i; sleep 0.1; '
                r'i=$((i+1)); done; sleep 5',
          ],
          cwd: core.home,
          labels: demo,
        );
        final watch = gateway.watchOutput(
          terminal.address,
          quiet: const Duration(milliseconds: 500),
        );
        changes = [];
        watch.changes.listen((change) => changes.add((change, DateTime.now())));
        await untilDone(watch.done, 'the terminal to end');
      });

      test('then it reported the terminal printing, then quiet.', () {
        expect(
          [for (final (change, _) in changes) change.runtimeType],
          [
            HcPrinting,
            HcQuiet,
          ],
        );
      });

      test('then the last print it saw came late in the 2 s it printed, '
          'not with its first.', () {
        final printing = changes.first.$1 as HcPrinting;
        final quiet = changes.last.$1 as HcQuiet;

        expect(
          quiet.lastOutputMs - printing.atMs,
          greaterThanOrEqualTo(1000),
        );
      });

      test('then quiet came within twice its quiet time of that print, '
          'before the terminal ended.', () {
        final (quiet as HcQuiet, at) = changes.last;

        expect(
          at.millisecondsSinceEpoch - quiet.lastOutputMs,
          inInclusiveRange(500, 4000),
        );
      });
    });

    group('when it watches a terminal that prints nothing, for 3 s,', () {
      late HcOutputWatch watch;
      late List<HcOutputChange> changes;

      setUpAll(() async {
        final terminal = await gateway.run(
          argv: ['sh', '-c', 'sleep 300'],
          cwd: core.home,
          labels: demo,
        );
        watch = gateway.watchOutput(
          terminal.address,
          quiet: const Duration(milliseconds: 500),
        );
        changes = [];
        watch.changes.listen(changes.add);
        await Future<void>.delayed(const Duration(seconds: 3));
        await watch.cancel();
      });

      test('then it reported nothing.', () {
        expect(changes, isEmpty);
      });

      test('then it saw no print.', () {
        expect(watch.lastOutputMs, isNull);
      });
    });
  });
}
