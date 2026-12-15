import 'dart:io';

/// A new temporary folder in which a socket at [tail] under a new
/// `hc.<random>` folder takes [length] bytes: `<folder>/hc.<random><tail>`.
Directory longTemp(int length, {required String tail}) {
  final probe = Directory('/tmp').createTempSync('hc.');
  final random = probe.path.length - '/tmp/hc.'.length;
  probe.deleteSync();
  // `/tmp/l.<pad><random>/hc.<random>` and [tail].
  final pad = length - tail.length - '/tmp/l.'.length - '/hc.'.length;
  return Directory('/tmp').createTempSync('l.${'p' * (pad - 2 * random)}');
}
