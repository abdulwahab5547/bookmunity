import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/sync/cloud_settings.dart';

/// What the reader wants to be notified about. Kept in the account's cloud
/// settings, like the other preferences.
class NotificationSettings {
  const NotificationSettings({
    this.readingReminder = false,
    this.reminderMinutes = defaultReminderMinutes,
    this.friendAlerts = true,
  });

  /// 20:00.
  static const defaultReminderMinutes = 20 * 60;

  /// A daily reminder to read, skipped on days the reader already read.
  final bool readingReminder;

  /// Time of the reminder, in minutes after midnight (local time).
  final int reminderMinutes;

  /// Friend requests, accepted requests, and comments and reactions on the
  /// reader's posts.
  final bool friendAlerts;

  NotificationSettings copyWith({
    bool? readingReminder,
    int? reminderMinutes,
    bool? friendAlerts,
  }) => NotificationSettings(
    readingReminder: readingReminder ?? this.readingReminder,
    reminderMinutes: reminderMinutes ?? this.reminderMinutes,
    friendAlerts: friendAlerts ?? this.friendAlerts,
  );
}

class NotificationSettingsNotifier extends StateNotifier<NotificationSettings> {
  NotificationSettingsNotifier([this._store])
    : super(const NotificationSettings());

  final CloudSettingsController? _store;

  static const readingReminderKey = 'reading_reminder';
  static const reminderMinutesKey = 'reading_reminder_minutes';
  static const friendAlertsKey = 'friend_alerts';

  void apply(CloudSettings settings) {
    final minutes = settings.get<num>(reminderMinutesKey)?.toInt();
    final next = NotificationSettings(
      readingReminder: settings.get<bool>(readingReminderKey) ?? false,
      reminderMinutes: minutes != null && minutes >= 0 && minutes < 24 * 60
          ? minutes
          : NotificationSettings.defaultReminderMinutes,
      friendAlerts: settings.get<bool>(friendAlertsKey) ?? true,
    );
    if (!mounted) return;
    if (next.readingReminder != state.readingReminder ||
        next.reminderMinutes != state.reminderMinutes ||
        next.friendAlerts != state.friendAlerts) {
      state = next;
    }
  }

  void setReadingReminder(bool value, {int? minutes}) {
    state = state.copyWith(readingReminder: value, reminderMinutes: minutes);
    _store?.setAll({readingReminderKey: value, reminderMinutesKey: ?minutes});
  }

  void setReminderTime(int minutes) {
    state = state.copyWith(reminderMinutes: minutes);
    _store?.set(reminderMinutesKey, minutes);
  }

  void setFriendAlerts(bool value) {
    state = state.copyWith(friendAlerts: value);
    _store?.set(friendAlertsKey, value);
  }
}

final notificationSettingsProvider =
    StateNotifierProvider<NotificationSettingsNotifier, NotificationSettings>((
      ref,
    ) {
      final notifier = NotificationSettingsNotifier(
        ref.watch(cloudSettingsProvider.notifier),
      )..apply(ref.read(cloudSettingsProvider));
      ref.listen(cloudSettingsProvider, (_, next) => notifier.apply(next));
      return notifier;
    });
