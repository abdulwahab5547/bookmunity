import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/app_database.dart';
import '../../providers/app_providers.dart';
import '../achievements/data/achievement_service.dart';
import 'notification_settings.dart';
import 'phone_notifications.dart';

/// The reminders for the next [days] days at [minutes] past midnight. Today
/// is skipped when the reader has already read, or the time has passed.
///
/// Reminders are set a week ahead rather than as one repeating alarm, so a
/// day the reader already read gets none; opening the app plans again.
List<ScheduledNotification> planReminders({
  required DateTime now,
  required int minutes,
  required bool readToday,
  Book? book,
  int streak = 0,
  int days = 7,
}) {
  final today = DateTime(now.year, now.month, now.day);
  final reminders = <ScheduledNotification>[];
  for (var day = 0; day < days; day++) {
    final at = DateTime(
      today.year,
      today.month,
      today.day + day,
      minutes ~/ 60,
      minutes % 60,
    );
    if (!at.isAfter(now)) continue;
    if (day == 0 && readToday) continue;
    // The streak is only known for the next reminder: after that it
    // depends on what the reader does.
    final first = reminders.isEmpty;
    reminders.add(
      ScheduledNotification(
        id: LocalPhoneNotifications.reminderIds[day],
        at: at,
        title: 'Time to read',
        body: reminderText(book: book, streak: first ? streak : 0),
      ),
    );
  }
  return reminders;
}

String reminderText({Book? book, int streak = 0}) {
  final parts = [
    if (book != null)
      book.progressPercent > 0
          ? 'Pick up “${book.title}” where you left off '
                '(${book.progressPercent.floor()}%).'
          : 'Start “${book.title}” with a few pages.',
    if (streak > 1)
      'Keep your $streak-day streak going.'
    else if (book == null)
      'A few pages a day adds up.',
  ];
  return parts.join(' ');
}

/// The book to suggest: the most recently opened one being read and on
/// this device.
Book? currentBook(List<Book> books) {
  Book? best;
  for (final book in books) {
    if (book.filePath == null || book.isFinished) continue;
    if (book.shelf != 'currentlyReading') continue;
    final opened = book.lastOpenedAt;
    if (opened == null) continue;
    if (best == null || opened.isAfter(best.lastOpenedAt!)) best = book;
  }
  return best;
}

/// Keeps the reading reminders in line with the settings and the library:
/// plans again when either changes (reading updates the library).
class ReadingReminders {
  ReadingReminders(this._ref);

  final Ref _ref;
  Timer? _debounce;

  /// Plans again after [delay], restarted by every new call: reading saves
  /// progress often, and one update after the reader stops is enough.
  void schedule({Duration delay = const Duration(seconds: 1)}) {
    _debounce?.cancel();
    _debounce = Timer(delay, () => unawaited(_apply()));
  }

  void dispose() => _debounce?.cancel();

  Future<void> _apply() async {
    final notifications = _ref.read(phoneNotificationsProvider);
    final settings = _ref.read(notificationSettingsProvider);
    try {
      if (!settings.readingReminder || !await notifications.allowed()) {
        await notifications.cancelReminders();
        return;
      }
      final now = DateTime.now();
      final service = await _ref.read(achievementServiceProvider.future);
      final summary = await service.summary(now: now);
      final books = _ref.read(booksProvider).valueOrNull ?? const <Book>[];
      await notifications.scheduleReminders(
        planReminders(
          now: now,
          minutes: settings.reminderMinutes,
          readToday: summary.readingDays.contains(
            DateTime(now.year, now.month, now.day),
          ),
          book: currentBook(books),
          streak: summary.currentStreak,
        ),
      );
    } catch (error) {
      debugPrint('Reading reminders not scheduled: $error');
    }
  }
}

/// Listened to by the app shell.
final readingRemindersProvider = Provider<ReadingReminders>((ref) {
  final reminders = ReadingReminders(ref);
  ref.onDispose(reminders.dispose);
  ref.listen(
    notificationSettingsProvider,
    (_, _) => reminders.schedule(),
    fireImmediately: true,
  );
  ref.listen(
    booksProvider,
    (_, _) => reminders.schedule(delay: const Duration(seconds: 30)),
  );
  return reminders;
});
