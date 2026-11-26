import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/app_messenger.dart';
import '../../../controllers/auth_controller.dart';
import '../../../design/brutal_theme.dart';
import '../../../design/brutal_widgets.dart';
import '../data/account_deletion_flow.dart';
import '../data/account_deletion_service.dart';

/// Explains what deleting the account removes, asks the user to confirm and
/// to prove it is them, then deletes everything and returns to sign-in.
class DeleteAccountScreen extends ConsumerStatefulWidget {
  const DeleteAccountScreen({super.key});

  @override
  ConsumerState<DeleteAccountScreen> createState() =>
      _DeleteAccountScreenState();
}

class _DeleteAccountScreenState extends ConsumerState<DeleteAccountScreen> {
  final _password = TextEditingController();
  bool _understood = false;
  bool _obscure = true;
  bool _checking = false;
  AccountDeletionStep? _step;
  String? _error;

  @override
  void initState() {
    super.initState();
    _password.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  AccountDeletionFlow get _flow => ref.read(accountDeletionFlowProvider);

  bool get _canDelete =>
      _understood &&
      !_checking &&
      switch (_flow.reauthMethod) {
        ReauthMethod.password => _password.text.isNotEmpty,
        ReauthMethod.google => true,
        ReauthMethod.unsupported => false,
      };

  Future<void> _delete() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final confirmed = await _flow.reauthenticate(password: _password.text);
      if (!confirmed) {
        if (mounted) setState(() => _checking = false);
        return;
      }
      if (mounted) setState(() => _step = AccountDeletionStep.posts);
      await _flow.deleteAccount(
        onStep: (step) {
          if (mounted) setState(() => _step = step);
        },
      );
    } catch (error) {
      if (mounted) {
        setState(() {
          _checking = false;
          _step = null;
          _error = _friendly(error);
        });
      }
      return;
    }
    appMessengerKey.currentState?.showSnackBar(
      const SnackBar(content: Text('Your account has been deleted.')),
    );
    if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
  }

  String _friendly(Object error) {
    if (error is TimeoutException ||
        (error is FirebaseException && error.code == 'unavailable')) {
      return 'Network error. Please check your internet connection and try '
          'again. Anything already deleted stays deleted.';
    }
    if (error is FirebaseException || error is! Exception) {
      return 'Your account could not be fully deleted. Please try again. '
          'Anything already deleted stays deleted.';
    }
    // AuthController's messages are already written for people.
    return error.toString().replaceFirst('Exception: ', '');
  }

  @override
  Widget build(BuildContext context) {
    final step = _step;
    return PopScope(
      canPop: step == null,
      child: Scaffold(
        appBar: const BrutalAppBar(title: 'Delete account'),
        body: step == null ? _confirmation(context) : _Progress(step),
      ),
    );
  }

  Widget _confirmation(BuildContext context) {
    final theme = Theme.of(context);
    final method = _flow.reauthMethod;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        BrutalCard(
          backgroundColor: BrutalColors.red,
          child: Row(
            children: [
              const Icon(Icons.warning_amber_rounded),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'This permanently deletes your Bookmunity account. It '
                  'can\'t be undone.',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: BrutalColors.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        const SectionLabel('What gets deleted'),
        const _Bullet('Your profile, username and photo'),
        const _Bullet(
          'Your library, reading progress, reading sessions, stats and '
          'badges saved in the cloud',
        ),
        const _Bullet('Your highlights, notes and bookmarks'),
        const _Bullet('Your posts, reviews, ratings, comments and reactions'),
        const _Bullet('Your friends and friend requests'),
        const _Bullet(
          'Book files and covers on this device are removed from the app '
          '(files another account on this device still uses are kept)',
        ),
        const SizedBox(height: 8),
        Text(
          'If you want to use Bookmunity again later, you will need to '
          'create a new account.',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 24),
        const SectionLabel('Confirm it is you'),
        switch (method) {
          ReauthMethod.password => TextField(
            controller: _password,
            obscureText: _obscure,
            enabled: !_checking,
            autofillHints: const [AutofillHints.password],
            decoration: InputDecoration(
              labelText: 'Password',
              hintText: 'Your current password',
              suffixIcon: IconButton(
                tooltip: _obscure ? 'Show password' : 'Hide password',
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: Icon(
                  _obscure
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
              ),
            ),
          ),
          ReauthMethod.google => Text(
            'You will be asked to choose your Google account again.',
            style: theme.textTheme.bodyMedium,
          ),
          ReauthMethod.unsupported => Text(
            'Please sign out, sign in again, and then delete your account.',
            style: theme.textTheme.bodyMedium,
          ),
        },
        const SizedBox(height: 12),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _understood,
          onChanged: _checking
              ? null
              : (value) => setState(() => _understood = value ?? false),
          title: const Text(
            'I understand that my account and all of its data will be '
            'deleted for good.',
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(
              _error!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        BrutalPressable(
          onPressed: _canDelete ? _delete : null,
          backgroundColor: BrutalColors.red,
          foregroundColor: Colors.white,
          child: Center(
            child: Text(_checking ? 'Checking…' : 'Delete my account'),
          ),
        ),
        const SizedBox(height: 8),
        Center(
          child: TextButton(
            onPressed: _checking ? null : () => Navigator.of(context).pop(),
            child: const Text('Keep my account'),
          ),
        ),
      ],
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(child: Text('•  ', style: style)),
          Expanded(child: Text(text, style: style)),
        ],
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress(this.step);

  final AccountDeletionStep step;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox.square(
              dimension: 28,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(height: 20),
            Text('Deleting your account…', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Semantics(
              liveRegion: true,
              child: Text(step.label, style: theme.textTheme.bodyMedium),
            ),
            const SizedBox(height: 16),
            Text(
              'Please keep the app open until this is done.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
