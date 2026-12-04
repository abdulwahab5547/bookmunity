import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../controllers/auth_controller.dart';
import '../core/sync/sync_providers.dart';
import '../design/brutal_theme.dart';
import '../design/brutal_widgets.dart';
import '../features/account/presentation/delete_account_section.dart';
import '../features/dictionary/dictionaries_screen.dart';
import '../features/legal/legal_links.dart';
import '../features/notifications/notification_settings_section.dart';
import '../features/notifications/push_messages.dart';
import '../features/plus/presentation/plus_settings_section.dart';
import '../features/reader/presentation/widgets/reader_settings_sheet.dart';
import '../features/social/data/social_providers.dart';
import '../features/social/presentation/blocked_readers_screen.dart';
import '../features/social/presentation/friends_screen.dart';
import '../features/social/presentation/my_profile_screen.dart';
import '../features/social/presentation/user_avatar.dart';
import '../providers/app_providers.dart';
import '../providers/settings_providers.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final user = ref.watch(authUserProvider).valueOrNull;
    final profile = ref.watch(myProfileProvider).valueOrNull;
    final themeMode = ref.watch(appThemeModeProvider);
    final reader = ref.watch(settingsProvider);
    final shareActivity = ref.watch(shareActivityProvider);

    return Scaffold(
      appBar: const BrutalAppBar(title: 'Settings'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          BrutalCard(
            onTap: profile == null
                ? null
                : () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const MyProfileScreen()),
                  ),
            child: Row(
              children: [
                if (user != null)
                  UserAvatar(
                    uid: user.uid,
                    hasPhoto: profile?.hasPhoto ?? false,
                    size: 48,
                  )
                else
                  const CircleAvatar(
                    radius: 24,
                    backgroundColor: BrutalColors.blue,
                    child: Icon(Icons.person_outline, color: Colors.white),
                  ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        profile?.displayName ??
                            (user?.displayName?.isNotEmpty == true
                                ? user!.displayName!
                                : 'Reader'),
                        style: theme.textTheme.titleMedium,
                      ),
                      Text(
                        [
                          if (profile != null) '@${profile.username}',
                          if (user?.email != null) user!.email!,
                        ].join(' · '),
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          const SectionLabel('Appearance'),
          SegmentedButton<ThemeMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: ThemeMode.system,
                icon: Icon(Icons.brightness_auto_outlined),
                label: Text('System'),
              ),
              ButtonSegment(
                value: ThemeMode.light,
                icon: Icon(Icons.light_mode_outlined),
                label: Text('Light'),
              ),
              ButtonSegment(
                value: ThemeMode.dark,
                icon: Icon(Icons.dark_mode_outlined),
                label: Text('Dark'),
              ),
            ],
            selected: {themeMode},
            onSelectionChanged: (value) =>
                ref.read(appThemeModeProvider.notifier).set(value.first),
          ),
          const SizedBox(height: 24),
          const SectionLabel('Reading'),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.text_fields),
            title: const Text('Text, page colour and layout'),
            subtitle: Text(
              '${reader.fontSize.round()} pt · '
              '${reader.flow == ReaderFlow.paginated ? 'Pages' : 'Scroll'} · '
              '${reader.theme.label}',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showReaderSettingsSheet(context),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.translate),
            title: const Text('Dictionaries'),
            subtitle: const Text('English built in · download more languages'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const DictionariesScreen()),
            ),
          ),
          const SizedBox(height: 16),
          const NotificationSettingsSection(),
          const SizedBox(height: 16),
          const SectionLabel('Friends and privacy'),
          if (profile == null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.alternate_email),
              title: const Text('Choose a username'),
              subtitle: const Text('Needed for friends and reviews'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const FriendsScreen())),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.share_outlined),
            title: const Text('Share reading activity with friends'),
            subtitle: const Text(
              'Books you start and finish, badges and reviews',
            ),
            value: shareActivity,
            onChanged: (value) =>
                ref.read(shareActivityProvider.notifier).set(value),
          ),
          if (profile != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.block),
              title: const Text('Blocked readers'),
              subtitle: const Text('People you blocked, and unblocking them'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const BlockedReadersScreen()),
              ),
            ),
          const SizedBox(height: 16),
          const SectionLabel('Library'),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.refresh),
            title: const Text('Refresh all book details'),
            subtitle: const Text(
              'Re-read titles, authors, covers and genres from your files',
            ),
            onTap: () => _refreshAll(context, ref),
          ),
          const SizedBox(height: 16),
          const PlusSettingsSection(),
          const LegalLinksSection(),
          const SizedBox(height: 24),
          BrutalPressable(
            onPressed: () => _logout(context, ref),
            backgroundColor: theme.colorScheme.surface,
            foregroundColor: BrutalColors.red,
            child: const Center(child: Text('Log out')),
          ),
          const DeleteAccountSection(),
        ],
      ),
    );
  }

  Future<void> _refreshAll(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final service = await ref.read(importServiceProvider.future);
      final count = await service.refreshAllMetadata();
      messenger.showSnackBar(
        SnackBar(
          content: Text('Refreshed $count book${count == 1 ? '' : 's'}.'),
        ),
      );
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('Refresh failed: $error')));
    }
  }

  Future<void> _logout(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Log out?'),
        content: const Text(
          'Your library, highlights, stats and badges are saved to your '
          'account and come back when you log in again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Log out'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    // Send anything not yet uploaded while the account can still write.
    await flushSync(ref);
    await forgetPushDevice(ref);
    await AuthController().logout();
    if (context.mounted) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }
}
