import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:purchases_flutter/purchases_flutter.dart';

/// The RevenueCat entitlement both Plus plans unlock.
const plusEntitlement = 'plus';

/// RevenueCat public SDK keys, passed at build time:
///
/// ```sh
/// flutter build appbundle \
///   --dart-define=REVENUECAT_GOOGLE_KEY=goog_xxx \
///   --dart-define=REVENUECAT_APPLE_KEY=appl_xxx
/// ```
///
/// Without a key for the platform, Plus is switched off: no paywall, no
/// limits, and no Plus-only themes, so the app behaves as the free app
/// always has.
abstract final class PlusConfig {
  static const googleKey = String.fromEnvironment('REVENUECAT_GOOGLE_KEY');
  static const appleKey = String.fromEnvironment('REVENUECAT_APPLE_KEY');

  /// Debug builds only: `--dart-define=PLUS_PREVIEW=true` runs Plus against
  /// a fake store, so the paywall and the locks can be tried without
  /// RevenueCat or real products.
  static const preview = bool.fromEnvironment('PLUS_PREVIEW');

  static String? get apiKey {
    if (kIsWeb) return null;
    final key = switch (defaultTargetPlatform) {
      TargetPlatform.android => googleKey,
      TargetPlatform.iOS || TargetPlatform.macOS => appleKey,
      _ => '',
    };
    return key.isEmpty ? null : key;
  }
}

enum PlusPeriod { monthly, yearly }

/// One plan as the paywall shows it. [price] is already formatted in the
/// reader's local currency by the store.
class PlusPlan {
  const PlusPlan({
    required this.id,
    required this.period,
    required this.price,
    this.pricePerMonth,
    this.trialDays,
    this.raw,
  });

  final String id;
  final PlusPeriod period;
  final String price;

  /// "$2.50" for the yearly plan, to compare with the monthly price.
  final String? pricePerMonth;

  /// Length of the free trial this reader can still get, if any.
  final int? trialDays;

  /// The store package behind the plan (RevenueCat only).
  final Object? raw;
}

/// What the paywall needs to know after a purchase or restore.
enum PlusPurchaseOutcome { purchased, cancelled, notFound }

class PlusBillingException implements Exception {
  const PlusBillingException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The store, seen from the app. The real one is RevenueCat; tests and
/// the debug preview use their own.
abstract class PlusBilling {
  /// Emits whether the signed-in reader has Plus, whenever it changes
  /// (purchase, renewal, expiry, refund, restore, account switch).
  Stream<bool> get changes;

  /// Ties purchases to the Bookmunity account, so Plus follows the reader
  /// to another phone. Returns whether they have Plus.
  Future<bool> logIn(String uid);

  Future<void> logOut();

  Future<bool> refresh();

  Future<List<PlusPlan>> plans();

  Future<PlusPurchaseOutcome> purchase(PlusPlan plan);

  Future<PlusPurchaseOutcome> restore();
}

class RevenueCatBilling implements PlusBilling {
  RevenueCatBilling(this.apiKey);

  final String apiKey;
  final _changes = StreamController<bool>.broadcast();
  Future<void>? _configured;

  @override
  Stream<bool> get changes => _changes.stream;

  Future<void> _configure(String uid) => _configured ??= () async {
    if (kDebugMode) await Purchases.setLogLevel(LogLevel.info);
    await Purchases.configure(PurchasesConfiguration(apiKey)..appUserID = uid);
    Purchases.addCustomerInfoUpdateListener(
      (info) => _changes.add(_hasPlus(info)),
    );
  }();

  static bool _hasPlus(CustomerInfo info) =>
      info.entitlements.active.containsKey(plusEntitlement);

  @override
  Future<bool> logIn(String uid) async {
    await _configure(uid);
    final result = await Purchases.logIn(uid);
    return _hasPlus(result.customerInfo);
  }

  @override
  Future<void> logOut() async {
    if (_configured == null) return;
    await _configured;
    // Logging out an anonymous user throws; nothing to do then.
    if (await Purchases.isAnonymous) return;
    await Purchases.logOut();
  }

  @override
  Future<bool> refresh() async {
    if (_configured == null) return false;
    await _configured;
    return _hasPlus(await Purchases.getCustomerInfo());
  }

  @override
  Future<List<PlusPlan>> plans() async {
    final offering = (await _guard(Purchases.getOfferings)).current;
    if (offering == null) return const [];
    final monthly = offering.monthly;
    final yearly = offering.annual;
    return [
      if (yearly != null) _plan(yearly, PlusPeriod.yearly),
      if (monthly != null) _plan(monthly, PlusPeriod.monthly),
    ];
  }

  static PlusPlan _plan(Package package, PlusPeriod period) {
    final product = package.storeProduct;
    final trial = product.defaultOption?.freePhase?.billingPeriod;
    return PlusPlan(
      id: product.identifier,
      period: period,
      price: product.priceString,
      pricePerMonth: period == PlusPeriod.yearly
          ? product.pricePerMonthString
          : null,
      trialDays: trial == null ? null : _days(trial),
      raw: package,
    );
  }

  static int _days(Period period) => switch (period.unit) {
    PeriodUnit.day => period.value,
    PeriodUnit.week => period.value * 7,
    PeriodUnit.month => period.value * 30,
    PeriodUnit.year => period.value * 365,
    _ => period.value,
  };

  @override
  Future<PlusPurchaseOutcome> purchase(PlusPlan plan) async {
    final package = plan.raw;
    if (package is! Package) {
      throw const PlusBillingException('This plan is not available.');
    }
    try {
      final result = await Purchases.purchase(PurchaseParams.package(package));
      return _hasPlus(result.customerInfo)
          ? PlusPurchaseOutcome.purchased
          : PlusPurchaseOutcome.notFound;
    } on PlatformException catch (error) {
      if (PurchasesErrorHelper.getErrorCode(error) ==
          PurchasesErrorCode.purchaseCancelledError) {
        return PlusPurchaseOutcome.cancelled;
      }
      throw PlusBillingException(_message(error));
    }
  }

  @override
  Future<PlusPurchaseOutcome> restore() async {
    final info = await _guard(Purchases.restorePurchases);
    return _hasPlus(info)
        ? PlusPurchaseOutcome.purchased
        : PlusPurchaseOutcome.notFound;
  }

  static Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on PlatformException catch (error) {
      throw PlusBillingException(_message(error));
    }
  }

  static String _message(PlatformException error) =>
      switch (PurchasesErrorHelper.getErrorCode(error)) {
        PurchasesErrorCode.networkError =>
          'No connection. Check your internet and try again.',
        PurchasesErrorCode.purchaseNotAllowedError =>
          'Purchases are not allowed on this device.',
        PurchasesErrorCode.paymentPendingError =>
          'Your payment is pending. Plus starts as soon as it goes through.',
        PurchasesErrorCode.productAlreadyPurchasedError =>
          'You already have Plus. Tap "Restore purchases".',
        PurchasesErrorCode.storeProblemError =>
          'The store had a problem. Please try again in a moment.',
        _ => error.message ?? 'Something went wrong. Please try again.',
      };
}

/// Debug-only fake store for trying the paywall: buying flips Plus on for
/// the rest of the session.
class PreviewBilling implements PlusBilling {
  final _changes = StreamController<bool>.broadcast();
  bool _plus = false;

  @override
  Stream<bool> get changes => _changes.stream;

  @override
  Future<bool> logIn(String uid) async => _plus;

  @override
  Future<void> logOut() async => _plus = false;

  @override
  Future<bool> refresh() async => _plus;

  @override
  Future<List<PlusPlan>> plans() async => const [
    PlusPlan(
      id: 'plus_yearly',
      period: PlusPeriod.yearly,
      price: r'$29.99',
      pricePerMonth: r'$2.50',
      trialDays: 7,
    ),
    PlusPlan(
      id: 'plus_monthly',
      period: PlusPeriod.monthly,
      price: r'$3.99',
      trialDays: 7,
    ),
  ];

  @override
  Future<PlusPurchaseOutcome> purchase(PlusPlan plan) async {
    await Future<void>.delayed(const Duration(milliseconds: 600));
    _plus = true;
    _changes.add(true);
    return PlusPurchaseOutcome.purchased;
  }

  @override
  Future<PlusPurchaseOutcome> restore() async =>
      _plus ? PlusPurchaseOutcome.purchased : PlusPurchaseOutcome.notFound;
}
