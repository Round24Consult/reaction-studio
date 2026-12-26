/// Follows partial speech results in a script. Offsets are UTF-16 positions in
/// the original string, suitable for TextPosition even after punctuation.
class ScriptFollower {
  ScriptFollower(String script) : _words = _tokens(script).toList();

  static final _word = RegExp(r"[\p{L}\p{M}\p{N}]+(?:['’][\p{L}\p{M}\p{N}]+)*", unicode: true);
  static final _apostrophe = RegExp("['’]");

  static Iterable<({String text, int start, int end})> _tokens(String text) sync* {
    for (final match in _word.allMatches(text)) {
      yield (text: match[0]!.toLowerCase().replaceAll(_apostrophe, ''), start: match.start, end: match.end);
    }
  }

  final List<({String text, int start, int end})> _words;
  int _next = 0;
  List<String> _previous = const [];
  int _consumed = 0;

  /// The next word to read, skipping blank lines and punctuation.
  int? get nextWordOffset => _next < _words.length ? _words[_next].start : null;

  /// Re-anchor at the word containing [characterOffset], or the next word.
  void reset(int characterOffset) {
    _next = _words.indexWhere((w) => w.end > characterOffset);
    if (_next < 0) _next = _words.length;
    _previous = const [];
    _consumed = 0;
  }

  /// Returns the start of the latest matched word, or null for no progress.
  int? follow(String transcript) {
    final heard = _tokens(transcript).map((w) => w.text).toList();
    if (heard.isEmpty || _next == _words.length) return null;

    // Recognizers repeat, revise and periodically restart their transcript.
    // Ignore only the unchanged part that has already moved the script.
    var i = 0;
    while (i < _consumed && i < heard.length && _previous[i] == heard[i]) {
      i++;
    }
    final start = _next;
    for (; i < heard.length && _next < _words.length; i++) {
      // Never search distant lines. Bridge one or two missing words only
      // with a matching pair, or a longer word after a confirmed match.
      for (var j = _next; j <= _next + 2 && j < _words.length; j++) {
        if (heard[i] != _words[j].text) continue;
        if (j != _next) {
          final pair =
              i + 1 < heard.length &&
              j + 1 < _words.length &&
              heard[i + 1] == _words[j + 1].text &&
              (heard[i].length >= 4 || heard[i + 1].length >= 4);
          final anchored = i > 0 && i == _consumed && heard[i].length >= 4 && heard[i] != heard[i - 1];
          if (!pair && !anchored) continue;
        }
        _next = j + 1;
        _previous = heard;
        _consumed = i + 1;
        break;
      }
    }
    return _next == start ? null : _words[_next - 1].start;
  }
}
