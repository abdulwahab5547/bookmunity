import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/brutal_widgets.dart';
import '../../../core/sync/cloud_settings.dart';
import '../data/pdf_allowance.dart';
import '../data/plus_billing.dart';
import '../data/plus_providers.dart';
import 'paywall_screen.dart';
import 'plus_tag.dart';

/// "Bookmunity Plus" in Settings: what the reader has, the way to the
/// paywall, and Restore purchases (both stores require it). Hidden when
/// this build doesn't sell Plus.
class PlusSettingsSection extends ConsumerWidget {
  const PlusSettingsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(plusOnSaleProvider)) return const SizedBox.shrink();
    final hasPlus = ref.watch(hasPlusProvider);
    final pdfsLeft = PdfAllowance.remaining(
      ref.watch(cloudSettingsProvider),
      DateTime.now(),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionLabel('Bookmunity Plus'),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.workspace_premium_outlined),
          title: Row(
            children: [
              Flexible(child: Text(hasPlus ? 'Your Plus' : 'Get Plus')),
              if (hasPlus) ...[
                const SizedBox(width: 8),
                const PlusTag(label: 'Active'),
              ],
            ],
          ),
          subtitle: Text(
            hasPlus
                ? 'Thank you for supporting Bookmunity'
                : 'Unlimited PDFs, more page colours, a supporter badge · '
                      '$pdfsLeft of ${PdfAllowance.freePerMonth} free PDFs '
                      'left this month',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showPlusPaywall(context),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.restore),
          title: const Text('Restore purchases'),
          subtitle: const Text('Bought Plus on another phone? Get it back'),
          onTap: () => _restore(context, ref),
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  Future<void> _restore(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final billing = ref.read(plusBillingProvider);
    if (billing == null) return;
    try {
      final outcome = await billing.restore();
      await ref.read(plusStateProvider.notifier).refresh();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            outcome == PlusPurchaseOutcome.purchased
                ? 'Plus restored.'
                : 'No Plus subscription found for this store account.',
          ),
        ),
      );
    } on PlusBillingException catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(error.message)));
    }
  }
}
