import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/db_safety.dart';
import 'core/notifications/notification_service.dart';
import 'core/theme/app_theme.dart';
import 'features/notes/home_screen.dart';
import 'features/notes/note_editor_screen.dart';

final navigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await DbSafety.backupBeforeMigration();

  final notifications = NotificationService.instance;
  notifications.onOpenNote = (noteId) {
    navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => NoteEditorScreen(noteId: noteId)),
    );
  };
  await notifications.init();

  runApp(const ProviderScope(child: HasheApp()));

  // App was launched by tapping a reminder: open that note once the UI is up.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    notifications.handleLaunch();
  });
}

class HasheApp extends StatelessWidget {
  const HasheApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: navigatorKey,
      title: 'Hashe Notepad',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: const HomeScreen(),
    );
  }
}
