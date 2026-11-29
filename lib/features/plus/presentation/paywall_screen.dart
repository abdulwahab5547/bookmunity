import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../design/brutal_theme.dart';
import '../../../design/brutal_widgets.dart';
import '../../legal/legal_links.dart';
import '../data/plus_billing.dart';
import '../data/plus_providers.dart';
import 'plus_tag.dart';

/// Opens the paywall. [reason] is a line shown at the top when a locked
/// feature sent the reader here. Returns whether the reader has Plus when
/// the screen closes.
Future<bool> showPlusPaywall(BuildContext context, {String? reason}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => PaywallScreen(reason: reason),
    ),
  );
  return container.read(hasPlusProvider);
}

/// Plus features that work today. Later phases add to this list.
const _plusFeatures = <(IconData, String, String)>[
  (
    Icons.picture_as_pdf_outlined,
    'Unlimited PDF imports',
    'Free readers can convert 3 PDFs a month',
  ),
  (
    Icons.palette_outlined,
    'Four more page colours',
    'Paper, Sage, Dusk and a true-black Night',
  ),
  (
    Icons.workspace_premium_outlined,
    'A supporter badge',
    'Shown next to your name on your profile',
  ),
];

const _comingSoon = [
  'Your own books on every device',
  'Export highlights and notes',
  'A yearly reading recap',
  'Read aloud',
];

class PaywallScreen extends ConsumerStatefulWidget {
  const PaywallScreen({this.reason, super.key});

  final String? reason;

  @override
  ConsumerState<PaywallScreen> createState() => _PaywallScreenState();
}

class _PaywallScreenState extends ConsumerState<PaywallScreen> {
  PlusPlan? selected;
  bool busy = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasPlus = ref.watch(hasPlusProvider);
    final plans = ref.watch(plusPlansProvider);

    return Scaffold(
      appBar: const BrutalAppBar(title: 'Bookmunity Plus'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        children: [
          if (widget.reason != null && !hasPlus) ...[
            BrutalCard(
              backgroundColor: BrutalColors.yellow,
              child: Text(
                widget.reason!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(height: 20),
          ],
          Text(
            hasPlus ? 'You have Plus. Thank you!' : 'Support Bookmunity',
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 6),
          Text(
            hasPlus
                ? 'Your support keeps Bookmunity free for every reader.'
                : 'Everything you use today stays free. Plus adds a few '
                      'extras and keeps the app going.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 20),
          for (final (icon, title, detail) in _plusFeatures)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, color: theme.colorScheme.primary),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: theme.textTheme.titleSmall),
                        Text(detail, style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          Text('Coming to Plus', style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Text(_comingSoon.join(' · '), style: theme.textTheme.bodySmall),
          const SizedBox(height: 24),
          if (hasPlus)
            _ManageSubscription(onTap: _manage)
          else
            plans.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (error, _) => _Problem(
                message: error is PlusBillingException
                    ? error.message
                    : 'Plans could not be loaded. Check your connection.',
                onRetry: () => ref.invalidate(plusPlansProvider),
              ),
              data: (plans) => plans.isEmpty
                  ? _Problem(
                      message: 'Plus is not available in your store yet.',
                      onRetry: () => ref.invalidate(plusPlansProvider),
                    )
                  : _Plans(
                      plans: plans,
                      selected: selected ?? plans.first,
                      busy: busy,
                      onSelect: (plan) => setState(() => selected = plan),
                      onBuy: _buy,
                    ),
            ),
          const SizedBox(height: 12),
          Center(
            child: TextButton(
              onPressed: busy ? null : _restore,
              child: const Text('Restore purchases'),
            ),
          ),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                onPressed: () => openLegalPage(context, termsUrl),
                child: const Text('Terms of Use'),
              ),
              const Text('·'),
              TextButton(
                onPressed: () => openLegalPage(context, privacyUrl),
                child: const Text('Privacy Policy'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _buy(PlusPlan plan) async {
    final billing = ref.read(plusBillingProvider);
    if (billing == null) return;
    setState(() => busy = true);
    try {
      final outcome = await billing.purchase(plan);
      if (!mounted) return;
      switch (outcome) {
        case PlusPurchaseOutcome.purchased:
          await ref.read(plusStateProvider.notifier).refresh();
          if (!mounted) return;
          _say('Welcome to Plus!');
          Navigator.of(context).pop();
        case PlusPurchaseOutcome.cancelled:
          break;
        case PlusPurchaseOutcome.notFound:
          _say(
            'The purchase went through but Plus is not active yet. '
            'Try "Restore purchases" in a minute.',
          );
      }
    } on PlusBillingException catch (error) {
      if (mounted) _say(error.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _restore() async {
    final billing = ref.read(plusBillingProvider);
    if (billing == null) return;
    setState(() => busy = true);
    try {
      final outcome = await billing.restore();
      await ref.read(plusStateProvider.notifier).refresh();
      if (!mounted) return;
      _say(
        outcome == PlusPurchaseOutcome.purchased
            ? 'Plus restored.'
            : 'No Plus subscription found for this store account.',
      );
    } on PlusBillingException catch (error) {
      if (mounted) _say(error.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _manage() async {
    final url = defaultTargetPlatform == TargetPlatform.iOS
        ? Uri.parse('https://apps.apple.com/account/subscriptions')
        : Uri.parse(
            'https://play.google.com/store/account/subscriptions'
            '?package=com.bookmunity.app',
          );
    final opened = await launchUrl(url, mode: LaunchMode.externalApplication);
    if (!opened && mounted) _say('Open your store app to manage Plus.');
  }

  void _say(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));
}

class _Plans extends StatelessWidget {
  const _Plans({
    required this.plans,
    required this.selected,
    required this.busy,
    required this.onSelect,
    required this.onBuy,
  });

  final List<PlusPlan> plans;
  final PlusPlan selected;
  final bool busy;
  final ValueChanged<PlusPlan> onSelect;
  final ValueChanged<PlusPlan> onBuy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final trial = selected.trialDays;
    final per = selected.period == PlusPeriod.yearly ? 'year' : 'month';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final plan in plans)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _PlanCard(
              plan: plan,
              selected: plan.id == selected.id,
              onTap: busy ? null : () => onSelect(plan),
            ),
          ),
        const SizedBox(height: 4),
        BrutalPressable(
          onPressed: busy ? null : () => onBuy(selected),
          child: Center(
            child: busy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    trial != null
                        ? 'Start $trial-day free trial'
                        : 'Subscribe for ${selected.price} a $per',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          [
            if (trial != null)
              'Free for $trial days, then ${selected.price} a $per.'
            else
              '${selected.price} a $per.',
            'Renews automatically until you cancel. Cancel any time in '
                '${defaultTargetPlatform == TargetPlatform.iOS ? 'your App Store settings' : 'Google Play, under Subscriptions'}'
                ', at least 24 hours before it renews.',
          ].join(' '),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({required this.plan, required this.selected, this.onTap});

  final PlusPlan plan;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final yearly = plan.period == PlusPeriod.yearly;
    return Semantics(
      selected: selected,
      button: true,
      child: BrutalCard(
        onTap: onTap,
        backgroundColor: selected ? BrutalColors.yellow : null,
        child: Row(
          children: [
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              color: selected ? BrutalColors.ink : theme.colorScheme.outline,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    yearly ? 'Yearly' : 'Monthly',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: selected ? BrutalColors.ink : null,
                    ),
                  ),
                  Text(
                    yearly && plan.pricePerMonth != null
                        ? '${plan.price} a year · ${plan.pricePerMonth} a month'
                        : '${plan.price} a ${yearly ? 'year' : 'month'}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: selected ? BrutalColors.ink : null,
                    ),
                  ),
                ],
              ),
            ),
            if (yearly)
              const PlusTag(label: 'Best value', color: BrutalColors.green),
          ],
        ),
      ),
    );
  }
}

class _ManageSubscription extends StatelessWidget {
  const _ManageSubscription({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return BrutalPressable(
      onPressed: onTap,
      backgroundColor: Theme.of(context).colorScheme.surface,
      child: const Center(child: Text('Manage subscription')),
    );
  }
}

class _Problem extends StatelessWidget {
  const _Problem({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(message, textAlign: TextAlign.center),
        TextButton(onPressed: onRetry, child: const Text('Try again')),
      ],
    );
  }
}
