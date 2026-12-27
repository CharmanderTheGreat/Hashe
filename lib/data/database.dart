import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import 'note_color.dart';

part 'database.g.dart';

class Notes extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text().withDefault(const Constant(''))();
  IntColumn get colorTag =>
      intEnum<NoteColor>().withDefault(const Constant(0))();
  BoolColumn get isPinned => boolean().withDefault(const Constant(false))();
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
  // 0 = checklist, 1 = circle, 2 = dash (see list_style.dart)
  IntColumn get listStyle => integer().withDefault(const Constant(0))();
  DateTimeColumn get reminderAt => dateTime().nullable()();
  DateTimeColumn get createdAt =>
      dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt =>
      dateTime().withDefault(currentDateAndTime)();
}

class ChecklistItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get noteId =>
      integer().references(Notes, #id, onDelete: KeyAction.cascade)();
  TextColumn get content => text()();
  BoolColumn get isDone => boolean().withDefault(const Constant(false))();
  // true = checklist line ([ ] / [x]); false = plain text line.
  // Default true so notes made before this column existed stay checklists.
  BoolColumn get isCheck => boolean().withDefault(const Constant(true))();
  IntColumn get position => integer().withDefault(const Constant(0))();
}

/// One line of a note, used when saving the whole editor content at once.
class ItemDraft {
  const ItemDraft(this.content, {this.isCheck = false, this.isDone = false});

  final String content;
  final bool isCheck;
  final bool isDone;
}

class NoteWithItems {
  NoteWithItems(this.note, this.items);

  final Note note;
  final List<ChecklistItem> items;

  int get checkCount => items.where((i) => i.isCheck).length;

  int get doneCount => items.where((i) => i.isCheck && i.isDone).length;
}

@DriftDatabase(tables: [Notes, ChecklistItems])
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(driftDatabase(name: 'doqit'));

  @override
  int get schemaVersion => 4;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onUpgrade: (m, from, to) async {
          final cols = await customSelect('PRAGMA table_info(notes)').get();
          bool has(String name) =>
              cols.any((r) => r.read<String>('name') == name);
          if (from < 2 && !has('reminder_at')) {
            await m.addColumn(notes, notes.reminderAt);
          }
          if (from < 3 && !has('list_style')) {
            await m.addColumn(notes, notes.listStyle);
          }
          if (from < 4) {
            final itemCols =
                await customSelect('PRAGMA table_info(checklist_items)').get();
            final hasCheck =
                itemCols.any((r) => r.read<String>('name') == 'is_check');
            if (!hasCheck) {
              await m.addColumn(checklistItems, checklistItems.isCheck);
            }
          }
        },
        beforeOpen: (details) async {
          // Kailangan ito para gumana ang cascade delete ng checklist items.
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );

  // ---------- Queries ----------

  List<NoteWithItems> _group(List<TypedResult> rows) {
    final map = <int, NoteWithItems>{};
    for (final row in rows) {
      final note = row.readTable(notes);
      final item = row.readTableOrNull(checklistItems);
      final entry = map.putIfAbsent(note.id, () => NoteWithItems(note, []));
      if (item != null) entry.items.add(item);
    }
    return map.values.toList();
  }

  Stream<List<NoteWithItems>> watchNotes({required bool archived}) {
    final query = select(notes).join([
      leftOuterJoin(checklistItems, checklistItems.noteId.equalsExp(notes.id)),
    ])
      ..where(notes.isArchived.equals(archived))
      ..orderBy([
        OrderingTerm.desc(notes.isPinned),
        OrderingTerm.desc(notes.updatedAt),
        OrderingTerm.desc(notes.id),
        OrderingTerm.asc(checklistItems.position),
        OrderingTerm.asc(checklistItems.id),
      ]);
    return query.watch().map(_group);
  }

  Stream<NoteWithItems?> watchNote(int id) {
    final query = select(notes).join([
      leftOuterJoin(checklistItems, checklistItems.noteId.equalsExp(notes.id)),
    ])
      ..where(notes.id.equals(id))
      ..orderBy([
        OrderingTerm.asc(checklistItems.position),
        OrderingTerm.asc(checklistItems.id),
      ]);
    return query.watch().map((rows) {
      final list = _group(rows);
      return list.isEmpty ? null : list.first;
    });
  }

  // ---------- Notes ----------

  Future<int> createNote() => into(notes).insert(NotesCompanion.insert());

  Future<void> _updateNote(int id, NotesCompanion c) {
    return (update(notes)..where((t) => t.id.equals(id)))
        .write(c.copyWith(updatedAt: Value(DateTime.now())));
  }

  Future<void> setTitle(int id, String title) =>
      _updateNote(id, NotesCompanion(title: Value(title)));

  Future<void> setColor(int id, NoteColor color) =>
      _updateNote(id, NotesCompanion(colorTag: Value(color)));

  Future<void> setPinned(int id, bool value) =>
      _updateNote(id, NotesCompanion(isPinned: Value(value)));

  Future<void> setArchived(int id, bool value) =>
      _updateNote(id, NotesCompanion(isArchived: Value(value)));

  Future<void> setListStyle(int id, int style) =>
      _updateNote(id, NotesCompanion(listStyle: Value(style)));

  /// Archive / unarchive many notes at once. Archiving also clears reminders.
  Future<void> setArchivedMany(List<int> ids, bool value) {
    return (update(notes)..where((t) => t.id.isIn(ids))).write(
      NotesCompanion(
        isArchived: Value(value),
        reminderAt: value
            ? const Value<DateTime?>(null)
            : const Value<DateTime?>.absent(),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> deleteNotes(List<int> ids) =>
      (delete(notes)..where((t) => t.id.isIn(ids))).go();

    Future<void> deleteNote(int id) =>
      (delete(notes)..where((t) => t.id.equals(id))).go();

  Future<void> setReminder(int id, DateTime? when) =>
      _updateNote(id, NotesCompanion(reminderAt: Value(when)));

  /// Active (non-archived) notes whose reminder is still in the future.
  Future<List<Note>> upcomingReminders() {
    return (select(notes)
          ..where(
            (t) =>
                t.reminderAt.isNotNull() &
                t.isArchived.equals(false) &
                t.reminderAt.isBiggerThanValue(DateTime.now()),
          ))
        .get();
  }

  /// Tinatanggal ang note kapag walang title at walang items.
    Future<bool> deleteIfEmpty(int id) async {
    final note =
        await (select(notes)..where((t) => t.id.equals(id))).getSingleOrNull();
    if (note == null || note.title.trim().isNotEmpty) return false;
    final items = await (select(checklistItems)
          ..where((t) => t.noteId.equals(id)))
        .get();
    if (items.isEmpty) {
      await deleteNote(id);
      return true;
    }
    return false;
  }

  // ---------- Checklist items ----------

  /// Replaces all lines of a note in one transaction (editor autosave).
  Future<void> replaceItems(int noteId, List<ItemDraft> drafts) async {
    await transaction(() async {
      await (delete(checklistItems)..where((t) => t.noteId.equals(noteId)))
          .go();
      for (var i = 0; i < drafts.length; i++) {
        final d = drafts[i];
        await into(checklistItems).insert(
          ChecklistItemsCompanion.insert(
            noteId: noteId,
            content: d.content,
            isDone: Value(d.isCheck && d.isDone),
            isCheck: Value(d.isCheck),
            position: Value(i),
          ),
        );
      }
    });
    await _updateNote(noteId, const NotesCompanion());
  }

  Future<void> addItem(int noteId, String content) =>
      addItems(noteId, [content]);

  /// Adds many items in one transaction (used when pasting multi-line text).
  Future<void> addItems(int noteId, List<String> contents) async {
    if (contents.isEmpty) return;
    await transaction(() async {
      final maxPos = checklistItems.position.max();
      final row = await (selectOnly(checklistItems)
            ..addColumns([maxPos])
            ..where(checklistItems.noteId.equals(noteId)))
          .getSingle();
      var next = (row.read(maxPos) ?? -1) + 1;
      for (final c in contents) {
        await into(checklistItems).insert(
          ChecklistItemsCompanion.insert(
            noteId: noteId,
            content: c,
            position: Value(next++),
          ),
        );
      }
    });
    await _updateNote(noteId, const NotesCompanion());
  }

  /// Puts a deleted item back (used by the undo snackbar).
  Future<void> restoreItem(
    int noteId,
    String content,
    bool isDone,
    int position,
  ) async {
    await into(checklistItems).insert(
      ChecklistItemsCompanion.insert(
        noteId: noteId,
        content: content,
        isDone: Value(isDone),
        position: Value(position),
      ),
    );
    await _updateNote(noteId, const NotesCompanion());
  }

  Future<void> toggleItem(ChecklistItem item) {
    return (update(checklistItems)..where((t) => t.id.equals(item.id)))
        .write(ChecklistItemsCompanion(isDone: Value(!item.isDone)));
  }

    Future<void> deleteItem(int id) =>
      (delete(checklistItems)..where((t) => t.id.equals(id))).go();

  Future<void> editItem(int id, String content) =>
      (update(checklistItems)..where((t) => t.id.equals(id)))
          .write(ChecklistItemsCompanion(content: Value(content)));

 
  Future<void> reorderItems(int noteId, List<ChecklistItem> ordered) async {
    await transaction(() async {
      for (var i = 0; i < ordered.length; i++) {
        await (update(checklistItems)
              ..where((t) => t.id.equals(ordered[i].id)))
                        .write(ChecklistItemsCompanion(position: Value(i)));
      }
    });
    await _updateNote(noteId, const NotesCompanion());
  }

  /// Gumagawa ng note at ng lahat ng items nito sa isang transaction.
  Future<int> createNoteWithItems({
    required String title,
    required NoteColor color,
    required List<String> items,
  }) {
    return transaction(() async {
      final id = await into(notes).insert(
        NotesCompanion.insert(title: Value(title), colorTag: Value(color)),
      );
      for (var i = 0; i < items.length; i++) {
        await into(checklistItems).insert(
          ChecklistItemsCompanion.insert(
            noteId: id,
            content: items[i],
            position: Value(i),
          ),
        );
      }
      return id;
    });
  }

  // ---------- Backup ----------

  Future<Map<String, dynamic>> exportData() async {
    final allNotes = await select(notes).get();
    final allItems = await (select(checklistItems)
          ..orderBy([(t) => OrderingTerm.asc(t.position)]))
        .get();
    return {
      'app': 'doqit',
      'version': 1,
      'exportedAt': DateTime.now().toIso8601String(),
      'notes': [
        for (final n in allNotes)
          {
            'title': n.title,
            'color': n.colorTag.label,
            'isPinned': n.isPinned,
            'isArchived': n.isArchived,
            'listStyle': n.listStyle,
            'reminderAt': n.reminderAt?.toIso8601String(),
            'createdAt': n.createdAt.toIso8601String(),
            'updatedAt': n.updatedAt.toIso8601String(),
            'items': [
              for (final i in allItems.where((i) => i.noteId == n.id))
                {'content': i.content, 'isDone': i.isDone, 'isCheck': i.isCheck},
            ],
          },
      ],
    };
  }

  /// Adds the notes from a backup. Notes that already exist (same title and
  /// created time) are skipped, so importing twice does not duplicate them.
  Future<({int imported, int skipped})> importData(
    Map<String, dynamic> data,
  ) async {
    final list = data['notes'];
    if (list is! List) {
      throw const FormatException('not a Hashe Notepad backup');
    }

    final existing = (await select(notes).get())
        .map((n) => '${n.title}|${n.createdAt.toIso8601String()}')
        .toSet();

    var imported = 0;
    var skipped = 0;

    await transaction(() async {
      for (final raw in list) {
        try {
          final m = raw as Map<String, dynamic>;
          final title = (m['title'] as String?) ?? '';
          final createdAt = DateTime.parse(m['createdAt'] as String);
          final key = '$title|${createdAt.toIso8601String()}';
          if (existing.contains(key)) {
            skipped++;
            continue;
          }
          final color = NoteColor.values.firstWhere(
            (c) => c.label == m['color'],
            orElse: () => NoteColor.daily,
          );
          final reminder = m['reminderAt'] as String?;
          final id = await into(notes).insert(
            NotesCompanion.insert(
              title: Value(title),
              colorTag: Value(color),
              isPinned: Value((m['isPinned'] as bool?) ?? false),
              isArchived: Value((m['isArchived'] as bool?) ?? false),
              listStyle: Value((m['listStyle'] as int?) ?? 0),
              reminderAt:
                  Value(reminder == null ? null : DateTime.parse(reminder)),
              createdAt: Value(createdAt),
              updatedAt: Value(
                DateTime.tryParse((m['updatedAt'] as String?) ?? '') ??
                    createdAt,
              ),
            ),
          );
          final items = (m['items'] as List?) ?? const [];
          for (var i = 0; i < items.length; i++) {
            final it = items[i] as Map<String, dynamic>;
            await into(checklistItems).insert(
              ChecklistItemsCompanion.insert(
                noteId: id,
                content: (it['content'] as String?) ?? '',
                isDone: Value((it['isDone'] as bool?) ?? false),
                isCheck: Value((it['isCheck'] as bool?) ?? true),
                position: Value(i),
              ),
            );
          }
          existing.add(key);
          imported++;
        } catch (_) {
          skipped++;
        }
      }
    });

    return (imported: imported, skipped: skipped);
  }
}
