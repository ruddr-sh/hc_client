import 'dart:ffi';
import 'dart:io';

/// The socket of the core the `hc` CLI would reach from [environment], found
/// as hc finds it:
///
/// 1. `HC_SOCKET`, when set;
/// 2. else `$XDG_RUNTIME_DIR/herdr-core/<session>.sock`;
/// 3. else, on a Linux login without that variable, such as some ssh
///    sessions, `/run/user/<uid>/herdr-core/<session>.sock`, when
///    `/run/user/<uid>` is a folder;
/// 4. else `$XDG_STATE_HOME/herdr-core/<session>/<session>.sock`, as on
///    macOS;
/// 5. else `$HOME/.local/state/herdr-core/<session>/<session>.sock`.
///
/// `<session>` is `HC_SESSION`, else `default`. A variable set empty counts
/// as unset. hc also reads a `socket` from its `config.toml`, which this
/// doesn't: set `HC_SOCKET` to it as well.
String hcSocketPath(Map<String, String> environment) =>
    socketPathIn(environment, loginRuntime: _loginRuntime);

/// [hcSocketPath], with [loginRuntime] giving `/run/user/<uid>` when it is a
/// folder, else null.
String socketPathIn(
  Map<String, String> environment, {
  required String? Function() loginRuntime,
}) {
  String? named(String variable) {
    final value = environment[variable];
    return value == null || value.isEmpty ? null : value;
  }

  final socket = named('HC_SOCKET');
  if (socket != null) return socket;
  final session = named('HC_SESSION')?.trim() ?? '';
  final name = session.isEmpty ? 'default' : session;
  final runtime = named('XDG_RUNTIME_DIR') ?? loginRuntime();
  if (runtime != null) return '$runtime/herdr-core/$name.sock';
  final state =
      named('XDG_STATE_HOME') ?? '${environment['HOME'] ?? ''}/.local/state';
  return '$state/herdr-core/$name/$name.sock';
}

/// `/run/user/<uid>` when it is a folder, as hc looks for it.
String? _loginRuntime() {
  if (Platform.isWindows) return null;
  final uid = DynamicLibrary.process()
      .lookupFunction<Uint32 Function(), int Function()>('getuid')();
  final folder = '/run/user/$uid';
  return Directory(folder).existsSync() ? folder : null;
}
