import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../social/data/community_models.dart';
import '../social/data/community_providers.dart';
import '../social/data/social_models.dart';
import '../social/data/social_providers.dart';
import 'notification_settings.dart';
import 'phone_notifications.dart';
import 'push_messages.dart';

/// A notification about friends.
class FriendAlert {
  const FriendAlert(this.id, this.title, this.body);

  /// Same id for the same subject, so a newer alert replaces the older one.
  final int id;
  final String title;
  final String body;

  @override
  String toString() => 'FriendAlert($id, $title: $body)';
}

/// Works out what is new since the last snapshot. The first snapshot of
/// each kind only sets the starting point: what was there before the app
/// opened is in the app already.
class FriendAlertTracker {
  Set<String>? _requests;
  Set<String>? _friends;
  Map<String, ({int reactions, int comments})>? _posts;

  List<FriendAlert> requests(List<FriendRequest> items) {
    final seen = _requests;
    _requests = {for (final request in items) request.id};
    if (seen == null) return const [];
    return [
      for (final request in items)
        if (!seen.contains(request.id))
          FriendAlert(
            _id('request', request.fromUid),
            'New friend request',
            '${_name(request.fromDisplayName, request.fromUsername)} wants to '
                'be friends.',
          ),
    ];
  }

  /// A new friend while the app is in the background accepted the
  /// reader's request (accepting one yourself needs the app open).
  List<FriendAlert> friends(List<Friend> items) {
    final seen = _friends;
    _friends = {for (final friend in items) friend.uid};
    if (seen == null) return const [];
    return [
      for (final friend in items)
        if (!seen.contains(friend.uid))
          FriendAlert(
            _id('friend', friend.uid),
            'Friend request accepted',
            '${_name(friend.displayName, friend.username)} accepted your '
                'friend request.',
          ),
    ];
  }

  List<FriendAlert> posts(List<Post> items) {
    final seen = _posts;
    _posts = {
      for (final post in items)
        post.id: (reactions: post.reactionTotal, comments: post.commentCount),
    };
    if (seen == null) return const [];
    final alerts = <FriendAlert>[];
    for (final post in items) {
      final before = seen[post.id];
      if (before == null) continue;
      final about = post.title.isEmpty
          ? 'your post'
          : 'your post about “${post.title}”';
      final comments = post.commentCount - before.comments;
      if (comments > 0) {
        alerts.add(
          FriendAlert(
            _id('comments', post.id),
            comments == 1 ? 'New comment' : '$comments new comments',
            'Someone commented on $about.',
          ),
        );
      }
      final reactions = post.reactionTotal - before.reactions;
      if (reactions > 0) {
        alerts.add(
          FriendAlert(
            _id('reactions', post.id),
            reactions == 1 ? 'New reaction' : '$reactions new reactions',
            'Friends are reacting to $about.',
          ),
        );
      }
    }
    return alerts;
  }

  static String _name(String displayName, String username) =>
      displayName.trim().isNotEmpty
      ? displayName.trim()
      : username.isEmpty
      ? 'A reader'
      : '@$username';

  static int _id(String kind, String subject) => alertId(kind, subject);
}

/// The notification id for alerts about [subject], above the reading
/// reminders' range. The push server (functions/) computes the same number,
/// so a push and a local alert about the same thing replace each other:
/// 32-bit FNV-1a over the UTF-8 bytes of `kind:subject`.
int alertId(String kind, String subject) {
  var hash = 0x811c9dc5;
  for (final byte in utf8.encode('$kind:$subject')) {
    hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
  }
  return 1000 + hash % 1000000000;
}

/// Shows friend alerts in the notification panel while the app runs in the
/// background. In the foreground the app shows them itself. When the app is
/// closed, push messages from the server (push_messages.dart) bring them;
/// once a push has arrived on this device the server is known to be
/// sending, and these local alerts stop so nothing shows twice.
class FriendAlerts {
  FriendAlerts(this._ref);

  final Ref _ref;
  final tracker = FriendAlertTracker();

  /// Tests set this; the app asks Flutter.
  @visibleForTesting
  bool Function() inForeground = () =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  /// Tests set this; the app asks [pushActiveProvider].
  @visibleForTesting
  late bool Function() pushActive = () => _ref.read(pushActiveProvider);

  void handle(List<FriendAlert> alerts) {
    if (alerts.isEmpty || inForeground() || pushActive()) return;
    if (!_ref.read(notificationSettingsProvider).friendAlerts) return;
    final notifications = _ref.read(phoneNotificationsProvider);
    for (final alert in alerts) {
      unawaited(
        notifications
            .show(
              alert.id,
              title: alert.title,
              body: alert.body,
              channel: NotificationChannel.friends,
            )
            .catchError(
              (Object error) => debugPrint('Friend alert not shown: $error'),
            ),
      );
    }
  }
}

final myRecentPostsProvider = StreamProvider<List<Post>>((ref) {
  final repository = ref.watch(communityRepositoryProvider);
  return repository?.watchMyRecentPosts() ?? Stream.value(const []);
});

/// Listened to by the app shell while friend alerts are on.
final friendAlertsProvider = Provider<FriendAlerts?>((ref) {
  if (!ref.watch(notificationSettingsProvider.select((s) => s.friendAlerts))) {
    return null;
  }
  // A new account (or signing out) starts from a new snapshot.
  ref.watch(communityRepositoryProvider);
  final alerts = FriendAlerts(ref);
  ref.listen(incomingRequestsProvider, (_, next) {
    if (next case AsyncData(:final value)) {
      alerts.handle(alerts.tracker.requests(value));
    }
  }, fireImmediately: true);
  ref.listen(friendsProvider, (_, next) {
    if (next case AsyncData(:final value)) {
      alerts.handle(alerts.tracker.friends(value));
    }
  }, fireImmediately: true);
  ref.listen(myRecentPostsProvider, (_, next) {
    if (next case AsyncData(:final value)) {
      alerts.handle(alerts.tracker.posts(value));
    }
  }, fireImmediately: true);
  return alerts;
});

/// Asks for notification permission once, the first time the reader opens
/// Community (where friend alerts matter), unless they already decided.
Future<void> askForNotificationsOnce(WidgetRef ref) async {
  const key = 'notifications_permission_asked';
  // Read before waiting: the screen may be gone by then.
  final notifications = ref.read(phoneNotificationsProvider);
  final preferences = await SharedPreferences.getInstance();
  if (preferences.getBool(key) ?? false) return;
  await preferences.setBool(key, true);
  if (await notifications.allowed()) return;
  await notifications.requestPermission();
}
