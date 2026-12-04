import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

/// The kinds of notification, each its own channel in Android's settings.
enum NotificationChannel {
  reminders(
    'reading_reminders',
    'Reading reminders',
    'A daily nudge to read, skipped on days you already have.',
  ),
  friends(
    'friends',
    'Friends',
    'Friend requests, and comments and reactions on your posts.',
  );

  const NotificationChannel(this.id, this.label, this.description);

  final String id;
  final String label;
  final String description;
}

/// A notification set for a moment in the future.
class ScheduledNotification {
  const ScheduledNotification({
    required this.id,
    required this.at,
    required this.title,
    required this.body,
  });

  final int id;
  final DateTime at;
  final String title;
  final String body;

  @override
  String toString() => 'ScheduledNotification($id, $at, $title: $body)';
}

/// Notifications in the phone's status bar and notification panel.
abstract class PhoneNotifications {
  /// Asks the user for permission (Android 13+, iOS). True when granted.
  Future<bool> requestPermission();

  /// Whether notifications may be shown, without asking.
  Future<bool> allowed();

  Future<void> show(
    int id, {
    required String title,
    required String body,
    required NotificationChannel channel,
  });

  /// Replaces the reading reminders with [reminders].
  Future<void> scheduleReminders(List<ScheduledNotification> reminders);

  Future<void> cancelReminders();
}

/// [PhoneNotifications] through flutter_local_notifications.
class LocalPhoneNotifications implements PhoneNotifications {
  LocalPhoneNotifications([FlutterLocalNotificationsPlugin? plugin])
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  Future<bool>? _ready;

  /// Reading reminder ids: one per day ahead.
  static const reminderIds = [100, 101, 102, 103, 104, 105, 106];

  bool get _supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  Future<bool> _init() => _ready ??= () async {
    if (!_supported) return false;
    try {
      tz_data.initializeTimeZones();
      final zone = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(zone.identifier));
    } catch (error) {
      // Unknown zone name: reminders fall back to UTC offsets.
      debugPrint('Notifications: time zone not set: $error');
    }
    final ready =
        await _plugin.initialize(
          settings: const InitializationSettings(
            android: AndroidInitializationSettings('ic_notification'),
            iOS: DarwinInitializationSettings(
              // Asked when the reader turns a notification on, not at launch.
              requestAlertPermission: false,
              requestBadgePermission: false,
              requestSoundPermission: false,
            ),
          ),
        ) ??
        false;
    // Push messages from the server use these channels too, and may arrive
    // before the app has shown anything itself.
    for (final channel in NotificationChannel.values) {
      await _android?.createNotificationChannel(
        AndroidNotificationChannel(
          channel.id,
          channel.label,
          description: channel.description,
          importance: _importance(channel),
        ),
      );
    }
    return ready;
  }();

  static Importance _importance(NotificationChannel channel) =>
      channel == NotificationChannel.friends
      ? Importance.high
      : Importance.defaultImportance;

  /// Android tag of a friend alert. Push messages for the same subject carry
  /// the same tag (and iOS collapse id, the alert id), so whichever arrives
  /// second replaces the first instead of showing twice.
  static String friendTag(int id) => 'bm-$id';

  AndroidFlutterLocalNotificationsPlugin? get _android => _plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();

  IOSFlutterLocalNotificationsPlugin? get _ios => _plugin
      .resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin
      >();

  @override
  Future<bool> requestPermission() async {
    if (!await _init()) return false;
    final android = _android;
    if (android != null) {
      return await android.requestNotificationsPermission() ?? false;
    }
    return await _ios?.requestPermissions(
          alert: true,
          badge: false,
          sound: true,
        ) ??
        false;
  }

  @override
  Future<bool> allowed() async {
    if (!await _init()) return false;
    final android = _android;
    if (android != null) {
      return await android.areNotificationsEnabled() ?? false;
    }
    final options = await _ios?.checkPermissions();
    return options?.isEnabled ?? false;
  }

  NotificationDetails _details(NotificationChannel channel, {String? tag}) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          channel.id,
          channel.label,
          channelDescription: channel.description,
          icon: 'ic_notification',
          tag: tag,
          importance: _importance(channel),
          priority: channel == NotificationChannel.friends
              ? Priority.high
              : Priority.defaultPriority,
        ),
        iOS: const DarwinNotificationDetails(),
      );

  @override
  Future<void> show(
    int id, {
    required String title,
    required String body,
    required NotificationChannel channel,
  }) async {
    if (!await _init()) return;
    final friends = channel == NotificationChannel.friends;
    final android = defaultTargetPlatform == TargetPlatform.android;
    await _plugin.show(
      // Push messages use the tag with id 0 on Android; match them.
      id: friends && android ? 0 : id,
      title: title,
      body: body,
      notificationDetails: _details(
        channel,
        tag: friends && android ? friendTag(id) : null,
      ),
    );
  }

  @override
  Future<void> scheduleReminders(List<ScheduledNotification> reminders) async {
    if (!await _init()) return;
    await cancelReminders();
    for (final reminder in reminders) {
      await _plugin.zonedSchedule(
        id: reminder.id,
        title: reminder.title,
        body: reminder.body,
        scheduledDate: tz.TZDateTime.from(reminder.at, tz.local),
        notificationDetails: _details(NotificationChannel.reminders),
        // Inexact: no special alarm permission, and a few minutes late is
        // fine for a reminder.
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    }
  }

  @override
  Future<void> cancelReminders() async {
    if (!await _init()) return;
    for (final id in reminderIds) {
      await _plugin.cancel(id: id);
    }
  }
}

final phoneNotificationsProvider = Provider<PhoneNotifications>(
  (ref) => LocalPhoneNotifications(),
);
