import 'dart:convert';

/// What a terminal's output says of its program's paste mode, read as it
/// comes: hc tells it only in the paint a viewer gets first, then as the
/// program sets it.
final class HcPasteMode {
  /// Whether the program asks for bracketed paste, `CSI ? 2004 h`.
  bool get bracketed => _bracketed;
  var _bracketed = false;

  /// Whether a paint came whole: hc ends each with whether the program wants
  /// Windows key events, `CSI ? 9001 h` or `l`, after the screen's modes.
  bool get painted => _painted;
  var _painted = false;

  /// The start of a sequence the last bytes cut.
  var _cut = '';

  static final _sequence = RegExp('\x1b(?:c|\\[\\?([0-9;]*)([hl]))');
  static final _start = RegExp('\x1b(?:\\[(?:\\?[0-9;]*)?)?\$');

  /// Takes the next [bytes] of the output.
  void add(List<int> bytes) {
    final text = _cut + latin1.decode(bytes);
    for (final match in _sequence.allMatches(text)) {
      final modes = match[1];
      if (modes == null) {
        // A full reset turns every mode off.
        _bracketed = false;
        continue;
      }
      final set = match[2] == 'h';
      for (final mode in modes.split(';')) {
        if (mode == '2004') _bracketed = set;
        if (mode == '9001') _painted = true;
      }
    }
    _cut = _start.firstMatch(text)?[0] ?? '';
  }
}
