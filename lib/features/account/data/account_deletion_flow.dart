import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../controllers/auth_controller.dart';
import '../../../core/sync/cloud_settings.dart';
import '../../../core/sync/sync_providers.dart';
import 'account_deletion_service.dart';
import 'local_account_data.dart';

/// True while an account is being deleted, so the startup gate does not
/// react to the profile disappearing (it would ask for a new username).
final accountDeletionInProgressProvider = StateProvider<bool>((ref) => false);

/// What the "Delete account" screen needs. Overridden in tests.
final accountDeletionFlowProvider = Provider<AccountDeletionFlow>(
  FirebaseAccountDeletionFlow.new,
);

abstract interface class AccountDeletionFlow {
  ReauthMethod get reauthMethod;

  /// Confirms it is the account owner: [password] for password accounts,
  /// the Google account picker for Google accounts. Returns false if the
  /// user cancelled; throws with a friendly message on failure.
  Future<bool> reauthenticate({String password = ''});

  /// Deletes the account and everything it owns. Call right after
  /// [reauthenticate]. Safe to call again after a failure.
  Future<void> deleteAccount({void Function(AccountDeletionStep step)? onStep});
}

class FirebaseAccountDeletionFlow implements AccountDeletionFlow {
  FirebaseAccountDeletionFlow(this._ref);

  final Ref _ref;
  final _auth = AuthController();

  @override
  ReauthMethod get reauthMethod => _auth.reauthMethod;

  @override
  Future<bool> reauthenticate({String password = ''}) async {
    switch (reauthMethod) {
      case ReauthMethod.password:
        await _auth.reauthenticateWithPassword(password);
        return true;
      case ReauthMethod.google:
        return _auth.reauthenticateWithGoogle();
      case ReauthMethod.unsupported:
        throw Exception(
          'Please sign out, sign in again, and then delete your account.',
        );
    }
  }

  @override
  Future<void> deleteAccount({
    void Function(AccountDeletionStep step)? onStep,
  }) async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) throw Exception('Please sign in again first.');
    final inProgress = _ref.read(accountDeletionInProgressProvider.notifier);
    inProgress.state = true;
    try {
      // Nothing may upload while the cloud copy is being removed.
      if (_ref.exists(syncEngineProvider)) {
        await _ref.read(syncEngineProvider)?.stop();
      }
      if (_ref.exists(cloudSettingsProvider)) {
        _ref.read(cloudSettingsProvider.notifier).stop();
      }
      await AccountDeletionService(
        FirebaseFirestore.instance,
        uid,
      ).deleteCloudData(onStep: onStep);
      onStep?.call(AccountDeletionStep.account);
      await _auth.deleteCurrentUser();
    } catch (_) {
      // Sync starts again so the app keeps working if the user stops here.
      _ref
        ..invalidate(syncEngineProvider)
        ..invalidate(cloudSettingsProvider);
      inProgress.state = false;
      rethrow;
    }

    // The account is gone; clearing the device is best effort.
    onStep?.call(AccountDeletionStep.device);
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.remove(CloudSettingsController.cacheKeyFor(uid));
      await deleteLocalAccountFiles(uid);
    } catch (error) {
      debugPrint('Could not clear local account data: $error');
    }
    try {
      // Forgets the chosen Google account too.
      await _auth.logout();
    } catch (error) {
      debugPrint('Sign-out after deletion failed: $error');
    }
    inProgress.state = false;
  }
}
