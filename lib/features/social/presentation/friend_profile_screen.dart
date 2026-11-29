import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/brutal_theme.dart';
import '../../../design/brutal_widgets.dart';
import '../../../design/formatters.dart';
import '../../plus/presentation/plus_tag.dart';
import '../data/moderation_models.dart';
import '../data/moderation_providers.dart';
import '../data/social_models.dart';
import '../data/social_providers.dart';
import 'moderation_widgets.dart';
import 'my_profile_screen.dart';
import 'reader_profile.dart';
import 'user_avatar.dart';

enum _ProfileAction { report, block, unblock, removeFriend }

/// Public profile of any reader: shelves, ratings, quotes, updates and
/// badges. Friends also see friends-only posts; others get an "Add friend"
/// action. The menu reports or blocks the reader; a blocked reader's
/// profile only offers Unblock.
class FriendProfileScreen extends ConsumerWidget {
  const FriendProfileScreen({required this.uid, super.key});

  final String uid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(myProfileProvider).valueOrNull;
    if (me != null && me.uid == uid) return const MyProfileScreen();

    final profile = ref.watch(profileProvider(uid));
    final friends = ref.watch(friendsProvider).valueOrNull ?? const <Friend>[];
    final isFriend = friends.any((friend) => friend.uid == uid);
    final filter = ref.watch(contentFilterProvider);
    final blocked = filter.isBlocked(uid);
    final reported = filter.hidden.contains(HiddenKeys.profile(uid));
    final loaded = profile.valueOrNull;
    final blockedEntry = ref
        .watch(blockedReadersProvider)
        .valueOrNull
        ?.where((reader) => reader.uid == uid)
        .firstOrNull;
    final name = loaded?.displayName ?? blockedEntry?.name ?? 'this reader';
    return Scaffold(
      appBar: BrutalAppBar(
        title: blocked ? 'Reader' : loaded?.displayName ?? 'Reader',
        actions: [
          if (me != null && (loaded != null || blocked))
            PopupMenuButton<_ProfileAction>(
              tooltip: 'Reader options',
              onSelected: (action) => switch (action) {
                _ProfileAction.report => showReportSheet(
                  context,
                  ReportTarget.profile(loaded!),
                ),
                _ProfileAction.block => confirmBlock(
                  context,
                  ref,
                  ReportTarget.profile(loaded!).reader,
                ),
                _ProfileAction.unblock => unblockReader(
                  context,
                  ref,
                  uid: uid,
                  name: name,
                ),
                _ProfileAction.removeFriend => _unfriend(context, ref),
              },
              itemBuilder: (_) => [
                if (isFriend && !blocked)
                  const PopupMenuItem(
                    value: _ProfileAction.removeFriend,
                    child: Text('Remove friend'),
                  ),
                if (loaded != null)
                  const PopupMenuItem(
                    value: _ProfileAction.report,
                    child: Text('Report reader'),
                  ),
                if (blocked)
                  const PopupMenuItem(
                    value: _ProfileAction.unblock,
                    child: Text('Unblock reader'),
                  )
                else if (loaded != null)
                  const PopupMenuItem(
                    value: _ProfileAction.block,
                    child: Text('Block reader'),
                  ),
              ],
            ),
        ],
      ),
      body: blocked
          ? BlockedReaderState(uid: uid, name: name)
          : reported
          ? _ReportedProfileState(uid: uid, name: name)
          : profile.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => EmptyState(
                icon: Icons.cloud_off_outlined,
                title: 'Profile unavailable',
                message: socialErrorMessage(error),
              ),
              data: (value) {
                if (value == null) {
                  return const EmptyState(
                    icon: Icons.person_off_outlined,
                    title: 'This profile no longer exists',
                  );
                }
                return ReaderProfileView(
                  profile: value,
                  action: !isFriend && me != null
                      ? _FriendAction(me: me, other: value)
                      : null,
                );
              },
            ),
    );
  }

  Future<void> _unfriend(BuildContext context, WidgetRef ref) async {
    final name =
        ref.read(profileProvider(uid)).valueOrNull?.displayName ??
        'this friend';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove $name?'),
        content: const Text(
          'You will no longer see each other’s friends-only posts. You can '
          'send a new '
          'request later.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(socialRepositoryProvider)!.removeFriend(uid);
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text(socialErrorMessage(error))),
      );
    }
  }
}

/// Add / pending / accept, depending on the request state between us.
class _FriendAction extends ConsumerWidget {
  const _FriendAction({required this.me, required this.other});

  final Profile me;
  final Profile other;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final outgoing =
        ref.watch(outgoingRequestsProvider).valueOrNull ??
        const <FriendRequest>[];
    final incoming =
        ref.watch(incomingRequestsProvider).valueOrNull ??
        const <FriendRequest>[];
    final sent = outgoing.where((r) => r.toUid == other.uid).firstOrNull;
    final received = incoming.where((r) => r.fromUid == other.uid).firstOrNull;
    final repository = ref.watch(socialRepositoryProvider)!;

    Future<void> run(Future<void> Function() action) async {
      final messenger = ScaffoldMessenger.of(context);
      try {
        await action();
      } catch (error) {
        messenger.showSnackBar(
          SnackBar(content: Text(socialErrorMessage(error))),
        );
      }
    }

    if (received != null) {
      return BrutalPressable(
        onPressed: () => run(() => repository.acceptRequest(received, me: me)),
        backgroundColor: BrutalColors.green,
        child: const Center(child: Text('Accept friend request')),
      );
    }
    if (sent != null) {
      return OutlinedButton.icon(
        onPressed: () => run(() => repository.deleteRequest(sent)),
        icon: const Icon(Icons.hourglass_top, size: 18),
        label: const Text('Request sent · tap to cancel'),
      );
    }
    return BrutalPressable(
      onPressed: () => run(() => repository.sendRequest(me: me, to: other)),
      backgroundColor: BrutalColors.blue,
      foregroundColor: Colors.white,
      child: const Center(child: Text('Add friend')),
    );
  }
}

/// Avatar, names, bio and join date. Shared with [MyProfileScreen].
class ProfileHeader extends StatelessWidget {
  const ProfileHeader({required this.profile, this.avatar, super.key});

  final Profile profile;

  /// Replaces the plain avatar (the own-profile screen adds an edit badge).
  final Widget? avatar;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        avatar ??
            UserAvatar(uid: profile.uid, hasPhoto: profile.hasPhoto, size: 96),
        const SizedBox(height: 12),
        Text(
          profile.displayName,
          style: theme.textTheme.titleLarge,
          textAlign: TextAlign.center,
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('@${profile.username}', style: theme.textTheme.bodySmall),
            if (profile.plus) ...[
              const SizedBox(width: 6),
              const PlusTag.supporter(),
            ],
          ],
        ),
        if (profile.bio.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            profile.bio,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
        ],
        if (profile.createdAt != null) ...[
          const SizedBox(height: 6),
          Text(
            'Reading on Bookmunity since ${formatDate(profile.createdAt!)}',
            style: theme.textTheme.labelSmall,
          ),
        ],
      ],
    );
  }
}

/// Shown instead of a profile the user reported, until they choose to see
/// it again or block the reader.
class _ReportedProfileState extends ConsumerWidget {
  const _ReportedProfileState({required this.uid, required this.name});

  final String uid;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return EmptyState(
      icon: Icons.flag_outlined,
      title: 'You reported this reader',
      message: 'Thanks for letting us know. $name’s profile is hidden for you.',
      action: TextButton(
        onPressed: () =>
            ref.read(moderationProvider).unhide(HiddenKeys.profile(uid)),
        child: const Text('View profile anyway'),
      ),
    );
  }
}
