import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/notifications/notification_service.dart';
import '../../core/theme/app_theme.dart';
import '../../data/providers.dart';

/// A checklist line starts with "[ ] " or "[x] ". Everything else is plain text.
final _token = RegExp(r'^\[( |x)\] ');

/// Draws the checklist prefix and done lines in colour, without changing
/// the text itself (so selecting, copying and pasting behave like any text).
class _NoteController extends TextEditingController {
  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final lines = text.split('\n');
    final spans = <InlineSpan>[];
    // Extra space above the first line when the text switches between
    // checklist lines and plain lines. Only the first character carries the
    // taller line height, so wrapped lines keep the normal spacing.
    final gap = TextStyle(height: (style?.height ?? 1.25) + 0.7);
    bool? prevCheck;
    var prevEmpty = true;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final nl = i < lines.length - 1 ? '\n' : '';
      final m = _token.firstMatch(line);
      final isCheck = m != null;
      final transition = i > 0 &&
          !prevEmpty &&
          line.isNotEmpty &&
          prevCheck != null &&
          prevCheck != isCheck;
      prevCheck = isCheck;
      prevEmpty = line.trim().isEmpty ||
          (m != null && line.substring(m.end).trim().isEmpty);

      if (m == null) {
        if (transition) {
          final first = String.fromCharCode(line.runes.first);
          spans.add(TextSpan(text: first, style: gap));
          spans.add(TextSpan(text: line.substring(first.length) + nl));
        } else {
          spans.add(TextSpan(text: line + nl));
        }
        continue;
      }
      final done = m.group(1) == 'x';
      final boxColor = done ? Palette.green : Palette.dim;
      final tok = m.group(0)!;
      if (transition) {
        spans.add(
          TextSpan(
            text: tok[0],
            style: gap.copyWith(color: boxColor),
          ),
        );
        spans.add(
          TextSpan(
            text: tok.substring(1),
            style: TextStyle(color: boxColor),
          ),
        );
      } else {
        spans.add(TextSpan(text: tok, style: TextStyle(color: boxColor)));
      }
      spans.add(
        TextSpan(
          text: line.substring(m.end) + nl,
          style: done
              ? const TextStyle(
                  color: Palette.dim,
                  decoration: TextDecoration.lineThrough,
                )
              : null,
        ),
      );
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
      if (v != null && mounted) setState(() => _fs = v.clamp(10.0, 40.0));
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
      setState(() => _fs = (_zoomStartSize * d / _zoomStartDist).clamp(10.0, 40.0));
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
      if (_token.hasMatch(text.substring(ls, p))) {
        text = '${text.substring(0, p + 1)}[ ] ${text.substring(p + 1)}';
        cursor = p + 1 + 4;
        changed = true;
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

    if (changed) _apply(text, cursor);
    _prev = text;
    _markDirty();
  }

  /// Tapping the "[ ]" of a line ticks it.
  void _onTap() {
    final t = _body.text;
    final off = _body.selection.baseOffset;
    if (off < 0) return;
    final ls = _lineStart(t, off);
    final m = _token.firstMatch(t.substring(ls, _lineEnd(t, ls)));
    if (m == null || off > ls + 3) return;
    final done = m.group(1) == 'x';
    final next = '${t.substring(0, ls + 1)}${done ? ' ' : 'x'}${t.substring(ls + 2)}';
    _apply(next, ls + 4);
    _prev = next;
    _markDirty();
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
          ],
        ),
      ),
    );
  }
}
