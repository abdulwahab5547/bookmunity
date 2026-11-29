import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/current_user.dart';
import 'plus_billing.dart';

/// The store connection, or null when Plus is switched off for this build
/// (no RevenueCat key). Overridden in tests.
final plusBillingProvider = Provider<PlusBilling?>((ref) {
  if (kDebugMode && PlusConfig.preview) return PreviewBilling();
  final key = PlusConfig.apiKey;
  return key == null ? null : RevenueCatBilling(key);
});

/// Whether this build sells Plus at all. When false the app shows no
/// paywall and locks nothing.
final plusOnSaleProvider = Provider<bool>(
  (ref) => ref.watch(plusBillingProvider) != null,
);

enum PlusState {
  /// Not known yet (starting up, no connection on first launch).
  unknown,
  free,
  plus,
}

final plusStateProvider = StateNotifierProvider<PlusStateNotifier, PlusState>((
  ref,
) {
  final notifier = PlusStateNotifier(ref.watch(plusBillingProvider));
  notifier.follow(ref.read(currentUidProvider));
  ref.listen<String?>(currentUidProvider, (_, uid) => notifier.follow(uid));
  return notifier;
});

/// True only when the reader is known to have Plus.
final hasPlusProvider = Provider<bool>(
  (ref) => ref.watch(plusStateProvider) == PlusState.plus,
);

/// True when Plus is on sale and the reader doesn't have it, so Plus
/// features are locked. While the state is still unknown nothing is
/// taken away (see [plusLapsedProvider]).
final plusLockedProvider = Provider<bool>(
  (ref) => ref.watch(plusOnSaleProvider) && !ref.watch(hasPlusProvider),
);

/// True when the reader is known not to have Plus. Used to fall back from
/// Plus-only choices (such as a page theme) without flicker at startup.
final plusLapsedProvider = Provider<bool>(
  (ref) =>
      ref.watch(plusOnSaleProvider) &&
      ref.watch(plusStateProvider) == PlusState.free,
);

class PlusStateNotifier extends StateNotifier<PlusState> {
  PlusStateNotifier(this._billing)
    : super(_billing == null ? PlusState.free : PlusState.unknown) {
    _subscription = _billing?.changes.listen(_set);
  }

  final PlusBilling? _billing;
  StreamSubscription<bool>? _subscription;
  String? _uid;

  void _set(bool hasPlus) {
    if (mounted) state = hasPlus ? PlusState.plus : PlusState.free;
  }

  /// Logs the store in as the signed-in Bookmunity account.
  Future<void> follow(String? uid) async {
    final billing = _billing;
    if (billing == null || uid == _uid) return;
    _uid = uid;
    if (mounted) state = uid == null ? PlusState.free : PlusState.unknown;
    try {
      if (uid == null) {
        await billing.logOut();
      } else {
        final hasPlus = await billing.logIn(uid);
        if (_uid == uid) _set(hasPlus);
      }
    } catch (error) {
      // Offline on first launch: stay unknown, nothing is locked away.
      debugPrint('Plus: could not check the subscription: $error');
    }
  }

  Future<void> refresh() async {
    final billing = _billing;
    if (billing == null || _uid == null) return;
    try {
      _set(await billing.refresh());
    } catch (error) {
      debugPrint('Plus: refresh failed: $error');
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }
}

/// The plans on the paywall, priced by the store.
final plusPlansProvider = FutureProvider.autoDispose<List<PlusPlan>>((
  ref,
) async {
  final billing = ref.watch(plusBillingProvider);
  if (billing == null) return const [];
  return billing.plans();
});
