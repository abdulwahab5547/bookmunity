import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/brutal_widgets.dart';
import 'notification_settings.dart';
import 'phone_notifications.dart';

/// Settings → Notifications.
class NotificationSettingsSection extends ConsumerWidget {
  const NotificationSettingsSection({super.key});

  /// Turning a notification on asks for permission first; when the phone
  /// refuses, the switch stays off and the reader is told where to fix it.
  Future<bool> _permitted(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final notifications = ref.read(phoneNotificationsProvider);
    try {
      if (await notifications.allowed() ||
          await notifications.requestPermission()) {
        return true;
      }
    } catch (error) {
      debugPrint('Notification permission: $error');
    }
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'Notifications are off for Bookmunity. Turn them on in your '
          'phone’s settings.',
        ),
      ),
    );
    return false;
  }

  Future<void> _toggleReminder(
    BuildContext context,
    WidgetRef ref,
    bool value,
  ) async {
    final notifier = ref.read(notificationSettingsProvider.notifier);
    if (value && !await _permitted(context, ref)) return;
    notifier.setReadingReminder(value);
  }

  Future<void> _toggleFriendAlerts(
    BuildContext context,
    WidgetRef ref,
    bool value,
  ) async {
    final notifier = ref.read(notificationSettingsProvider.notifier);
    if (value && !await _permitted(context, ref)) return;
    notifier.setFriendAlerts(value);
  }

  Future<void> _pickTime(BuildContext context, WidgetRef ref) async {
    final settings = ref.read(notificationSettingsProvider);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: settings.reminderMinutes ~/ 60,
        minute: settings.reminderMinutes % 60,
      ),
      helpText: 'Remind me to read at',
    );
    if (picked == null) return;
    ref
        .read(notificationSettingsProvider.notifier)
        .setReminderTime(picked.hour * 60 + picked.minute);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(notificationSettingsProvider);
    final time = TimeOfDay(
      hour: settings.reminderMinutes ~/ 60,
      minute: settings.reminderMinutes % 60,
    ).format(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionLabel('Notifications'),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.alarm_outlined),
          title: const Text('Daily reading reminder'),
          subtitle: Text(
            settings.readingReminder
                ? 'At $time, unless you have already read that day'
                : 'A nudge to keep your streak going',
          ),
          value: settings.readingReminder,
          onChanged: (value) => _toggleReminder(context, ref, value),
        ),
        if (settings.readingReminder)
          ListTile(
            contentPadding: const EdgeInsets.only(left: 56),
            title: const Text('Reminder time'),
            trailing: Text(time),
            onTap: () => _pickTime(context, ref),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.people_outline),
          title: const Text('Friend activity'),
          subtitle: const Text(
            'Friend requests, and comments and reactions on your posts',
          ),
          value: settings.friendAlerts,
          onChanged: (value) => _toggleFriendAlerts(context, ref, value),
        ),
      ],
    );
  }
}
