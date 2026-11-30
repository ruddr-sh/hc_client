@Tags(['hc'])
@Timeout(Duration(minutes: 2))
library;

import 'dart:io';

import 'package:hc_client/testing.dart';
import 'package:test/test.dart';

/// Starts and stops real hc cores of the test's own: `dart test -P hc`.
void main() {
  group('Given a scratch core,', () {
    group('when it stops,', () {
      late int pid;
      late String home;
      late String socket;

      setUpAll(() async {
        final core = await ScratchCore.start();
        pid = core.pid!;
        addTearDown(() => killIfRunning(pid));
        home = core.home;
        socket = core.socketPath;
        await core.stop();
      });

      test('then its core has ended.', () {
        expect(running(pid), isFalse);
      });

      test('then its folders and socket are gone.', () {
        expect(Directory(home).existsSync(), isFalse);
        expect(File(socket).existsSync(), isFalse);
      });
    });
  });

  group('Given a scratch core that never answers, held by SIGSTOP,', () {
    group('when it stops,', () {
      late int pid;
      late String home;
      late Duration took;

      setUpAll(() async {
        final core = await ScratchCore.start();
        pid = core.pid!;
        addTearDown(() => killIfRunning(pid));
        home = core.home;
        Process.killPid(pid, ProcessSignal.sigstop);
        final clock = Stopwatch()..start();
        await core.stop();
        took = clock.elapsed;
      });

      test('then its core was killed, after its 10 seconds.', () {
        expect(running(pid), isFalse);
        expect(took, greaterThanOrEqualTo(const Duration(seconds: 10)));
        expect(took, lessThan(const Duration(seconds: 20)));
      });

      test('then its folders are gone.', () {
        expect(Directory(home).existsSync(), isFalse);
      });
    });
  });

  group('Given temporary folders so long that a core\'s sockets in them would '
      'take', () {
    // `sun_path` less its NUL.
    final limit = Platform.isMacOS ? 103 : 107;

    for (final length in [103, 104, 107, 108]) {
      group('$length bytes, when a scratch core starts in one,', () {
        late Directory folder;
        late ScratchCore core;

        setUpAll(() async {
          folder = longTemp(length);
          addTearDown(() => folder.delete(recursive: true));
          core = await IOOverrides.runZoned(
            ScratchCore.start,
            getSystemTempDirectory: () => folder,
          );
          addTearDown(core.stop);
        });

        test('then it listens on its socket.', () {
          expect(File(core.socketPath).existsSync(), isTrue);
        });

        test('then its sockets are in that folder only if they fit this '
            'system\'s $limit bytes.', () {
          expect(core.socketPath.startsWith(folder.path), length <= limit);
        });
      });
    }
  });
}

/// A new temporary folder where a scratch core's sockets take [length]
/// bytes: its root is `<folder>/hc.<random>`, and the longest socket
/// `<root>/r/herdr-core/s.holder.<8 hex>.sock`.
Directory longTemp(int length) {
  final probe = Directory('/tmp').createTempSync('hc.');
  final random = probe.path.length - '/tmp/hc.'.length;
  probe.deleteSync();
  const after = '/r/herdr-core/s.holder.01234567.sock';
  // `/tmp/l.<pad><random>/hc.<random>` and [after].
  final pad = length - after.length - '/tmp/l.'.length - '/hc.'.length;
  return Directory('/tmp').createTempSync('l.${'p' * (pad - 2 * random)}');
}

/// Whether [pid] is still a process.
bool running(int pid) => Process.runSync('kill', ['-0', '$pid']).exitCode == 0;

/// Kills [pid] if a failed test left it running.
void killIfRunning(int pid) {
  if (running(pid)) Process.killPid(pid, ProcessSignal.sigkill);
}
