import 'dart:io';

import 'package:hc_client/hc_client.dart';
import 'package:hc_client/src/socket_path.dart' show socketPathIn;
import 'package:test/test.dart';

void main() {
  test(
    'Given an environment with only XDG_RUNTIME_DIR, '
    'when the hc socket is resolved, '
    'then it is the default session\'s socket there.',
    () {
      final path = hcSocketPath({'XDG_RUNTIME_DIR': '/run/user/1000'});

      expect(path, '/run/user/1000/herdr-core/default.sock');
    },
  );

  test(
    'Given an environment with XDG_RUNTIME_DIR and HC_SESSION, '
    'when the hc socket is resolved, '
    'then it is that session\'s socket there.',
    () {
      final path = hcSocketPath({
        'XDG_RUNTIME_DIR': '/run/user/1000',
        'HC_SESSION': 'work',
      });

      expect(path, '/run/user/1000/herdr-core/work.sock');
    },
  );

  test(
    'Given an environment with HC_SOCKET, XDG_RUNTIME_DIR and HC_SESSION, '
    'when the hc socket is resolved, '
    'then it is HC_SOCKET.',
    () {
      final path = hcSocketPath({
        'HC_SOCKET': '/srv/hc.sock',
        'XDG_RUNTIME_DIR': '/run/user/1000',
        'HC_SESSION': 'work',
      });

      expect(path, '/srv/hc.sock');
    },
  );

  group('Given a login with a runtime folder of its own, '
      '/run/user/1000,', () {
    String? login() => '/run/user/1000';

    test('when the environment sets XDG_RUNTIME_DIR, '
        'then the socket is there, not in the login\'s.', () {
      final path = socketPathIn({
        'XDG_RUNTIME_DIR': '/tmp/run',
        'XDG_STATE_HOME': '/state',
      }, loginRuntime: login);

      expect(path, '/tmp/run/herdr-core/default.sock');
    });

    test('when the environment has no XDG_RUNTIME_DIR, '
        'then the socket is in the login\'s runtime folder, not the '
        'state.', () {
      final path = socketPathIn({
        'XDG_STATE_HOME': '/state',
        'HOME': '/home/me',
        'HC_SESSION': 'work',
      }, loginRuntime: login);

      expect(path, '/run/user/1000/herdr-core/work.sock');
    });
  });

  group('Given a login with no runtime folder, as on macOS,', () {
    String? none() => null;

    test('when the environment has XDG_STATE_HOME, HOME and HC_SESSION, '
        'then the socket is in that session\'s state, under '
        'XDG_STATE_HOME.', () {
      final path = socketPathIn({
        'XDG_STATE_HOME': '/state',
        'HOME': '/Users/me',
        'HC_SESSION': 'work',
      }, loginRuntime: none);

      expect(path, '/state/herdr-core/work/work.sock');
    });

    test('when the environment has only HOME, '
        'then the socket is in the default session\'s state, under '
        'HOME.', () {
      final path = socketPathIn({'HOME': '/Users/me'}, loginRuntime: none);

      expect(path, '/Users/me/.local/state/herdr-core/default/default.sock');
    });

    test('when HC_SOCKET, XDG_RUNTIME_DIR, XDG_STATE_HOME and HC_SESSION are '
        'set empty, '
        'then each counts as unset.', () {
      final path = socketPathIn({
        'HC_SOCKET': '',
        'XDG_RUNTIME_DIR': '',
        'XDG_STATE_HOME': '',
        'HC_SESSION': '',
        'HOME': '/Users/me',
      }, loginRuntime: none);

      expect(path, '/Users/me/.local/state/herdr-core/default/default.sock');
    });

    test('when HC_SOCKET is set too, '
        'then it is HC_SOCKET.', () {
      final path = socketPathIn({
        'HC_SOCKET': '/srv/hc.sock',
        'XDG_STATE_HOME': '/state',
        'HOME': '/Users/me',
      }, loginRuntime: none);

      expect(path, '/srv/hc.sock');
    });
  });

  group('Given this machine\'s own login,', () {
    final uid = Process.runSync('id', ['-u']).stdout.toString().trim();
    final login = '/run/user/$uid';
    final hasLogin = Directory(login).existsSync();

    test(
      'when the environment has only HOME, and the login has a runtime '
      'folder, '
      'then the socket is in it.',
      () {
        final path = hcSocketPath({'HOME': '/home/me'});

        expect(path, '$login/herdr-core/default.sock');
      },
      skip: hasLogin ? false : 'this login has no $login',
    );

    test(
      'when the environment has only HOME, and the login has no runtime '
      'folder, '
      'then the socket is in the default session\'s state, under HOME.',
      () {
        final path = hcSocketPath({'HOME': '/home/me'});

        expect(path, '/home/me/.local/state/herdr-core/default/default.sock');
      },
      skip: hasLogin ? 'this login has $login' : false,
    );
  });
}
