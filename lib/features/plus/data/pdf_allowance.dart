import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/cloud_settings.dart';
import 'plus_providers.dart';

/// Free readers can import [PdfAllowance.freePerMonth] PDFs a calendar
/// month; Plus readers have no limit. Free classics downloaded from
/// Discover never count, and neither does a PDF already in the library.
///
/// The count lives in the account's synced settings, so it follows the
/// reader across devices. Conversion runs on the phone, so this nudges
/// rather than polices.
abstract final class PdfAllowance {
  static const freePerMonth = 3;

  static const monthKey = 'pdf_imports_month';
  static const countKey = 'pdf_imports_count';

  static String monthOf(DateTime now) =>
      '${now.year}-${now.month.toString().padLeft(2, '0')}';

  /// PDFs imported so far in [now]'s month.
  static int used(CloudSettings settings, DateTime now) {
    if (settings.get<String>(monthKey) != monthOf(now)) return 0;
    return settings.get<num>(countKey)?.toInt() ?? 0;
  }

  static int remaining(CloudSettings settings, DateTime now) =>
      (freePerMonth - used(settings, now)).clamp(0, freePerMonth);

  /// The settings to write after one more PDF import.
  static Map<String, Object> afterImport(
    CloudSettings settings,
    DateTime now,
  ) => {monthKey: monthOf(now), countKey: used(settings, now) + 1};
}

/// Whether the reader may import another PDF right now.
bool canImportPdf(WidgetRef ref, {DateTime? now}) => _canImport(
  locked: ref.read(plusLockedProvider),
  unknown: ref.read(plusStateProvider) == PlusState.unknown,
  settings: ref.read(cloudSettingsProvider),
  now: now ?? DateTime.now(),
);

bool _canImport({
  required bool locked,
  required bool unknown,
  required CloudSettings settings,
  required DateTime now,
}) {
  // Not knowing (offline at first launch) never blocks a paying reader.
  if (!locked || unknown) return true;
  return PdfAllowance.remaining(settings, now) > 0;
}

/// Counts one PDF import (for every reader, so the number is right if
/// Plus lapses later in the month).
void recordPdfImport(WidgetRef ref, {DateTime? now}) {
  final store = ref.read(cloudSettingsProvider.notifier);
  store.setAll(
    PdfAllowance.afterImport(
      ref.read(cloudSettingsProvider),
      now ?? DateTime.now(),
    ),
  );
}
