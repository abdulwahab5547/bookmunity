import 'dart:async';

import 'package:bookmunity/core/sync/cloud_settings.dart';
import 'package:bookmunity/core/sync/current_user.dart';
import 'package:bookmunity/features/plus/data/pdf_allowance.dart';
import 'package:bookmunity/features/plus/data/plus_billing.dart';
import 'package:bookmunity/features/plus/data/plus_providers.dart';
import 'package:bookmunity/providers/settings_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A store whose answers the test controls.
class FakeBilling implements PlusBilling {
  final _changes = StreamController<bool>.broadcast();
  final plusAccounts = <String>{};
  final loggedIn = <String?>[];
  Object? logInError;

  @override
  Stream<bool> get changes => _changes.stream;

  void emit(bool hasPlus) => _changes.add(hasPlus);

  @override
  Future<bool> logIn(String uid) async {
    loggedIn.add(uid);
    if (logInError != null) throw logInError!;
    return plusAccounts.contains(uid);
  }

  @override
  Future<void> logOut() async => loggedIn.add(null);

  @override
  Future<bool> refresh() async =>
      loggedIn.isNotEmpty && plusAccounts.contains(loggedIn.last);

  @override
  Future<List<PlusPlan>> plans() async => const [];

  @override
  Future<PlusPurchaseOutcome> purchase(PlusPlan plan) async =>
      PlusPurchaseOutcome.purchased;

  @override
  Future<PlusPurchaseOutcome> restore() async => PlusPurchaseOutcome.notFound;
}

CloudSettings settingsOf(Map<String, Object?> values) =>
    CloudSettings(values: values, loaded: true);

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('PDF allowance', () {
    final march = DateTime(2027, 3, 14);

    test('a new reader has the full monthly allowance', () {
      expect(PdfAllowance.used(settingsOf({}), march), 0);
      expect(PdfAllowance.remaining(settingsOf({}), march), 3);
    });

    test('counts imports within the month', () {
      var values = <String, Object?>{};
      for (var i = 0; i < 2; i++) {
        values = {
          ...values,
          ...PdfAllowance.afterImport(settingsOf(values), march),
        };
      }
      expect(values, {
        PdfAllowance.monthKey: '2027-03',
        PdfAllowance.countKey: 2,
      });
      expect(PdfAllowance.remaining(settingsOf(values), march), 1);
    });

    test('a new month starts again at zero', () {
      final values = {
        PdfAllowance.monthKey: '2027-03',
        PdfAllowance.countKey: 3,
      };
      expect(PdfAllowance.remaining(settingsOf(values), march), 0);
      final april = DateTime(2027, 4, 1);
      expect(PdfAllowance.remaining(settingsOf(values), april), 3);
      expect(PdfAllowance.afterImport(settingsOf(values), april), {
        PdfAllowance.monthKey: '2027-04',
        PdfAllowance.countKey: 1,
      });
    });

    test('never goes below zero', () {
      final values = {
        PdfAllowance.monthKey: '2027-03',
        PdfAllowance.countKey: 9,
      };
      expect(PdfAllowance.remaining(settingsOf(values), march), 0);
    });
  });

  group('Plus state', () {
    late FakeBilling billing;
    late ProviderContainer container;
    late StateController<String?> uid;

    setUp(() {
      billing = FakeBilling();
      final uidState = StateProvider<String?>((ref) => null);
      container = ProviderContainer(
        overrides: [
          plusBillingProvider.overrideWithValue(billing),
          currentUidProvider.overrideWith((ref) => ref.watch(uidState)),
        ],
      );
      uid = container.read(uidState.notifier);
      container.listen(plusStateProvider, (_, _) {});
    });

    tearDown(() => container.dispose());

    test('without a store key nothing is on sale or locked', () {
      final off = ProviderContainer(
        overrides: [plusBillingProvider.overrideWithValue(null)],
      );
      addTearDown(off.dispose);
      expect(off.read(plusOnSaleProvider), isFalse);
      expect(off.read(plusLockedProvider), isFalse);
      expect(off.read(plusLapsedProvider), isFalse);
    });

    test('follows the signed-in account', () async {
      billing.plusAccounts.add('alice');
      uid.state = 'alice';
      await settle();
      expect(billing.loggedIn, ['alice']);
      expect(container.read(plusStateProvider), PlusState.plus);
      expect(container.read(plusLockedProvider), isFalse);

      uid.state = 'bob';
      await settle();
      expect(container.read(plusStateProvider), PlusState.free);
      expect(container.read(plusLockedProvider), isTrue);
      expect(container.read(plusLapsedProvider), isTrue);

      uid.state = null;
      await settle();
      expect(billing.loggedIn.last, isNull);
      expect(container.read(plusStateProvider), PlusState.free);
    });

    test('store updates (purchase, expiry) change the state', () async {
      uid.state = 'alice';
      await settle();
      expect(container.read(hasPlusProvider), isFalse);
      billing.emit(true);
      await settle();
      expect(container.read(hasPlusProvider), isTrue);
      billing.emit(false);
      await settle();
      expect(container.read(hasPlusProvider), isFalse);
    });

    test('an offline start stays unknown and takes nothing away', () async {
      billing.logInError = Exception('offline');
      uid.state = 'alice';
      await settle();
      expect(container.read(plusStateProvider), PlusState.unknown);
      expect(container.read(plusLapsedProvider), isFalse);
    });
  });

  group('Plus page colours', () {
    final night = settingsOf({'reader_theme': 'night'});

    test('are kept while Plus is active or not yet known', () {
      expect(SettingsNotifier.fromMap(night).theme, ReaderTheme.night);
    });

    test('fall back to Light once Plus has lapsed', () {
      expect(
        SettingsNotifier.fromMap(night, plusLapsed: true).theme,
        ReaderTheme.light,
      );
      final sepia = settingsOf({'reader_theme': 'sepia'});
      expect(
        SettingsNotifier.fromMap(sepia, plusLapsed: true).theme,
        ReaderTheme.sepia,
      );
    });

    test('only the four new colours are Plus', () {
      expect(
        [
          for (final theme in ReaderTheme.values)
            if (theme.isPlus) theme,
        ],
        [
          ReaderTheme.paper,
          ReaderTheme.sage,
          ReaderTheme.dusk,
          ReaderTheme.night,
        ],
      );
    });
  });
}
