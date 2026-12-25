import 'dart:io';

import 'package:path_provider/path_provider.dart';

class DbSafety {
  /// Copies the existing database once, the first time this version starts,
  /// so a failed schema upgrade can never cost the user their notes.
  /// The copy is kept as `doqit.before-update.bak` next to the database.
  static Future<void> backupBeforeMigration() async {
    try {
      final dirs = <Directory>[
        await getApplicationDocumentsDirectory(),
        await getApplicationSupportDirectory(),
      ];
      for (final dir in dirs) {
        final db = File('${dir.path}/doqit.sqlite');
        if (!await db.exists()) continue;
        final bak = File('${dir.path}/doqit.before-update.bak');
        if (await bak.exists()) return;
        await db.copy(bak.path);
        for (final ext in ['-wal', '-shm']) {
          final extra = File('${db.path}$ext');
          if (await extra.exists()) await extra.copy('${bak.path}$ext');
        }
        return;
      }
    } catch (_) {
      // Best effort: never block app start because of the safety copy.
    }
  }
}
