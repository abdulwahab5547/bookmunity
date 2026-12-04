import 'package:bookmunity/core/db/app_database.dart';
import 'package:bookmunity/core/sync/cloud_settings.dart';
import 'package:bookmunity/design/brutal_theme.dart';
import 'package:bookmunity/features/notifications/friend_alerts.dart';
import 'package:bookmunity/features/notifications/notification_settings.dart';
import 'package:bookmunity/features/notifications/notification_settings_section.dart';
import 'package:bookmunity/features/notifications/phone_notifications.dart';
import 'package:bookmunity/features/notifications/push_messages.dart';
import 'package:bookmunity/features/notifications/reading_reminders.dart';
import 'package:bookmunity/features/social/data/community_models.dart';
import 'package:bookmunity/features/social/data/social_models.dart';
import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeNotifications implements PhoneNotifications {
  FakeNotifications({this.granted = true});

  bool granted;
  var asked = 0;
  final shown = <(int, String, String, NotificationChannel)>[];
  List<ScheduledNotification> scheduled = [];

  @override
  Future<bool> allowed() async => granted && asked > 0;

  @override
  Future<bool> requestPermission() async {
    asked++;
    return granted;
  }

  @override
  Future<void> show(
    int id, {
    required String title,
    required String body,
    required NotificationChannel channel,
  }) async => shown.add((id, title, body, channel));

  @override
  Future<void> scheduleReminders(List<ScheduledNotification> reminders) async =>
      scheduled = reminders;

  @override
  Future<void> cancelReminders() async => scheduled = [];
}

class FakePushTransport implements PushTransport {
  String? current = 'token-1';
  final refreshes = StreamController<String>.broadcast();

  @override
  Future<String?> token() async => current;

  @override
  Stream<String> get tokenRefresh => refreshes.stream;

  @override
  Stream<RemoteMessage> get received => const Stream.empty();

  @override
  Stream<RemoteMessage> get opened => const Stream.empty();

  @override
  Future<RemoteMessage?> initial() async => null;
}

Book _book(
  String title, {
  String shelf = 'currentlyReading',
  double progress = 0,
  DateTime? opened,
  bool onDevice = true,
}) => Book(
  id: title.hashCode,
  title: title,
  author: 'Someone',
  bookKey: title,
  shelf: shelf,
  addedAt: DateTime(2026, 11, 1),
  lastOpenedAt: opened,
  progressPercent: progress,
  isFinished: shelf == 'finished',
  filePath: onDevice ? '/books/$title.epub' : null,
  changedAt: 0,
  stateChangedAt: 0,
  dirty: false,
  deleted: false,
);

FriendRequest _request(String id, String name) => FriendRequest(
  id: id,
  fromUid: 'uid-$id',
  toUid: 'me',
  fromUsername: name.toLowerCase(),
  fromDisplayName: name,
  toUsername: 'me',
  toDisplayName: 'Me',
);

Post _post(String id, {int comments = 0, int hearts = 0, String title = ''}) =>
    Post(
      id: id,
      authorUid: 'me',
      authorUsername: 'me',
      authorDisplayName: 'Me',
      type: PostType.finished,
      title: title,
      commentCount: comments,
      reactions: {ReactionType.love: hearts},
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('reading reminders', () {
    final evening = DateTime(2026, 12, 3, 18, 30);

    test('one a day for a week at the chosen time', () {
      final plan = planReminders(
        now: evening,
        minutes: 20 * 60,
        readToday: false,
      );
      expect(plan, hasLength(7));
      expect(plan.first.at, DateTime(2026, 12, 3, 20));
      expect(plan.last.at, DateTime(2026, 12, 9, 20));
      expect(plan.map((r) => r.id).toSet(), hasLength(7));
      expect(plan.first.title, 'Time to read');
    });

    test('skips today once the reader has read, or the time has passed', () {
      final read = planReminders(
        now: evening,
        minutes: 20 * 60,
        readToday: true,
      );
      expect(read.first.at, DateTime(2026, 12, 4, 20));
      expect(read, hasLength(6));
      final late = planReminders(
        now: DateTime(2026, 12, 3, 21),
        minutes: 20 * 60,
        readToday: false,
      );
      expect(late.first.at, DateTime(2026, 12, 4, 20));
    });

    test('names the current book and the streak in the next reminder', () {
      final plan = planReminders(
        now: evening,
        minutes: 20 * 60,
        readToday: false,
        book: _book('Dune', progress: 37.5, opened: evening),
        streak: 5,
      );
      expect(
        plan.first.body,
        'Pick up “Dune” where you left off (37%). '
        'Keep your 5-day streak going.',
      );
      // Later days do not know the streak yet.
      expect(plan[1].body, 'Pick up “Dune” where you left off (37%).');
      expect(reminderText(), 'A few pages a day adds up.');
    });

    test('suggests the most recently opened book being read', () {
      final books = [
        _book('Old', opened: DateTime(2026, 11, 1)),
        _book('Recent', opened: DateTime(2026, 12, 2)),
        _book('Done', shelf: 'finished', opened: DateTime(2026, 12, 3)),
        _book('Cloud', opened: DateTime(2026, 12, 3), onDevice: false),
        _book('Later', shelf: 'wantToRead'),
      ];
      expect(currentBook(books)?.title, 'Recent');
      expect(currentBook(const []), isNull);
    });
  });

  group('friend alerts', () {
    test('the first snapshot is the starting point, not news', () {
      final tracker = FriendAlertTracker();
      expect(tracker.requests([_request('a', 'Ada')]), isEmpty);
      final alerts = tracker.requests([
        _request('a', 'Ada'),
        _request('b', 'Ben'),
      ]);
      expect(alerts.single.title, 'New friend request');
      expect(alerts.single.body, 'Ben wants to be friends.');
      expect(tracker.requests([_request('b', 'Ben')]), isEmpty);
    });

    test('a new friend means the request was accepted', () {
      final tracker = FriendAlertTracker()..friends(const []);
      final alerts = tracker.friends(const [
        Friend(uid: 'x', username: 'cleo', displayName: ''),
      ]);
      expect(alerts.single.body, '@cleo accepted your friend request.');
    });

    test('counts new comments and reactions per post', () {
      final tracker = FriendAlertTracker()
        ..posts([_post('p1', title: 'Dune'), _post('p2')]);
      final alerts = tracker.posts([
        _post('p1', title: 'Dune', comments: 2, hearts: 1),
        _post('p2'),
        _post('p3', comments: 4),
      ]);
      expect(alerts.map((alert) => (alert.title, alert.body)), [
        ('2 new comments', 'Someone commented on your post about “Dune”.'),
        ('New reaction', 'Friends are reacting to your post about “Dune”.'),
      ]);
      // A reaction taken back is not news, and the next one counts again.
      expect(tracker.posts([_post('p1', title: 'Dune', comments: 2)]), isEmpty);
      expect(
        tracker
            .posts([_post('p1', title: 'Dune', comments: 2, hearts: 1)])
            .single
            .title,
        'New reaction',
      );
    });

    test('alerts for one subject share an id, so newer ones replace', () {
      final tracker = FriendAlertTracker()..posts([_post('p1')]);
      final first = tracker.posts([_post('p1', comments: 1)]).single;
      final second = tracker.posts([_post('p1', comments: 3)]).single;
      expect(second.id, first.id);
      expect(first.id, greaterThanOrEqualTo(1000));
    });

    test('shown only in the background and when switched on', () {
      final notifications = FakeNotifications();
      final container = ProviderContainer(
        overrides: [
          phoneNotificationsProvider.overrideWithValue(notifications),
          notificationSettingsProvider.overrideWith(
            (ref) => NotificationSettingsNotifier(),
          ),
        ],
      );
      addTearDown(container.dispose);
      final alerts = FriendAlerts(container.read(_refProvider));
      const alert = FriendAlert(1001, 'New comment', 'Someone commented.');
      alerts.inForeground = () => true;
      alerts.handle([alert]);
      expect(notifications.shown, isEmpty);
      alerts.inForeground = () => false;
      alerts.handle([alert]);
      expect(notifications.shown.single.$4, NotificationChannel.friends);
      container
          .read(notificationSettingsProvider.notifier)
          .setFriendAlerts(false);
      alerts.handle([alert]);
      expect(notifications.shown, hasLength(1));
    });

    test('stop once push messages are known to arrive', () {
      final notifications = FakeNotifications();
      final container = ProviderContainer(
        overrides: [
          phoneNotificationsProvider.overrideWithValue(notifications),
        ],
      );
      addTearDown(container.dispose);
      final alerts = FriendAlerts(container.read(_refProvider))
        ..inForeground = () => false;
      const alert = FriendAlert(1001, 'New comment', 'Someone commented.');
      alerts.handle([alert]);
      expect(notifications.shown, hasLength(1));
      container.read(pushActiveProvider.notifier).state = true;
      alerts.handle([alert]);
      expect(notifications.shown, hasLength(1));
    });

    test('alert ids match the push server (FNV-1a)', () {
      // The same vectors are tested in functions/.
      expect(alertId('request', 'abc'), 249507856);
      expect(alertId('comments', 'post1'), 34437376);
      expect(alertId('friend', 'uid-ü'), 171971831);
    });
  });

  group('push registration', () {
    late FakeFirebaseFirestore firestore;
    late FakePushTransport transport;
    late FakeNotifications notifications;
    late PushRegistration registration;

    setUp(() {
      firestore = FakeFirebaseFirestore();
      transport = FakePushTransport();
      notifications = FakeNotifications()..asked = 1;
      registration = PushRegistration(
        firestore: firestore,
        transport: transport,
        notifications: notifications,
        platform: 'android',
      );
    });

    Future<List<Map<String, dynamic>>> devices(String uid) async {
      final snapshot = await firestore
          .collection('users')
          .doc(uid)
          .collection('devices')
          .get();
      return [for (final doc in snapshot.docs) doc.data()];
    }

    test('registers the device token under the account', () async {
      await registration.sync(uid: 'me', wanted: true);
      final saved = await devices('me');
      expect(saved.single['token'], 'token-1');
      expect(saved.single['platform'], 'android');
      final id = await registration.installId();
      expect(id, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(await registration.installId(), id);
    });

    test('writes again only when the token changes or a week passes', () async {
      final now = DateTime(2026, 12, 3);
      await registration.sync(uid: 'me', wanted: true, now: now);
      final doc = firestore
          .collection('users')
          .doc('me')
          .collection('devices')
          .doc(await registration.installId());
      await doc.update({'token': 'tampered'});
      await registration.sync(uid: 'me', wanted: true, now: now);
      expect((await doc.get()).data()!['token'], 'tampered');
      await registration.sync(
        uid: 'me',
        wanted: true,
        now: now.add(const Duration(days: 8)),
      );
      expect((await doc.get()).data()!['token'], 'token-1');
      transport.current = 'token-2';
      await registration.sync(uid: 'me', wanted: true, now: now);
      expect((await doc.get()).data()!['token'], 'token-2');
    });

    test('removed when friend activity is off or permission is gone', () async {
      await registration.sync(uid: 'me', wanted: true);
      await registration.sync(uid: 'me', wanted: false);
      expect(await devices('me'), isEmpty);
      await registration.sync(uid: 'me', wanted: true);
      notifications.granted = false;
      await registration.sync(uid: 'me', wanted: true);
      expect(await devices('me'), isEmpty);
    });

    test('signing out forgets only this account', () async {
      await registration.sync(uid: 'me', wanted: true);
      await registration.unregister('someone-else');
      expect(await devices('me'), hasLength(1));
      await registration.unregister('me');
      expect(await devices('me'), isEmpty);
    });
  });

  group('settings', () {
    test('read from the cloud settings with safe defaults', () {
      final notifier = NotificationSettingsNotifier()
        ..apply(const CloudSettings());
      expect(notifier.state.readingReminder, isFalse);
      expect(notifier.state.reminderMinutes, 20 * 60);
      expect(notifier.state.friendAlerts, isTrue);
      notifier.apply(
        const CloudSettings(
          values: {
            'reading_reminder': true,
            'reading_reminder_minutes': 7 * 60 + 30,
            'friend_alerts': false,
          },
        ),
      );
      expect(notifier.state.readingReminder, isTrue);
      expect(notifier.state.reminderMinutes, 450);
      expect(notifier.state.friendAlerts, isFalse);
      notifier.apply(
        const CloudSettings(values: {'reading_reminder_minutes': 99999}),
      );
      expect(notifier.state.reminderMinutes, 20 * 60);
    });

    Widget section(FakeNotifications notifications) => ProviderScope(
      overrides: [phoneNotificationsProvider.overrideWithValue(notifications)],
      child: MaterialApp(
        theme: brutalTheme(dark: false),
        home: const Scaffold(body: NotificationSettingsSection()),
      ),
    );

    testWidgets('turning the reminder on asks for permission', (tester) async {
      final notifications = FakeNotifications();
      await tester.pumpWidget(section(notifications));
      expect(find.text('Reminder time'), findsNothing);
      await tester.tap(find.text('Daily reading reminder'));
      await tester.pumpAndSettle();
      expect(notifications.asked, 1);
      expect(find.text('Reminder time'), findsOneWidget);
      expect(find.textContaining('unless you have already read'), findsOne);
    });

    testWidgets('a refused permission leaves the switch off', (tester) async {
      final notifications = FakeNotifications(granted: false);
      await tester.pumpWidget(section(notifications));
      await tester.tap(find.text('Daily reading reminder'));
      await tester.pumpAndSettle();
      expect(find.text('Reminder time'), findsNothing);
      expect(find.textContaining('Turn them on in your phone'), findsOneWidget);
    });
  });
}

/// Hands a [Ref] to code under test.
final _refProvider = Provider<Ref>((ref) => ref);
