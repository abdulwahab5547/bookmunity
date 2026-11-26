import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/cloud_settings.dart';
import 'community_providers.dart';
import 'moderation_models.dart';
import 'social_providers.dart';

/// Readers the user blocked (`users/{me}/blocked`), newest first.
final blockedReadersProvider = StreamProvider<List<BlockedReader>>((ref) {
  final repository = ref.watch(socialRepositoryProvider);
  return repository?.watchBlocked() ?? Stream.value(const []);
});

/// Uids of blocked readers (empty until loaded or when signed out).
final blockedUidsProvider = Provider<Set<String>>((ref) {
  final blocked =
      ref.watch(blockedReadersProvider).valueOrNull ?? const <BlockedReader>[];
  return {for (final reader in blocked) reader.uid};
});

/// Cloud settings key holding the [HiddenKeys] of items the user reported,
/// so they stay hidden on every device.
const hiddenContentSetting = 'hidden_reported';

/// Items the user reported and no longer sees.
final hiddenContentProvider = Provider<Set<String>>((ref) {
  final stored =
      ref.watch(cloudSettingsProvider).get<List>(hiddenContentSetting) ??
      const [];
  return {
    for (final key in stored)
      if (key is String) key,
  };
});

/// Everything hidden from the user: blocked readers and reported items.
final contentFilterProvider = Provider<ContentFilter>(
  (ref) => ContentFilter(
    blocked: ref.watch(blockedUidsProvider),
    hidden: ref.watch(hiddenContentProvider),
  ),
);

/// Report, block and unblock, usable from widgets via
/// `ref.read(moderationProvider)`.
final moderationProvider = Provider<Moderation>(Moderation.new);

class Moderation {
  Moderation(this._ref);

  final Ref _ref;

  /// Files a report and hides the item from the user straight away.
  Future<void> report(
    ReportTarget target,
    ReportReason reason, {
    String details = '',
  }) async {
    final repository = _ref.read(socialRepositoryProvider);
    if (repository == null) throw StateError('Sign in to report content.');
    await repository.report(target, reason, details: details);
    hide(target.hiddenKey);
  }

  /// Blocks [reader]: ends any friendship and pending requests, and hides
  /// their posts, comments, reviews and profile.
  Future<void> block(ReaderRef reader) async {
    final repository = _ref.read(socialRepositoryProvider);
    if (repository == null) throw StateError('Sign in to block readers.');
    await repository.block(reader);
    // Profiles and counts that depended on the friendship reload.
    _ref.read(communityRevisionProvider.notifier).state++;
  }

  Future<void> unblock(String uid) async {
    final repository = _ref.read(socialRepositoryProvider);
    if (repository == null) return;
    await repository.unblock(uid);
    _ref.read(communityRevisionProvider.notifier).state++;
  }

  /// Hides one reported item (newest kept when the list is full).
  void hide(String key) {
    final current = _stored()..remove(key);
    final next = [...current, key];
    final overflow = next.length - ModerationLimits.hiddenItems;
    _ref
        .read(cloudSettingsProvider.notifier)
        .set(
          hiddenContentSetting,
          overflow > 0 ? next.sublist(overflow) : next,
        );
  }

  /// Shows a hidden item again (e.g. "View profile anyway").
  void unhide(String key) {
    final current = _stored();
    if (!current.remove(key)) return;
    _ref
        .read(cloudSettingsProvider.notifier)
        .set(hiddenContentSetting, current);
  }

  List<String> _stored() => [
    for (final key
        in _ref.read(cloudSettingsProvider).get<List>(hiddenContentSetting) ??
            const [])
      if (key is String) key,
  ];
}
