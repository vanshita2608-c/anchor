import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// One reminder to show on the device.
class ExpiryReminder {
  final DateTime when;
  final int daysBefore;
  const ExpiryReminder(this.when, this.daysBefore);

  /// Lock-screen text never names the document: titles are encrypted in the
  /// vault, and a notification is readable without unlocking the phone.
  String get body => switch (daysBefore) {
        0 => 'A document in your Anchor vault expires today. Open Anchor to review it.',
        1 => 'A document in your Anchor vault expires tomorrow.',
        _ => 'A document in your Anchor vault expires in $daysBefore days.',
      };
}

/// Schedules local expiry reminders 30, 7 and 1 days before, and on the day,
/// at 9:00 local time. Runs entirely on the device; no server push is needed.
class ExpiryReminderService {
  ExpiryReminderService._();
  static final ExpiryReminderService instance = ExpiryReminderService._();

  static const List<int> daysBefore = [30, 7, 1, 0];

  /// iOS keeps at most 64 pending notifications per app.
  static const int maxPending = 60;

  static const _storage = FlutterSecureStorage();
  static const _enabledKey = 'anchor_expiry_reminders_enabled';

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  /// The reminders for [expiryDates], soonest first, skipping any in the past.
  static List<ExpiryReminder> plan(Iterable<DateTime> expiryDates, DateTime now) {
    final reminders = <ExpiryReminder>[];
    for (final expiry in expiryDates.toSet()) {
      for (final days in daysBefore) {
        final day = DateTime(expiry.year, expiry.month, expiry.day).subtract(Duration(days: days));
        final when = DateTime(day.year, day.month, day.day, 9);
        if (when.isAfter(now)) reminders.add(ExpiryReminder(when, days));
      }
    }
    reminders.sort((a, b) => a.when.compareTo(b.when));
    return reminders.take(maxPending).toList();
  }

  Future<bool> isEnabled() async => (await _storage.read(key: _enabledKey)) != 'false';

  Future<void> setEnabled(bool enabled) async {
    await _storage.write(key: _enabledKey, value: enabled ? 'true' : 'false');
    if (!enabled) await cancelAll();
  }

  Future<void> _init() async {
    if (_initialized) return;
    tzdata.initializeTimeZones();
    await _plugin.initialize(const InitializationSettings(
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    ));
    _initialized = true;
  }

  /// Asks iOS for permission. Returns false if the user declined.
  Future<bool> requestPermission() async {
    await _init();
    final ios = _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
    if (ios != null) return await ios.requestPermissions(alert: true, badge: true, sound: true) ?? false;
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    return await android?.requestNotificationsPermission() ?? true;
  }

  int _nextActivityId = 5000;

  /// Shows a notification right away (family activity). Best-effort.
  Future<void> showNow(String title, String body) async {
    try {
      await _init();
      if (!await requestPermission()) return;
      const details = NotificationDetails(
        iOS: DarwinNotificationDetails(threadIdentifier: 'anchor-activity', presentAlert: true, presentBanner: true, presentSound: true),
        android: AndroidNotificationDetails('anchor_activity', 'Family activity', importance: Importance.high, priority: Priority.high),
      );
      await _plugin.show(_nextActivityId++, title, body, details);
      if (_nextActivityId > 5999) _nextActivityId = 5000;
    } catch (e) {
      debugPrint('Activity notification notice: $e');
    }
  }

  Future<void> cancelAll() async {
    await _init();
    await _plugin.cancelAll();
  }

  /// Replaces all scheduled reminders with ones for [expiryDates].
  /// Returns how many were scheduled.
  Future<int> reschedule(Iterable<DateTime> expiryDates) async {
    try {
      await _init();
      // Only our own reminder slots: delivered family-activity alerts stay.
      for (var i = 0; i < maxPending; i++) {
        await _plugin.cancel(1000 + i);
      }
      if (!await isEnabled()) return 0;
      if (!await requestPermission()) return 0;
      final reminders = plan(expiryDates, DateTime.now());
      const details = NotificationDetails(
        iOS: DarwinNotificationDetails(threadIdentifier: 'anchor-expiry'),
        android: AndroidNotificationDetails('anchor_expiry', 'Expiry reminders', importance: Importance.high),
      );
      for (final (i, r) in reminders.indexed) {
        await _plugin.zonedSchedule(
          1000 + i,
          'Anchor reminder',
          r.body,
          // An absolute instant, so time zones and daylight saving don't matter.
          tz.TZDateTime.from(r.when.toUtc(), tz.UTC),
          details,
          uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
      }
      return reminders.length;
    } catch (e) {
      debugPrint('Expiry reminder notice: $e');
      return 0;
    }
  }
}
