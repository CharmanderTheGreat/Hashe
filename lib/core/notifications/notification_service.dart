import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../../data/database.dart';

/// Thin wrapper around flutter_local_notifications (Android only).
class NotificationService {
  NotificationService._();

  static final NotificationService instance = NotificationService._();

  static const _channel = AndroidNotificationDetails(
    'doqit_reminders',
    'Reminders',
    channelDescription: 'Reminders for your notes',
    importance: Importance.high,
    priority: Priority.high,
  );

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  /// Set by main(); called with the note id when a reminder is tapped.
  void Function(int noteId)? onOpenNote;

  void _handleResponse(NotificationResponse r) {
    final id = int.tryParse(r.payload ?? '');
    if (id != null) onOpenNote?.call(id);
  }

  /// If the app was cold-started by tapping a reminder, open that note.
  Future<void> handleLaunch() async {
    final details = await _plugin.getNotificationAppLaunchDetails();
    if (details?.didNotificationLaunchApp ?? false) {
      final r = details!.notificationResponse;
      if (r != null) _handleResponse(r);
    }
  }

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  Future<void> init() async {
    if (_ready) return;
    tzdata.initializeTimeZones();
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
      onDidReceiveNotificationResponse: _handleResponse,
    );
    _ready = true;
  }

  /// Asks for the Android 13+ notification permission.
  /// Returns true if notifications are allowed.
  Future<bool> requestPermission() async {
    final android = _android;
    if (android == null) return false;
    final granted = await android.requestNotificationsPermission();
    return granted ?? await android.areNotificationsEnabled() ?? false;
  }

  /// Schedules a one-shot reminder. The note id doubles as the notification id,
  /// so scheduling again for the same note replaces the old reminder.
  /// Returns false if the time has passed or scheduling failed.
  Future<bool> schedule({
    required int noteId,
    required String title,
    required DateTime when,
  }) async {
    if (!when.isAfter(DateTime.now())) {
      await cancel(noteId);
      return false;
    }
    try {
      final exact = await _android?.canScheduleExactNotifications() ?? false;
      await _plugin.zonedSchedule(
        id: noteId,
        title: title.trim().isEmpty ? 'Reminder' : title.trim(),
        body: 'Tap to open the note',
        payload: '$noteId',
        // Reminder times are stored in the user's local wall-clock time,
        // so the notification must be scheduled in the local timezone.
        scheduledDate: tz.TZDateTime.from(when, tz.local),
        notificationDetails: const NotificationDetails(android: _channel),
        androidScheduleMode: exact
            ? AndroidScheduleMode.exactAllowWhileIdle
            : AndroidScheduleMode.inexactAllowWhileIdle,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> cancel(int noteId) => _plugin.cancel(id: noteId);

  /// Re-schedules every upcoming reminder (used after importing a backup).
  Future<void> syncAll(AppDatabase db) async {
    for (final n in await db.upcomingReminders()) {
      await schedule(noteId: n.id, title: n.title, when: n.reminderAt!);
    }
  }
} 
