import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/notifications/notification_service.dart';
import '../../core/theme/app_theme.dart';
import '../../data/providers.dart';
import 'note_card.dart';
import 'note_editor_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  bool _archived = false;
  bool _searching = false;
  String _query = '';
  final _searchCtrl = TextEditingController();
  final Set<int> _selected = {};

  bool get _selecting => _selected.isNotEmpty;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _closeSearch() {
    setState(() {
      _searching = false;
      _query = '';
      _searchCtrl.clear();
    });
  }

  bool _matches(NoteWithItems n) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (n.note.title.toLowerCase().contains(q)) return true;
    return n.items.any((i) => i.content.toLowerCase().contains(q));
  }

  Future<void> _newNote() async {
    final id = await ref.read(databaseProvider).createNote();
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => NoteEditorScreen(noteId: id, isNew: true),
      ),
    );
  }

  void _open(int id) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => NoteEditorScreen(noteId: id)),
    );
  }

  void _toggle(int id) {
    setState(() {
      if (!_selected.add(id)) _selected.remove(id);
    });
  }

  void _clearSelection() {
    setState(() => _selected.clear());
  }

  void _selectAll(List<NoteWithItems> list) {
    setState(() {
      _selected
        ..clear()
        ..addAll(list.map((n) => n.note.id));
    });
  }

  Future<void> _archiveSelected() async {
    final ids = _selected.toList();
    final wasArchived = _archived;
    for (final id in ids) {
      await NotificationService.instance.cancel(id);
    }
    await ref.read(databaseProvider).setArchivedMany(ids, !wasArchived);
    if (!mounted) return;
    _clearSelection();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          wasArchived
              ? 'unarchived ${ids.length}'
              : 'archived ${ids.length}',
        ),
      ),
    );
  }

  Future<void> _deleteSelected() async {
    final ids = _selected.toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('delete ${ids.length} note${ids.length == 1 ? '' : 's'}?'),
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
    for (final id in ids) {
      await NotificationService.instance.cancel(id);
    }
    await ref.read(databaseProvider).deleteNotes(ids);
    if (!mounted) return;
    _clearSelection();
  }

  AppBar _normalBar() {
    if (_searching) {
      return AppBar(
        leading: IconButton(
          tooltip: 'close search',
          icon: const Icon(Icons.arrow_back),
          onPressed: _closeSearch,
        ),
        title: TextField(
          controller: _searchCtrl,
          autofocus: true,
          style: const TextStyle(fontSize: 16, color: Palette.text),
          decoration: const InputDecoration(
            hintText: 'search...',
            border: InputBorder.none,
          ),
          onChanged: (v) => setState(() => _query = v),
        ),
        actions: [
          if (_query.isNotEmpty)
            IconButton(
              tooltip: 'clear',
              icon: const Icon(Icons.close),
              onPressed: () => setState(() {
                _query = '';
                _searchCtrl.clear();
              }),
            ),
        ],
      );
    }
    return AppBar(
      title: Text(_archived ? '~/archive \$' : '~/notes \$'),
      actions: [
        IconButton(
          tooltip: 'search',
          icon: const Icon(Icons.search),
          onPressed: () => setState(() => _searching = true),
        ),
        IconButton(
          tooltip: _archived ? 'notes' : 'archive',
          icon: Icon(_archived ? Icons.notes : Icons.inventory_2_outlined),
          onPressed: () => setState(() => _archived = !_archived),
        ),
      ],
    );
  }

  AppBar _selectionBar(List<NoteWithItems> list) {
    return AppBar(
      leading: IconButton(
        tooltip: 'cancel',
        icon: const Icon(Icons.close),
        onPressed: _clearSelection,
      ),
      title: Text('${_selected.length} selected'),
      actions: [
        IconButton(
          tooltip: 'select all',
          icon: const Icon(Icons.select_all),
          onPressed: () => _selectAll(list),
        ),
        IconButton(
          tooltip: _archived ? 'unarchive' : 'archive',
          icon: Icon(
            _archived ? Icons.unarchive_outlined : Icons.archive_outlined,
          ),
          onPressed: _archiveSelected,
        ),
        IconButton(
          tooltip: 'delete',
          icon: const Icon(Icons.delete_outline),
          onPressed: _deleteSelected,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final notes =
        ref.watch(_archived ? archivedNotesProvider : activeNotesProvider);
    final current =
        (notes.value ?? const <NoteWithItems>[]).where(_matches).toList();

    return PopScope(
      canPop: !_selecting && !_searching,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selecting) {
          _clearSelection();
        } else if (_searching) {
          _closeSearch();
        }
      },
      child: Scaffold(
        appBar: _selecting ? _selectionBar(current) : _normalBar(),
        body: notes.when(
          data: (all) {
            final list = all.where(_matches).toList();
            if (list.isEmpty) {
              return Center(
                child: Text(
                  _query.isNotEmpty
                      ? 'no match'
                      : (_archived ? 'archive is empty' : 'empty. tap + to add'),
                ),
              );
            }
            return ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              itemCount: list.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, i) {
                final id = list[i].note.id;
                return NoteCard(
                  data: list[i],
                  selected: _selected.contains(id),
                  selectionMode: _selecting,
                  onTap: () => _selecting ? _toggle(id) : _open(id),
                  onLongPress: () => _toggle(id),
                );
              },
            );
          },
          loading: () => const SizedBox.shrink(),
          error: (e, _) => Center(child: Text('error: $e')),
        ),
        floatingActionButton: (_archived || _selecting)
            ? null
            : FloatingActionButton(
                onPressed: _newNote,
                child: const Icon(Icons.add),
              ),
      ),
    );
  }
}
