import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/brutal_widgets.dart';
import '../../../design/formatters.dart';
import '../data/moderation_models.dart';
import '../data/moderation_providers.dart';
import '../data/social_providers.dart';
import 'moderation_widgets.dart';
import 'user_avatar.dart';

/// Settings → Blocked readers: everyone the user blocked, with Unblock.
class BlockedReadersScreen extends ConsumerWidget {
  const BlockedReadersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: const BrutalAppBar(title: 'Blocked readers'),
      body: ref
          .watch(blockedReadersProvider)
          .when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => EmptyState(
              icon: Icons.cloud_off_outlined,
              title: 'Blocked readers could not be loaded',
              message: socialErrorMessage(error),
            ),
            data: (readers) => readers.isEmpty
                ? const EmptyState(
                    icon: Icons.block,
                    title: 'No one is blocked',
                    message:
                        'Block a reader from their profile, or from the menu '
                        'on their posts and comments.',
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: readers.length,
                    itemBuilder: (context, index) =>
                        BlockedReaderTile(reader: readers[index]),
                  ),
          ),
    );
  }
}

class BlockedReaderTile extends ConsumerWidget {
  const BlockedReaderTile({required this.reader, super.key});

  final BlockedReader reader;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final since = reader.createdAt;
    return ListTile(
      leading: UserAvatar(uid: reader.uid),
      title: Text(reader.name),
      subtitle: Text(
        [
          if (reader.username.isNotEmpty) '@${reader.username}',
          if (since != null) 'Blocked ${formatDate(since)}',
        ].join(' · '),
      ),
      trailing: TextButton(
        onPressed: () =>
            unblockReader(context, ref, uid: reader.uid, name: reader.name),
        child: const Text('Unblock'),
      ),
    );
  }
}
