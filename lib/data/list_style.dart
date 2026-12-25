/// How a note's items are drawn: checklist, fillable circle, or plain dash.
class ListStyle {
  static const checkbox = 0;
  static const circle = 1;
  static const dash = 2;

  static const all = [checkbox, circle, dash];

  /// Dash items are plain notes: nothing to tick, so no progress bar either.
  static bool tracksDone(int style) => style != dash;

  static String label(int style) {
    switch (style) {
      case circle:
        return '(●) circle';
      case dash:
        return ' -  dash';
      default:
        return '[x] checklist';
    }
  }

  static String marker(int style, bool done) {
    switch (style) {
      case circle:
        return done ? '(●)' : '( )';
      case dash:
        return ' - ';
      default:
        return done ? '[x]' : '[ ]';
    }
  }
}
