import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app/home_shell.dart';
import '../social/data/social_providers.dart';
import 'notification_settings.dart';
import 'phone_notifications.dart';

/// Push messages: friend alerts sent by the server (Cloud Functions in
/// `functions/`) through Firebase Cloud Messaging, so they arrive when the
/// app is closed. Each install registers its token under
/// `users/{uid}/devices/{installId}`; the server sends to every device of
/// the reader and removes tokens that stopped working.
///
/// The phone shows push messages itself while the app is in the background
/// or closed. In the foreground the app shows the news on its own screens.
abstract class PushTransport {
  /// The device's push token, or null when push is unavailable.
  Future<String?> token();

  Stream<String> get tokenRefresh;

  /// Messages received while the app is open.
  Stream<RemoteMessage> get received;

  /// Messages whose notification the reader tapped.
  Stream<RemoteMessage> get opened;

  /// The tapped message that launched the app, if any.
  Future<RemoteMessage?> initial();
}

class FirebasePushTransport implements PushTransport {
  FirebaseMessaging get _messaging => FirebaseMessaging.instance;

  @override
  Future<String?> token() async {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      // FCM needs the APNs token first; it can take a moment after launch.
      for (var attempt = 0; attempt < 5; attempt++) {
        if (await _messaging.getAPNSToken() != null) break;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
    return _messaging.getToken();
  }

  @override
  Stream<String> get tokenRefresh => _messaging.onTokenRefresh;

  @override
  Stream<RemoteMessage> get received => FirebaseMessaging.onMessage;

  @override
  Stream<RemoteMessage> get opened => FirebaseMessaging.onMessageOpenedApp;

  @override
  Future<RemoteMessage?> initial() => _messaging.getInitialMessage();
}

/// Whether push messages work on this platform (Android and iOS builds).
bool get pushSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

final pushTransportProvider = Provider<PushTransport?>(
  (ref) => pushSupported && ref.watch(firebaseReadyProvider)
      ? FirebasePushTransport()
      : null,
);

/// Remembers that this device received a push message recently. While it
/// does, the server is known to be sending, and the app stops showing its
/// own background friend alerts (they would repeat the push).
class PushSeen {
  static const key = 'push_last_seen';
  static const fresh = Duration(days: 30);

  static Future<void> mark([DateTime? now]) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setInt(
      key,
      (now ?? DateTime.now()).millisecondsSinceEpoch,
    );
  }

  static Future<bool> recently([DateTime? now]) async {
    final preferences = await SharedPreferences.getInstance();
    final seen = preferences.getInt(key);
    if (seen == null) return false;
    final age = (now ?? DateTime.now()).difference(
      DateTime.fromMillisecondsSinceEpoch(seen),
    );
    return age < fresh;
  }
}

/// True once a push message arrived on this device in the last month.
final pushActiveProvider = StateProvider<bool>((ref) {
  unawaited(
    PushSeen.recently().then((value) {
      if (value) ref.controller.state = true;
    }),
  );
  return false;
});

/// Runs in a background isolate when a push arrives with the app in the
/// background (Android). The phone shows the notification itself.
@pragma('vm:entry-point')
Future<void> pushBackgroundHandler(RemoteMessage message) => PushSeen.mark();

/// Keeps this device's push registration in line with the signed-in
/// account, the Friend activity switch and the phone's permission.
class PushRegistration {
  PushRegistration({
    required this.firestore,
    required this.transport,
    required this.notifications,
    this.platform,
  });

  final FirebaseFirestore firestore;
  final PushTransport transport;
  final PhoneNotifications notifications;

  /// `android` or `ios`; defaults to the running platform.
  final String? platform;

  static const installIdKey = 'push_install_id';
  static const registeredKey = 'push_registered';

  /// Registrations are refreshed this often even when nothing changed, so
  /// the server can tell live devices from old ones.
  static const refreshEvery = Duration(days: 7);

  Future<String> installId() async {
    final preferences = await SharedPreferences.getInstance();
    final existing = preferences.getString(installIdKey);
    if (existing != null) return existing;
    final random = Random.secure();
    final id = [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
    await preferences.setString(installIdKey, id);
    return id;
  }

  DocumentReference<Map<String, dynamic>> _device(String uid, String id) =>
      firestore.collection('users').doc(uid).collection('devices').doc(id);

  /// Registers this device for [uid] when [wanted] and the phone allows
  /// notifications; otherwise removes the registration.
  Future<void> sync({
    required String? uid,
    required bool wanted,
    DateTime? now,
  }) async {
    if (uid == null) return;
    if (!wanted || !await notifications.allowed()) {
      await unregister(uid);
      return;
    }
    final token = await transport.token();
    if (token == null || token.isEmpty) return;
    await _write(uid, token, now ?? DateTime.now());
  }

  Future<void> _write(String uid, String token, DateTime now) async {
    final preferences = await SharedPreferences.getInstance();
    final id = await installId();
    final stamp = '$uid|$token';
    final previous = preferences.getString(registeredKey);
    if (previous != null && previous.startsWith('$stamp|')) {
      final at = int.tryParse(previous.substring(stamp.length + 1)) ?? 0;
      final age = now.difference(DateTime.fromMillisecondsSinceEpoch(at));
      if (age < refreshEvery) return;
    }
    await _device(uid, id).set({
      'token': token,
      'platform':
          platform ??
          (defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android'),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    await preferences.setString(
      registeredKey,
      '$stamp|${now.millisecondsSinceEpoch}',
    );
  }

  /// Stops push messages for [uid] on this device. Called when Friend
  /// activity is turned off and before signing out, while the account can
  /// still write.
  Future<void> unregister(String uid) async {
    final preferences = await SharedPreferences.getInstance();
    final previous = preferences.getString(registeredKey);
    if (previous == null || !previous.startsWith('$uid|')) return;
    await _device(uid, await installId()).delete();
    await preferences.remove(registeredKey);
  }
}

/// Listened to by the app shell. Null without Firebase or push support.
final pushRegistrationProvider = Provider<PushRegistration?>((ref) {
  final transport = ref.watch(pushTransportProvider);
  if (transport == null) return null;
  final registration = PushRegistration(
    firestore: FirebaseFirestore.instance,
    transport: transport,
    notifications: ref.watch(phoneNotificationsProvider),
  );

  String? uid() => ref.read(authUserProvider).valueOrNull?.uid;
  bool wanted() => ref.read(notificationSettingsProvider).friendAlerts;
  Future<void> sync() => registration
      .sync(uid: uid(), wanted: wanted())
      .catchError((Object error) => debugPrint('Push not registered: $error'));

  ref.listen(
    authUserProvider.select((user) => user.valueOrNull?.uid),
    (_, _) => unawaited(sync()),
    fireImmediately: true,
  );
  ref.listen(
    notificationSettingsProvider.select((settings) => settings.friendAlerts),
    (_, _) => unawaited(sync()),
  );
  // Permission may have been granted from the phone's settings, or by the
  // system prompt (which pauses the app).
  final lifecycle = AppLifecycleListener(onResume: () => unawaited(sync()));
  ref.onDispose(lifecycle.dispose);
  final subscriptions = <StreamSubscription<Object?>>[
    transport.tokenRefresh.listen((_) => unawaited(sync())),
    transport.received.listen((_) {
      ref.read(pushActiveProvider.notifier).state = true;
      unawaited(PushSeen.mark());
    }),
    transport.opened.listen((message) => _open(ref, message)),
  ];
  ref.onDispose(() {
    for (final subscription in subscriptions) {
      subscription.cancel();
    }
  });
  unawaited(
    transport.initial().then((message) {
      if (message != null) _open(ref, message);
    }, onError: (Object error) => debugPrint('Push: $error')),
  );
  return registration;
});

/// A tapped push opens the screen it is about.
void _open(Ref ref, RemoteMessage message) {
  ref.read(pushActiveProvider.notifier).state = true;
  unawaited(PushSeen.mark());
  if (message.data['route'] == 'community') {
    ref.read(homeTabProvider.notifier).state = HomeTab.community;
  }
}

/// Call before signing out, so this phone stops getting the account's
/// alerts. Never blocks signing out for long.
Future<void> forgetPushDevice(WidgetRef ref) async {
  final uid = ref.read(authUserProvider).valueOrNull?.uid;
  final registration = ref.read(pushRegistrationProvider);
  if (uid == null || registration == null) return;
  try {
    await registration.unregister(uid).timeout(const Duration(seconds: 5));
  } catch (error) {
    debugPrint('Push device not removed: $error');
  }
}
