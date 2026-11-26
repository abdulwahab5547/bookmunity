import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/brutal_theme.dart';
import '../../../design/brutal_widgets.dart';
import '../data/moderation_models.dart';
import '../data/moderation_providers.dart';
import '../data/social_providers.dart';

// Report and block: the report sheet, the block confirmation and the
// "You've blocked this reader" state. See docs/cloud-data.md#reports-and-blocking.

/// Opens the report sheet for [target]. Never offered on the user's own
/// content.
Future<void> showReportSheet(BuildContext context, ReportTarget target) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ReportSheet(target: target),
    );

/// Asks to confirm, then blocks [reader]. Returns whether they were blocked.
Future<bool> confirmBlock(
  BuildContext context,
  WidgetRef ref,
  ReaderRef reader,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Block ${reader.name}?'),
      content: const Text(blockExplanation),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: BrutalColors.red),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Block'),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return false;
  return blockReader(context, ref, reader);
}

/// Blocks [reader] without asking, with a confirmation message.
Future<bool> blockReader(
  BuildContext context,
  WidgetRef ref,
  ReaderRef reader,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref.read(moderationProvider).block(reader);
    messenger.showSnackBar(
      SnackBar(content: Text('You blocked ${reader.name}.')),
    );
    return true;
  } catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(socialErrorMessage(error))));
    return false;
  }
}

/// Unblocks [uid], with a confirmation message.
Future<void> unblockReader(
  BuildContext context,
  WidgetRef ref, {
  required String uid,
  required String name,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref.read(moderationProvider).unblock(uid);
    messenger.showSnackBar(SnackBar(content: Text('You unblocked $name.')));
  } catch (error) {
    messenger.showSnackBar(SnackBar(content: Text(socialErrorMessage(error))));
  }
}

const blockExplanation =
    'They won’t be able to comment on or react to your posts, see your '
    'friends-only posts or send you friend requests. You won’t see their '
    'posts, comments or reviews. If you are friends, you will be removed '
    'from each other’s friends. They are not told.';

/// Choices offered by [showContentActions].
enum ContentAction { report, block, delete }

/// A small sheet of actions for a comment (long-press or its menu button).
Future<ContentAction?> showContentActions(
  BuildContext context, {
  required String noun,
  String? blockName,
  bool canDelete = false,
}) => showModalBottomSheet<ContentAction>(
  context: context,
  builder: (context) => SafeArea(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (blockName != null) ...[
          ListTile(
            leading: const Icon(Icons.flag_outlined),
            title: Text('Report $noun'),
            onTap: () => Navigator.pop(context, ContentAction.report),
          ),
          ListTile(
            leading: const Icon(Icons.block),
            title: Text('Block $blockName'),
            onTap: () => Navigator.pop(context, ContentAction.block),
          ),
        ],
        if (canDelete)
          ListTile(
            leading: const Icon(Icons.delete_outline, color: BrutalColors.red),
            title: Text('Delete $noun'),
            onTap: () => Navigator.pop(context, ContentAction.delete),
          ),
      ],
    ),
  ),
);

/// Pick a reason, add optional details, send. Then thanks the reader and
/// offers to block the author too.
class ReportSheet extends ConsumerStatefulWidget {
  const ReportSheet({required this.target, super.key});

  final ReportTarget target;

  @override
  ConsumerState<ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends ConsumerState<ReportSheet> {
  final _details = TextEditingController();
  ReportReason? _reason;
  bool _sending = false;
  bool _sent = false;
  bool _blocking = false;

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final reason = _reason;
    if (reason == null) return;
    setState(() => _sending = true);
    try {
      await ref
          .read(moderationProvider)
          .report(widget.target, reason, details: _details.text);
      if (mounted) setState(() => _sent = true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(socialErrorMessage(error))));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _block() async {
    setState(() => _blocking = true);
    final blocked = await blockReader(context, ref, widget.target.reader);
    if (!mounted) return;
    setState(() => _blocking = false);
    if (blocked) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: _sent ? _thanks(context) : _form(context),
      ),
    );
  }

  Widget _form(BuildContext context) {
    final theme = Theme.of(context);
    final noun = widget.target.type.noun;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Report this $noun', style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(
          'Your report is private. ${widget.target.reader.name} is not told '
          'who sent it.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        RadioGroup<ReportReason>(
          groupValue: _reason,
          onChanged: (value) => setState(() => _reason = value),
          child: Column(
            children: [
              for (final reason in ReportReason.values)
                RadioListTile<ReportReason>(
                  value: reason,
                  title: Text(reason.label),
                  contentPadding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        TextField(
          controller: _details,
          maxLines: 3,
          minLines: 2,
          maxLength: ModerationLimits.details,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'Details (optional)',
            hintText: 'Anything that helps us understand the problem',
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            const Spacer(),
            BrutalPressable(
              onPressed: _reason == null || _sending ? null : _send,
              backgroundColor: BrutalColors.red,
              foregroundColor: BrutalColors.ink,
              child: _sending
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Send report'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _thanks(BuildContext context) {
    final theme = Theme.of(context);
    final target = widget.target;
    final name = target.reader.name;
    final alreadyBlocked = ref
        .watch(blockedUidsProvider)
        .contains(target.reader.uid);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.check_circle_outline, color: BrutalColors.green),
        const SizedBox(height: 8),
        Text('Thanks for letting us know', style: theme.textTheme.titleLarge),
        const SizedBox(height: 6),
        Text(
          target.type == ReportTargetType.profile
              ? 'We will review this reader. Their profile is now hidden '
                    'for you.'
              : 'We will review this ${target.type.noun}. You won’t see it '
                    'any more.',
          style: theme.textTheme.bodyMedium,
        ),
        if (!alreadyBlocked) ...[
          const SizedBox(height: 16),
          Text(
            'Block $name too to stop seeing anything from them.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: BrutalColors.red,
              ),
              onPressed: _blocking ? null : _block,
              icon: const Icon(Icons.block, size: 18),
              label: Text('Also block $name'),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: BrutalPressable(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ),
      ],
    );
  }
}

/// Shown instead of a blocked reader's profile.
class BlockedReaderState extends ConsumerWidget {
  const BlockedReaderState({required this.uid, required this.name, super.key});

  final String uid;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return EmptyState(
      icon: Icons.block,
      title: 'You’ve blocked this reader',
      message:
          'You won’t see $name’s posts, comments or reviews, and they can’t '
          'interact with you.',
      action: BrutalPressable(
        onPressed: () => unblockReader(context, ref, uid: uid, name: name),
        child: const Text('Unblock'),
      ),
    );
  }
}
