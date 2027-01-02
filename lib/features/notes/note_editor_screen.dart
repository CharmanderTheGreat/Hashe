import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/notifications/notification_service.dart';
import '../../core/theme/app_theme.dart';
import '../../data/providers.dart';

/// Invisible marker kept at the start of every line's text field. The soft
/// keyboard sends no key event for Backspace at the start of a line, but
/// deleting this marker changes the text, so we can detect it.
const _marker = '\u200B';

class _Line {
  _Line({String text = '', this.isCheck = false, this.isDone = false})
      : ctrl = TextEditingController(text: _marker + text),
        focus = FocusNode(),
        lastContent = text {
    ctrl.addListener(_keepCursorAfterMarker);
  }

  final TextEditingController ctrl;
  final FocusNode focus;
  bool isCheck;
  bool isDone;
  String lastContent;

  String get content => ctrl.text.replaceAll(_marker, '');

  void _keepCursorAfterMarker() {
    final sel = ctrl.selection;
    if (!sel.isValid || ctrl.text.isEmpty) return;
    if (sel.baseOffset < 1 || sel.extentOffset < 1) {
      ctrl.selection = TextSelection(
        baseOffset: sel.baseOffset < 1 ? 1 : sel.baseOffset,
        extentOffset: sel.extentOffset < 1 ? 1 : sel.extentOffset,
      );
    }
  }

  void setContent(String text, {int? cursor}) {
    lastContent = text;
    ctrl.value = TextEditingValue(
      text: _marker + text,
      selection: TextSelection.collapsed(
        offset: _marker.length + (cursor ?? text.length),
      ),
    );
  }

  void dispose() {
    ctrl.dispose();
    focus.dispose();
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
  final List<_Line> _lines = [];
  bool _loaded = false;

  late final AppDatabase _db;
  Timer? _titleTimer;
  String? _pendingTitle;
  Timer? _saveTimer;
  bool _dirty = false;

  // Undo / redo: every snapshot is the whole note as one string, one line per
  // text line: [isCheck][isDone][content].
  final List<String> _hist = [];
  int _hi = 0;
  Timer? _histTimer;
  bool _restoring = false;
  bool _allSelected = false;

  // Characters that come along when copying from other note apps.
  static final _junk = RegExp('[\uFFFC\u200B\u200C\u200D\uFEFF]');
  static final _newline = RegExp(r'\r\n|\r|\n');

  @override
  void initState() {
    super.initState();
    _db = ref.read(databaseProvider);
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
    final out = [
      for (final l in _lines)
        ItemDraft(l.content.trimRight(), isCheck: l.isCheck, isDone: l.isDone),
    ];
    while (out.isNotEmpty && out.last.content.trim().isEmpty) {
      out.removeLast();
    }
    return out;
  }

  void _markDirty() {
    _scheduleSnap();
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
    // _saveNow reads the text fields synchronously, before its first await.
    final saving = _saveNow();
    await Future.wait([_flushTitle(), saving]);
  }

  @override
  void dispose() {
    _titleTimer?.cancel();
    _saveTimer?.cancel();
    _histTimer?.cancel();
    final p = _pendingTitle;
    if (p != null) _db.setTitle(widget.noteId, p);
    if (_dirty) _db.replaceItems(widget.noteId, _drafts());
    _title.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  // ---------- undo / redo / select all ----------

  String _sig() => _lines
      .map((l) => '${l.isCheck ? 1 : 0}${l.isDone ? 1 : 0}${l.content}')
      .join('\n');

  void _scheduleSnap() {
    if (_restoring) return;
    _histTimer?.cancel();
    _histTimer = Timer(const Duration(milliseconds: 500), _recordSnap);
  }

  void _recordSnap() {
    _histTimer?.cancel();
    if (_hist.isEmpty) return;
    final s = _sig();
    if (s == _hist[_hi]) return;
    _hist.removeRange(_hi + 1, _hist.length);
    _hist.add(s);
    if (_hist.length > 100) _hist.removeAt(0);
    _hi = _hist.length - 1;
    if (mounted) setState(() {});
  }

  bool get _canUndo =>
      _hist.isNotEmpty && (_hi > 0 || _sig() != _hist[_hi]);
  bool get _canRedo => _hist.isNotEmpty && _hi < _hist.length - 1;

  void _restore(String sig) {
    final old = List<_Line>.of(_lines);
    _restoring = true;
    _lines
      ..clear()
      ..addAll(sig.split('\n').map(
            (p) => _Line(
              text: p.substring(2),
              isCheck: p[0] == '1',
              isDone: p[1] == '1',
            ),
          ));
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _allSelected = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final l in old) {
        l.dispose();
      }
    });
    _restoring = false;
    _markDirty();
  }

  void _undo() {
    _recordSnap();
    if (_hi == 0) return;
    _hi--;
    _restore(_hist[_hi]);
  }

  void _redo() {
    if (!_canRedo) return;
    _hi++;
    _restore(_hist[_hi]);
  }

  void _enterSelectAll() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _allSelected = true);
  }

  String _allText() => _lines
      .map((l) => l.isCheck
          ? '[${l.isDone ? 'x' : ' '}] ${l.content}'
          : l.content)
      .join('\n');

  Future<void> _copyAll() async {
    await Clipboard.setData(ClipboardData(text: _allText()));
    if (!mounted) return;
    setState(() => _allSelected = false);
    _toast('copied');
  }

  void _deleteAll() {
    _recordSnap();
    _restore('00');
  }

  PreferredSizeWidget _selectBar() => AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => setState(() => _allSelected = false),
        ),
        title: Text('${_lines.length} lines selected'),
        actions: [
          IconButton(
            tooltip: 'copy',
            icon: const Icon(Icons.copy),
            onPressed: _copyAll,
          ),
          IconButton(
            tooltip: 'delete all text',
            icon: const Icon(Icons.delete_outline),
            onPressed: _deleteAll,
          ),
        ],
      );

  // ---------- editing lines ----------

  void _focusLater(_Line l) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) l.focus.requestFocus();
    });
  }

  void _onLineChanged(_Line line, String v) {
    final i = _lines.indexOf(line);
    if (i < 0) return;
    if (_allSelected) setState(() => _allSelected = false);

    // The marker at the start was deleted, nothing else changed:
    // that is Backspace at the very start of the line.
    if (!v.contains(_marker) && v == line.lastContent) {
      _backspaceAtStart(i);
      return;
    }

    final content = v.replaceAll(_junk, '');
    final parts = content.split(_newline);
    if (parts.length > 1) {
      _splitLine(i, parts);
      return;
    }

    // A single space on an empty line turns it into a checklist line.
    if (!line.isCheck && content == ' ') {
      line.isCheck = true;
      line.isDone = false;
      line.setContent('');
      setState(() {});
      _markDirty();
      return;
    }

    if (v != _marker + content) {
      line.setContent(content); // clean up junk characters
    } else {
      line.lastContent = content;
    }
    _markDirty();
  }

  /// Enter (2 parts) or a multi-line paste (more parts): every extra part
  /// becomes a new line below. New lines keep the checklist mode of the
  /// line they came from.
  void _splitLine(int i, List<String> parts) {
    final line = _lines[i];
    final isPaste = parts.length > 2;

    line.setContent(parts.first.trimRight());

    final added = <_Line>[];
    for (final raw in parts.skip(1)) {
      final text = raw.trimRight();
      if (isPaste && line.isCheck && text.trim().isEmpty) continue;
      added.add(_Line(text: text, isCheck: line.isCheck));
    }
    if (added.isEmpty) {
      _markDirty();
      return;
    }

    _lines.insertAll(i + 1, added);
    final last = added.last;
    if (!isPaste) last.setContent(last.content, cursor: 0);
    setState(() {});
    _focusLater(last);
    _markDirty();
  }

  void _backspaceAtStart(int i) {
    final line = _lines[i];
    final content = line.content;

    if (line.isCheck) {
      // Turn the checklist off for this line; the text stays.
      line.isCheck = false;
      line.isDone = false;
      line.setContent(content, cursor: 0);
      setState(() {});
      _markDirty();
      return;
    }

    if (i == 0) {
      line.setContent(content, cursor: 0);
      return;
    }

    // Plain line: join it onto the end of the previous line.
    final prev = _lines[i - 1];
    final joint = prev.content.length;
    prev.setContent(prev.content + content, cursor: joint);
    _lines.removeAt(i);
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      prev.focus.requestFocus();
      line.dispose();
    });
    _markDirty();
  }

  void _toggleDone(_Line line) {
    setState(() => line.isDone = !line.isDone);
    _markDirty();
  }

  void _tapBottom() {
    final last = _lines.last;
    if (last.content.trim().isNotEmpty) {
      final n = _Line(isCheck: last.isCheck);
      setState(() => _lines.add(n));
      _focusLater(n);
    } else {
      last.focus.requestFocus();
    }
  }

  Widget _buildLine(_Line l) {
    final ticked = l.isCheck && l.isDone;
    return Container(
      key: ObjectKey(l),
      color: _allSelected ? Palette.green.withValues(alpha: 0.18) : null,
      child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (l.isCheck)
          InkWell(
            onTap: () => _toggleDone(l),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
              child: Text(
                l.isDone ? '[x]' : '[ ]',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 15,
                  height: 1.15,
                  color: l.isDone ? Palette.green : Palette.dim,
                ),
              ),
            ),
          )
        else
          const SizedBox(width: 16),
        Expanded(
          child: TextField(
            controller: l.ctrl,
            focusNode: l.focus,
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
            strutStyle: const StrutStyle(
              fontFamily: 'monospace',
              fontSize: 15,
              height: 1.15,
              forceStrutHeight: true,
            ),
            minLines: 1,
            maxLines: null,
            scrollPadding: const EdgeInsets.only(bottom: 120),
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 15,
              height: 1.15,
              color: ticked ? Palette.dim : Palette.text,
              decoration: ticked ? TextDecoration.lineThrough : null,
            ),
            decoration: const InputDecoration(
              filled: false,
              isDense: true,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: EdgeInsets.fromLTRB(0, 0, 16, 0),
            ),
            onChanged: (v) => _onLineChanged(l, v),
            onTap: () {
              if (_allSelected) setState(() => _allSelected = false);
            },
            contextMenuBuilder: (ctx, state) {
              final items = state.contextMenuButtonItems.map((b) {
                if (b.type != ContextMenuButtonType.selectAll) return b;
                return ContextMenuButtonItem(
                  type: ContextMenuButtonType.selectAll,
                  onPressed: () {
                    state.hideToolbar();
                    _enterSelectAll();
                  },
                );
              }).toList();
              return AdaptiveTextSelectionToolbar.buttonItems(
                anchors: state.contextMenuAnchors,
                buttonItems: items,
              );
            },
          ),
        ),
      ],
    ),
    );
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
      for (final it in data.items) {
        _lines.add(
          _Line(text: it.content, isCheck: it.isCheck, isDone: it.isDone),
        );
      }
      if (_lines.isEmpty) _lines.add(_Line());
      _loaded = true;
      _hist.add(_sig());
      _hi = 0;
    }
    final note = data.note;

    return PopScope(
      canPop: !_allSelected,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop) {
          if (_allSelected) setState(() => _allSelected = false);
          return;
        }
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
        appBar: _allSelected ? _selectBar() : AppBar(
          title: const Text('~/edit \$'),
          actions: [
            IconButton(
              tooltip: 'undo',
              icon: const Icon(Icons.undo),
              onPressed: _canUndo ? _undo : null,
            ),
            IconButton(
              tooltip: 'redo',
              icon: const Icon(Icons.redo),
              onPressed: _canRedo ? _redo : null,
            ),
            IconButton(
              tooltip: note.isPinned ? 'unpin' : 'pin',
              icon: Icon(
                note.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
              ),
              onPressed: () => db.setPinned(note.id, !note.isPinned),
            ),
            IconButton(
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
              tooltip: 'delete',
              icon: const Icon(Icons.delete_outline),
              onPressed: _confirmDelete,
            ),
          ],
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: TextField(
                controller: _title,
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
                onSubmitted: (_) => _lines.first.focus.requestFocus(),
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
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                padding: EdgeInsets.zero,
                itemCount: _lines.length + 1,
                findChildIndexCallback: (key) {
                  if (key is ObjectKey && key.value is _Line) {
                    final idx = _lines.indexOf(key.value as _Line);
                    return idx >= 0 ? idx : null;
                  }
                  return null;
                },
                itemBuilder: (context, i) {
                  if (i == _lines.length) {
                    // Tap the empty space under the text to keep writing.
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _tapBottom,
                      child: const SizedBox(height: 320),
                    );
                  }
                  return _buildLine(_lines[i]);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
