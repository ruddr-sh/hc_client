import 'dart:io';

/// The longest path a Unix socket takes: `sun_path` less its NUL, 108 bytes
/// on Linux, 104 on macOS.
int get maxSocketPath => Platform.isLinux || Platform.isAndroid ? 107 : 103;

/// A short folder for the sockets a long temporary folder can't hold.
String get shortTemp =>
    Directory('/dev/shm').existsSync() ? '/dev/shm' : '/tmp';
