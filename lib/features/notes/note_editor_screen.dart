import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/notifications/notification_service.dart';
import '../../core/theme/app_theme.dart';
import '../../data/providers.dart';

/// A checklist line starts with "[ ] " or "[x] ". Everything else is plain text.
final _token = RegExp(r'^\[( |x)\] ');

// ---- tables: rows start with '|' and are kept aligned automatically ----

final _sepCell = RegExp(r'^:?-+:?$');

List<String> _cells(String line) {
  var s = line.trim();
  if (s.startsWith('|')) s = s.substring(1);
  if (s.endsWith('|')) s = s.substring(0, s.length - 1);
  return s.split('|').map((c) => c.trim()).toList();
}

bool _sepCells(List<String> c) {
  final f = c.where((x) => x.isNotEmpty);
  return f.isNotEmpty && f.every(_sepCell.hasMatch);
}

bool _isSepRow(String line) => _sepCells(_cells(line));

List<String> _alignTable(List<String> rows) {
  final cells = rows.map(_cells).toList();
  final seps = cells.map(_sepCells).toList();
  final cols = cells.map((c) => c.length).reduce(math.max);
  for (final c in cells) {
    while (c.length < cols) {
      c.add('');
    }
  }
  final widths = [
    for (var j = 0; j < cols; j++)
      math.max(3, cells.map((c) => c[j].runes.length).reduce(math.max)),
  ];
  return [
    for (var r = 0; r < cells.length; r++)
      '| ${[
        for (var j = 0; j < cols; j++)
          seps[r]
              ? '-' * widths[j]
              : cells[r][j] + ' ' * (widths[j] - cells[r][j].runes.length),
      ].join(' | ')} |',
  ];
}

/// Draws checklist boxes, headings, lists and inline formatting in colour,
/// without changing the text itself (selecting, copying and pasting behave
/// like any plain text). Formatting is markdown-like:
/// # heading, - bullet, 1. numbered, **bold**, *italic*, ~~strike~~,
/// [text](url), | table | rows |.
class _NoteController extends TextEditingController {
  static final _h = RegExp(r'^(#{1,3}) ');
  static final _li = RegExp(r'^(- |\d+\. )');
  static final _inline =
      RegExp(r'\*\*(.+?)\*\*|~~(.+?)~~|\*(.+?)\*|\[(.+?)\]\((.+?)\)');
  static const _dim = TextStyle(color: Palette.dim);
  static const _link = Color(0xFF58A6FF);

  List<TextSpan> _inlineSpans(String s) {
    final out = <TextSpan>[];
    var i = 0;
    for (final m in _inline.allMatches(s)) {
      if (m.start > i) out.add(TextSpan(text: s.substring(i, m.start)));
      if (m.group(1) != null) {
        out
          ..add(const TextSpan(text: '**', style: _dim))
          ..add(TextSpan(
            text: m.group(1),
            style: const TextStyle(fontWeight: FontWeight.bold),
          ))
          ..add(const TextSpan(text: '**', style: _dim));
      } else if (m.group(2) != null) {
        out
          ..add(const TextSpan(text: '~~', style: _dim))
          ..add(TextSpan(
            text: m.group(2),
            style: const TextStyle(decoration: TextDecoration.lineThrough),
          ))
          ..add(const TextSpan(text: '~~', style: _dim));
      } else if (m.group(3) != null) {
        out
          ..add(const TextSpan(text: '*', style: _dim))
          ..add(TextSpan(
            text: m.group(3),
            style: const TextStyle(fontStyle: FontStyle.italic),
          ))
          ..add(const TextSpan(text: '*', style: _dim));
      } else {
        out
          ..add(const TextSpan(text: '[', style: _dim))
          ..add(TextSpan(
            text: m.group(4),
            style: const TextStyle(
              color: _link,
              decoration: TextDecoration.underline,
            ),
          ))
          ..add(TextSpan(text: '](${m.group(5)})', style: _dim));
      }
      i = m.end;
    }
    if (i < s.length) out.add(TextSpan(text: s.substring(i)));
    return out;
  }

  TextSpan _styled(TextSpan s, TextStyle extra) => TextSpan(
        text: s.text,
        style: (s.style ?? const TextStyle()).merge(extra),
      );

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final baseSize = style?.fontSize ?? 15;
    final baseHeight = style?.height ?? 1.25;
    // Extra space above the first line when the text switches between
    // checklist lines and plain lines. Only the first character carries the
    // taller line height, so wrapped lines keep the normal spacing.
    final gap = TextStyle(height: baseHeight + 0.7);
    final lines = text.split('\n');
    final spans = <InlineSpan>[];
    bool? prevCheck;
    var prevEmpty = true;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final nl = i < lines.length - 1 ? '\n' : '';
      final m = _token.firstMatch(line);
      final isCheck = m != null;
      final rest = m == null ? line : line.substring(m.end);
      final transition = i > 0 &&
          !prevEmpty &&
          line.isNotEmpty &&
          prevCheck != null &&
          prevCheck != isCheck;
      prevCheck = isCheck;
      prevEmpty = rest.trim().isEmpty;

      final done = m?.group(1) == 'x';
      var sp = <TextSpan>[];
      if (m != null) {
        sp.add(TextSpan(
          text: m.group(0),
          style: TextStyle(color: done ? Palette.green : Palette.dim),
        ));
      }

      final hm = m == null ? _h.firstMatch(rest) : null;
      if (m == null && rest.startsWith('|')) {
        final header = i == 0 || !lines[i - 1].startsWith('|');
        final sep = _isSepRow(rest);
        const hdr = TextStyle(
          fontWeight: FontWeight.bold,
          backgroundColor: Palette.surface,
        );
        final parts = rest.split('|');
        for (var k = 0; k < parts.length; k++) {
          if (k > 0) {
            sp.add(TextSpan(
              text: '|',
              style: header
                  ? const TextStyle(
                      color: Palette.dim,
                      backgroundColor: Palette.surface,
                    )
                  : const TextStyle(color: Palette.dim),
            ));
          }
          final cell = parts[k];
          if (cell.isEmpty) continue;
          if (sep) {
            sp.add(TextSpan(text: cell, style: const TextStyle(color: Palette.dim)));
          } else {
            for (final x in _inlineSpans(cell)) {
              sp.add(header ? _styled(x, hdr) : x);
            }
          }
        }
      } else if (hm != null) {
        final scale = const [1.0, 1.6, 1.35, 1.15][hm.group(1)!.length];
        final big = TextStyle(
          fontSize: baseSize * scale,
          fontWeight: FontWeight.bold,
        );
        sp.add(TextSpan(
          text: hm.group(0),
          style: big.merge(const TextStyle(color: Palette.dim)),
        ));
        for (final x in _inlineSpans(rest.substring(hm.end))) {
          sp.add(_styled(x, big));
        }
      } else {
        var body = rest;
        final lm = m == null ? _li.firstMatch(rest) : null;
        if (lm != null) {
          sp.add(TextSpan(
            text: lm.group(0),
            style: const TextStyle(color: Palette.green),
          ));
          body = rest.substring(lm.end);
        }
        final inl = _inlineSpans(body);
        if (done) {
          const d = TextStyle(
            color: Palette.dim,
            decoration: TextDecoration.lineThrough,
          );
          for (final x in inl) {
            sp.add(_styled(x, d));
          }
        } else {
          sp.addAll(inl);
        }
      }

      if (transition && sp.isNotEmpty && (sp.first.text ?? '').isNotEmpty) {
        final first = sp.first;
        final t = first.text!;
        final r = String.fromCharCode(t.runes.first);
        sp = [
          TextSpan(text: r, style: (first.style ?? const TextStyle()).merge(gap)),
          if (t.length > r.length)
            TextSpan(text: t.substring(r.length), style: first.style),
          ...sp.skip(1),
        ];
      }
      spans.addAll(sp);
      if (nl.isNotEmpty) spans.add(TextSpan(text: nl));
    }
    return TextSpan(style: style, children: spans);
  }
}

class NoteEditorScreen extends ConsumerStatefulWidget {
  const NoteEditorScreen({super.key, required this.noteId, this.isNew = false});

  final int noteId;
  final bool isNew;

  @override
  ConsumerState<NoteEditorScreen> createState() => _NoteEditorScreenState();
}

class _NoteEditorScreenState extends ConsumerState<NoteEditorScreen> {
  final _title = TextEditingController();
  final _body = _NoteController();
  final _bodyFocus = FocusNode();
  final _undo = UndoHistoryController();
  final _titleFocus = FocusNode();
  bool _spell = true;
  bool _menuOpen = false;

  // Pinch to zoom, remembered between sessions.
  double _fs = 15;
  final _ptrs = <int, Offset>{};
  double _zoomStartDist = 0;
  double _zoomStartSize = 15;
  bool _loaded = false;
  String _prev = '';

  late final AppDatabase _db;
  Timer? _titleTimer;
  String? _pendingTitle;
  Timer? _saveTimer;
  bool _dirty = false;

  // Characters that come along when copying from other note apps.
  static final _junk = RegExp('[\uFFFC\u200B\u200C\u200D\uFEFF]');

  @override
  void initState() {
    super.initState();
    _db = ref.read(databaseProvider);
    _bodyFocus.addListener(() {
      if (mounted) setState(() {});
    });
    _loadZoom();
  }

  Future<File> _zoomFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/editor_font_size.txt');
  }

  Future<void> _loadZoom() async {
    try {
      final f = await _zoomFile();
      if (!await f.exists()) return;
      final v = double.tryParse((await f.readAsString()).trim());
      if (v != null && mounted) setState(() => _fs = v.clamp(2.0, 80.0));
    } catch (_) {}
  }

  Future<void> _saveZoom() async {
    try {
      await (await _zoomFile()).writeAsString(_fs.toStringAsFixed(1));
    } catch (_) {}
  }

  void _ptrDown(PointerDownEvent e) {
    _ptrs[e.pointer] = e.position;
    if (_ptrs.length == 2) {
      final p = _ptrs.values.toList();
      _zoomStartDist = (p[0] - p[1]).distance;
      _zoomStartSize = _fs;
    }
  }

  void _ptrMove(PointerMoveEvent e) {
    if (!_ptrs.containsKey(e.pointer)) return;
    _ptrs[e.pointer] = e.position;
    if (_ptrs.length == 2 && _zoomStartDist > 0) {
      final p = _ptrs.values.toList();
      final d = (p[0] - p[1]).distance;
      setState(() => _fs = (_zoomStartSize * d / _zoomStartDist).clamp(2.0, 80.0));
    }
  }

  void _ptrUp(PointerEvent e) {
    final wasTwo = _ptrs.length == 2;
    _ptrs.remove(e.pointer);
    if (wasTwo) _saveZoom();
  }

  // ---------- saving ----------

  void _onTitleChanged(String v) {
    _pendingTitle = v;
    _titleTimer?.cancel();
    _titleTimer = Timer(const Duration(milliseconds: 400), _flushTitle);
  }

  Future<void> _flushTitle() async {
    _titleTimer?.cancel();
    final p = _pendingTitle;
    if (p == null) return;
    _pendingTitle = null;
    await _db.setTitle(widget.noteId, p);
  }

  List<ItemDraft> _drafts() {
    final out = <ItemDraft>[];
    for (final line in _body.text.split('\n')) {
      final m = _token.firstMatch(line);
      if (m == null) {
        out.add(ItemDraft(line.trimRight()));
      } else {
        out.add(
          ItemDraft(
            line.substring(m.end).trimRight(),
            isCheck: true,
            isDone: m.group(1) == 'x',
          ),
        );
      }
    }
    while (out.isNotEmpty && out.last.content.trim().isEmpty) {
      out.removeLast();
    }
    return out;
  }

  void _markDirty() {
    _dirty = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), _saveNow);
  }

  Future<void> _saveNow() async {
    _saveTimer?.cancel();
    if (!_dirty) return;
    _dirty = false;
    await _db.replaceItems(widget.noteId, _drafts());
  }

  Future<void> _flushAll() async {
    // _saveNow reads the text synchronously, before its first await.
    final saving = _saveNow();
    await Future.wait([_flushTitle(), saving]);
  }

  @override
  void dispose() {
    _titleTimer?.cancel();
    _saveTimer?.cancel();
    final p = _pendingTitle;
    if (p != null) _db.setTitle(widget.noteId, p);
    if (_dirty) _db.replaceItems(widget.noteId, _drafts());
    _title.dispose();
    _body.dispose();
    _bodyFocus.dispose();
    _titleFocus.dispose();
    _undo.dispose();
    super.dispose();
  }

  // ---------- editing ----------

  int _lineStart(String t, int offset) =>
      offset <= 0 ? 0 : t.lastIndexOf('\n', offset - 1) + 1;

  int _lineEnd(String t, int offset) {
    final i = t.indexOf('\n', offset);
    return i < 0 ? t.length : i;
  }

  void _apply(String text, int cursor) {
    _body.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: cursor.clamp(0, text.length)),
    );
  }

  void _onChanged(String raw) {
    var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    var cursor = _body.selection.isValid ? _body.selection.baseOffset : text.length;
    if (_junk.hasMatch(text)) {
      final before = text.substring(0, cursor.clamp(0, text.length));
      cursor = before.replaceAll(_junk, '').length;
      text = text.replaceAll(_junk, '');
    }
    final old = _prev;
    var changed = text != raw;

    // What exactly was typed / deleted?
    var p = 0;
    while (p < old.length && p < text.length && old[p] == text[p]) {
      p++;
    }
    var so = old.length, sn = text.length;
    while (so > p && sn > p && old[so - 1] == text[sn - 1]) {
      so--;
      sn--;
    }
    final removed = old.substring(p, so);
    final added = text.substring(p, sn);

    if (removed.isEmpty && added == '\n') {
      // Enter on a checklist line: the next line is a checklist line too.
      final ls = _lineStart(text, p);
      final prevLine = text.substring(ls, p);
      if (_token.hasMatch(prevLine)) {
        text = '${text.substring(0, p + 1)}[ ] ${text.substring(p + 1)}';
        cursor = p + 1 + 4;
        changed = true;
      } else if (prevLine.startsWith('|') &&
          text.substring(p + 1, _lineEnd(text, p + 1)).isEmpty) {
        final cols = _cells(prevLine).length;
        if (_cells(prevLine).every((c) => c.isEmpty)) {
          // Enter on an empty row ends the table.
          text = text.substring(0, ls) + text.substring(p + 1);
          cursor = ls;
        } else {
          final row = '|${'  |' * cols}';
          text = '${text.substring(0, p + 1)}$row${text.substring(p + 1)}';
          cursor = p + 1 + 2;
        }
        changed = true;
      } else {
        final bm = RegExp(r'^(- |(\d+)\. )').firstMatch(prevLine);
        if (bm != null) {
          if (prevLine.substring(bm.end).trim().isEmpty) {
            // Enter on an empty bullet ends the list.
            text = text.substring(0, ls) + text.substring(p + 1);
            cursor = ls;
          } else {
            final n = bm.group(2);
            final mk = n == null ? '- ' : '${int.parse(n) + 1}. ';
            text = '${text.substring(0, p + 1)}$mk${text.substring(p + 1)}';
            cursor = p + 1 + mk.length;
          }
          changed = true;
        }
      }
    } else if (removed.isEmpty && added == ' ') {
      // A single space on an empty line turns it into a checklist line.
      final ls = _lineStart(text, p);
      final le = _lineEnd(text, p);
      if (text.substring(ls, le) == ' ') {
        text = '${text.substring(0, ls)}[ ] ${text.substring(le)}';
        cursor = ls + 4;
        changed = true;
      }
    } else if (removed.isNotEmpty && added.isEmpty) {
      if (removed == '\n' && _token.hasMatch(text.substring(p))) {
        // Joined a checklist line onto the previous line: drop its box.
        text = text.substring(0, p) + text.substring(p + 4);
        changed = true;
      } else if (!removed.contains('\n')) {
        // Backspace inside the "[ ] " prefix turns the checklist off.
        final oldLs = _lineStart(old, p);
        final oldLe = _lineEnd(old, p);
        final wasCheck = _token.hasMatch(old.substring(oldLs, oldLe));
        final ls = _lineStart(text, p);
        final le = _lineEnd(text, p);
        final line = text.substring(ls, le);
        if (wasCheck && !_token.hasMatch(line)) {
          final m = RegExp(r'^\[[ x]?\]? ?').firstMatch(line);
          if (m != null && m.end > 0) {
            text = text.substring(0, ls) + text.substring(ls + m.end);
            cursor = (cursor - m.end).clamp(ls, text.length);
            changed = true;
          }
        }
      }
    }

    final tf = _alignTableAt(text, cursor);
    if (tf != null) {
      text = tf.$1;
      cursor = tf.$2;
      changed = true;
    }

    if (changed) _apply(text, cursor);
    _prev = text;
    _markDirty();
  }

  /// Re-aligns the table the cursor is in and keeps the cursor in the same
  /// cell at the same spot.
  (String, int)? _alignTableAt(String text, int cursor) {
    final lines = text.split('\n');
    var pos = 0, li = 0;
    for (; li < lines.length; li++) {
      final end = pos + lines[li].length;
      if (cursor <= end) break;
      pos = end + 1;
    }
    if (li >= lines.length || !lines[li].startsWith('|')) return null;
    var a = li, b = li;
    while (a > 0 && lines[a - 1].startsWith('|')) {
      a--;
    }
    while (b < lines.length - 1 && lines[b + 1].startsWith('|')) {
      b++;
    }
    final block = lines.sublist(a, b + 1);
    final aligned = _alignTable(block);
    var same = true;
    for (var i = 0; i < block.length; i++) {
      if (block[i] != aligned[i]) {
        same = false;
        break;
      }
    }
    if (same) return null;

    final line = lines[li];
    final c = (cursor - pos).clamp(0, line.length);
    var k = -1, pipePos = 0;
    for (var i = 0; i < c; i++) {
      if (line[i] == '|') {
        k++;
        pipePos = i;
      }
    }
    var newPos = 0;
    for (var i = 0; i < li; i++) {
      newPos += (i >= a ? aligned[i - a] : lines[i]).length + 1;
    }
    final newLine = aligned[li - a];
    var newCursor = newPos;
    if (k >= 0) {
      final nextPipe = line.indexOf('|', pipePos + 1);
      final raw = line.substring(pipePos + 1, nextPipe < 0 ? line.length : nextPipe);
      final lead = raw.length - raw.trimLeft().length;
      final within = (c - (pipePos + 1) - lead).clamp(0, raw.trim().length);
      var seen = -1, np = -1;
      for (var i = 0; i < newLine.length; i++) {
        if (newLine[i] == '|' && ++seen == k) {
          np = i;
          break;
        }
      }
      newCursor = np < 0 ? newPos + newLine.length : newPos + np + 2 + within;
    }
    final out = [
      ...lines.sublist(0, a),
      ...aligned,
      ...lines.sublist(b + 1),
    ].join('\n');
    return (out, newCursor);
  }

  /// Tapping the "[ ]" of a line ticks it; tapping a link's label opens it.
  void _onTap() {
    final t = _body.text;
    final off = _body.selection.baseOffset;
    if (off < 0) return;
    final ls = _lineStart(t, off);
    final line = t.substring(ls, _lineEnd(t, ls));

    final m = _token.firstMatch(line);
    if (m != null && off <= ls + 3) {
      final done = m.group(1) == 'x';
      final next =
          '${t.substring(0, ls + 1)}${done ? ' ' : 'x'}${t.substring(ls + 2)}';
      _apply(next, ls + 4);
      _prev = next;
      _markDirty();
      return;
    }

    for (final lm in RegExp(r'\[(.+?)\]\((.+?)\)').allMatches(line)) {
      final a = ls + lm.start + 1;
      final b = a + lm.group(1)!.length;
      if (off > a && off < b) {
        _openLink(lm.group(2)!);
        return;
      }
    }
  }

  Future<void> _openLink(String url) async {
    var u = url.trim();
    if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(u)) u = 'https://$u';
    try {
      final ok = await launchUrl(
        Uri.parse(u),
        mode: LaunchMode.externalApplication,
      );
      if (!ok) _toast('cannot open link');
    } catch (_) {
      _toast('cannot open link');
    }
  }

  Future<void> _confirmDelete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('delete note?'),
        content: const Text('this cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _titleTimer?.cancel();
    _saveTimer?.cancel();
    _pendingTitle = null;
    _dirty = false;
    await NotificationService.instance.cancel(widget.noteId);
    await ref.read(databaseProvider).deleteNote(widget.noteId);
    if (mounted) Navigator.pop(context);
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  String _fmt(DateTime d) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<void> _pickReminder(Note note) async {
    final now = DateTime.now();
    final existing = note.reminderAt;
    final initial = existing != null && existing.isAfter(now)
        ? existing
        : now.add(const Duration(hours: 1));

    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365 * 5)),
    );
    if (date == null || !mounted) return;

    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null || !mounted) return;

    final when =
        DateTime(date.year, date.month, date.day, time.hour, time.minute);
    if (!when.isAfter(DateTime.now())) {
      _toast('pick a time in the future');
      return;
    }

    final service = NotificationService.instance;
    if (!await service.requestPermission()) {
      _toast('notifications are blocked, enable them in system settings');
      return;
    }
    final ok = await service.schedule(
      noteId: note.id,
      title: note.title,
      when: when,
    );
    if (!ok) {
      _toast('could not schedule the reminder');
      return;
    }
    await ref.read(databaseProvider).setReminder(note.id, when);
  }

  Future<void> _clearReminder(Note note) async {
    await NotificationService.instance.cancel(note.id);
    await ref.read(databaseProvider).setReminder(note.id, null);
  }



  // ---------- formatting toolbar ----------

  void _set(String text, TextSelection sel) {
    _body.value = TextEditingValue(text: text, selection: sel);
    _prev = text;
    _markDirty();
    _bodyFocus.requestFocus();
  }

  void _wrap(String m) {
    final t = _body.text;
    final sel = _body.selection;
    if (!sel.isValid) return;
    final a = sel.start, b = sel.end;
    if (a == b) {
      _set(
        '${t.substring(0, a)}$m$m${t.substring(a)}',
        TextSelection.collapsed(offset: a + m.length),
      );
      return;
    }
    final inner = t.substring(a, b);
    final ml = m.length;
    final wrapped = a >= ml && t.startsWith(m, a - ml) && t.startsWith(m, b);
    final doubled = ml == 1 &&
        wrapped &&
        ((a >= 2 && t[a - 2] == m) || (b + 1 < t.length && t[b + 1] == m));
    if (wrapped && !doubled) {
      _set(
        t.substring(0, a - ml) + inner + t.substring(b + ml),
        TextSelection(baseOffset: a - ml, extentOffset: b - ml),
      );
      return;
    }
    _set(
      '${t.substring(0, a)}$m$inner$m${t.substring(b)}',
      TextSelection(baseOffset: a + ml, extentOffset: b + ml),
    );
  }

  /// Start and end of the lines touched by the selection.
  (int, int) _lineRange() {
    final t = _body.text;
    final sel = _body.selection;
    final a = sel.isValid ? sel.start : t.length;
    var b = sel.isValid ? sel.end : t.length;
    if (b > a && b > 0 && t[b - 1] == '\n') b--;
    return (_lineStart(t, a), _lineEnd(t, b));
  }

  void _replaceLines(List<String> lines) {
    final t = _body.text;
    final (ls, le) = _lineRange();
    final block = lines.join('\n');
    _set(
      t.substring(0, ls) + block + t.substring(le),
      TextSelection(baseOffset: ls, extentOffset: ls + block.length),
    );
  }

  static final _anyPrefix = RegExp(r'^(#{1,3} |- |\d+\. |\[( |x)\] )');

  void _heading(int level) {
    final (ls, le) = _lineRange();
    final lines = _body.text.substring(ls, le).split('\n');
    final cur = RegExp(r'^(#{1,3}) ').firstMatch(lines.first);
    final same = cur != null && cur.group(1)!.length == level;
    _replaceLines([
      for (final l in lines)
        (level == 0 || same ? '' : '${'#' * level} ') +
            l.replaceFirst(RegExp(r'^#{1,3} '), ''),
    ]);
  }

  void _list(String kind) {
    final (ls, le) = _lineRange();
    final lines = _body.text.substring(ls, le).split('\n');
    final probe = switch (kind) {
      'bullet' => RegExp(r'^- '),
      'number' => RegExp(r'^\d+\. '),
      _ => RegExp(r'^\[( |x)\] '),
    };
    final remove = lines.every((l) => probe.hasMatch(l));
    var n = 0;
    _replaceLines([
      for (final l in lines)
        () {
          final plain = l.replaceFirst(_anyPrefix, '');
          if (remove) return plain;
          n++;
          return switch (kind) {
            'bullet' => '- $plain',
            'number' => '$n. $plain',
            _ => '[ ] $plain',
          };
        }(),
    ]);
  }

  void _table(int rows, int cols) {
    final t = _body.text;
    final sel = _body.selection;
    final at = sel.isValid ? sel.end : t.length;
    final ls = _lineStart(t, at);
    final le = _lineEnd(t, at);
    final lineEmpty = t.substring(ls, le).trim().isEmpty;
    final tbl = _alignTable([
      '| ${List.generate(cols, (j) => 'col ${j + 1}').join(' | ')} |',
      '| ${List.filled(cols, '---').join(' | ')} |',
      for (var r = 1; r < rows; r++) '| ${List.filled(cols, '').join(' | ')} |',
    ]).join('\n');
    final insertAt = lineEmpty ? ls : le;
    final text = lineEmpty
        ? t.substring(0, ls) + tbl + t.substring(le)
        : '${t.substring(0, le)}\n$tbl${t.substring(le)}';
    final start = insertAt + (lineEmpty ? 0 : 1);
    _set(
      text,
      TextSelection(baseOffset: start + 2, extentOffset: start + 7),
    );
  }

  Future<void> _link() async {
    final t = _body.text;
    final sel = _body.selection;
    if (!sel.isValid) return;
    final a = sel.start, b = sel.end;
    final ctrl = TextEditingController(text: 'https://');
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('link'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.url,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('ok'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (url == null || url.isEmpty || !mounted) return;
    final label = a == b ? 'link' : t.substring(a, b);
    final md = '[$label]($url)';
    _set(
      t.substring(0, a) + md + t.substring(b),
      TextSelection(baseOffset: a + 1, extentOffset: a + 1 + label.length),
    );
  }

  Widget _toolbar() {
    Widget btn(IconData icon, String tip, VoidCallback f, {bool on = false}) =>
        IconButton(
          visualDensity: VisualDensity.compact,
          iconSize: 20,
          tooltip: tip,
          icon: Icon(icon, color: on ? Palette.green : Palette.text),
          onPressed: f,
        );

    Widget menu<T>({
      required Widget label,
      required String tip,
      required List<PopupMenuEntry<T>> items,
      required void Function(T) onPick,
    }) =>
        PopupMenuButton<T>(
          tooltip: tip,
          color: Palette.surface,
          onOpened: () => setState(() => _menuOpen = true),
          onCanceled: () => setState(() => _menuOpen = false),
          onSelected: (v) {
            setState(() => _menuOpen = false);
            onPick(v);
          },
          itemBuilder: (_) => items,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                label,
                const Icon(Icons.keyboard_arrow_down, size: 16),
              ],
            ),
          ),
        );

    PopupMenuItem<T> item<T>(T v, IconData? icon, String text) =>
        PopupMenuItem<T>(
          value: v,
          child: Row(
            children: [
              if (icon != null) ...[Icon(icon, size: 18), const SizedBox(width: 10)],
              Text(text),
            ],
          ),
        );

    return Material(
      color: Palette.surface,
      child: Container(
        height: 44,
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Palette.border)),
        ),
        child: ExcludeFocus(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                menu<int>(
                  tip: 'heading',
                  label: const Text(
                    'H1',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  items: [
                    item(0, null, 'normal text'),
                    item(1, null, 'H1  big'),
                    item(2, null, 'H2  medium'),
                    item(3, null, 'H3  small'),
                  ],
                  onPick: _heading,
                ),
                menu<String>(
                  tip: 'list',
                  label: const Icon(Icons.format_list_bulleted, size: 20),
                  items: [
                    item('bullet', Icons.format_list_bulleted, 'bullet list'),
                    item('number', Icons.format_list_numbered, 'numbered list'),
                    item('check', Icons.checklist, 'checklist'),
                  ],
                  onPick: _list,
                ),
                btn(Icons.format_bold, 'bold', () => _wrap('**')),
                btn(Icons.format_italic, 'italic', () => _wrap('*')),
                btn(Icons.strikethrough_s, 'strikethrough', () => _wrap('~~')),
                btn(Icons.link, 'link', _link),
                menu<(int, int)>(
                  tip: 'table',
                  label: const Icon(Icons.table_chart_outlined, size: 20),
                  items: [
                    item((2, 2), null, '2 x 2'),
                    item((3, 3), null, '3 x 3'),
                    item((4, 3), null, '4 rows x 3 cols'),
                    item((5, 4), null, '5 rows x 4 cols'),
                  ],
                  onPick: (v) => _table(v.$1, v.$2),
                ),
                btn(
                  Icons.spellcheck,
                  'autocorrect',
                  () => setState(() => _spell = !_spell),
                  on: _spell,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final db = ref.read(databaseProvider);
    final data = ref.watch(noteProvider(widget.noteId)).value;
    if (data == null) return const Scaffold();

    if (!_loaded) {
      _title.text = data.note.title;
      _body.text = data.items
          .map(
            (it) => it.isCheck
                ? '${it.isDone ? '[x]' : '[ ]'} ${it.content}'
                : it.content,
          )
          .join('\n');
      _prev = _body.text;
      _loaded = true;
    }
    final note = data.note;
    final keyboardUp = MediaQuery.of(context).viewInsets.bottom > 0;
    final collapsed = keyboardUp && _bodyFocus.hasFocus;

    return PopScope(
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop) return;
        final titleNow = _title.text.trim();
        await _flushAll();
        final deleted = await db.deleteIfEmpty(widget.noteId);
        if (deleted) {
          NotificationService.instance.cancel(widget.noteId);
          return;
        }
        // Refresh the notification so it shows the latest title.
        final r = note.reminderAt;
        if (r != null && r.isAfter(DateTime.now()) && titleNow.isNotEmpty) {
          NotificationService.instance.schedule(
            noteId: note.id,
            title: titleNow,
            when: r,
          );
        }
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: const Text('~/edit \$'),
          actions: [
            ValueListenableBuilder<UndoHistoryValue>(
              valueListenable: _undo,
              builder: (context, v, _) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'undo',
                    icon: const Icon(Icons.undo),
                    onPressed: v.canUndo ? _undo.undo : null,
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'redo',
                    icon: const Icon(Icons.redo),
                    onPressed: v.canRedo ? _undo.redo : null,
                  ),
                ],
              ),
            ),
            IconButton(
                    visualDensity: VisualDensity.compact,
              tooltip: note.isPinned ? 'unpin' : 'pin',
              icon: Icon(
                note.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
              ),
              onPressed: () => db.setPinned(note.id, !note.isPinned),
            ),
            IconButton(
                    visualDensity: VisualDensity.compact,
              tooltip: note.isArchived ? 'unarchive' : 'archive',
              icon: Icon(
                note.isArchived
                    ? Icons.unarchive_outlined
                    : Icons.archive_outlined,
              ),
              onPressed: () async {
                if (!note.isArchived) {
                  // Archived notes should not ring.
                  await NotificationService.instance.cancel(note.id);
                  await db.setReminder(note.id, null);
                }
                await db.setArchived(note.id, !note.isArchived);
                if (context.mounted) Navigator.pop(context);
              },
            ),
            IconButton(
                    visualDensity: VisualDensity.compact,
              tooltip: 'delete',
              icon: const Icon(Icons.delete_outline),
              onPressed: _confirmDelete,
            ),
          ],
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (collapsed)
              InkWell(
                onTap: () {
                  _bodyFocus.unfocus();
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _titleFocus.requestFocus();
                  });
                },
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                  child: Text(
                    _title.text.isEmpty ? 'untitled' : _title.text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Palette.dim,
                    ),
                  ),
                ),
              )
            else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: TextField(
                controller: _title,
                focusNode: _titleFocus,
                autofocus: widget.isNew,
                keyboardType: TextInputType.text,
                textInputAction: TextInputAction.next,
                minLines: 1,
                maxLines: 3,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                decoration: const InputDecoration(
                  hintText: 'title',
                  border: InputBorder.none,
                ),
                onChanged: _onTitleChanged,
                onSubmitted: (_) => _bodyFocus.requestFocus(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Row(
                children: [
                  InkWell(
                    onTap: () => _pickReminder(note),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        note.reminderAt == null
                            ? '+ add reminder'
                            : '@ ${_fmt(note.reminderAt!)}',
                        style: TextStyle(
                          fontSize: 12,
                          color: note.reminderAt == null ||
                                  !note.reminderAt!.isAfter(DateTime.now())
                              ? Palette.dim
                              : Palette.green,
                        ),
                      ),
                    ),
                  ),
                  if (note.reminderAt != null)
                    InkWell(
                      onTap: () => _clearReminder(note),
                      child: const Padding(
                        padding: EdgeInsets.all(6),
                        child: Icon(Icons.close, size: 14, color: Palette.dim),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            ],
            const Divider(height: 1),
            Expanded(
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: _ptrDown,
                onPointerMove: _ptrMove,
                onPointerUp: _ptrUp,
                onPointerCancel: _ptrUp,
                child: TextField(
                controller: _body,
                focusNode: _bodyFocus,
                undoController: _undo,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                expands: true,
                autocorrect: _spell,
                enableSuggestions: _spell,
                maxLines: null,
                minLines: null,
                textAlignVertical: TextAlignVertical.top,
                scrollPadding: const EdgeInsets.only(bottom: 120),
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: _fs,
                  height: 1.25,
                  color: Palette.text,
                ),
                decoration: const InputDecoration(
                  filled: false,
                  isDense: true,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.fromLTRB(16, 10, 16, 0),
                ),
                onChanged: _onChanged,
                onTap: _onTap,
                ),
              ),
            ),
            if (_bodyFocus.hasFocus || _menuOpen) _toolbar(),
          ],
        ),
      ),
    );
  }
}
