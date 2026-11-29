import 'dart:async';

import 'package:bookmunity/core/sync/current_user.dart';
import 'package:bookmunity/design/brutal_theme.dart';
import 'package:bookmunity/features/plus/data/plus_billing.dart';
import 'package:bookmunity/features/plus/data/plus_providers.dart';
import 'package:bookmunity/features/plus/presentation/paywall_screen.dart';
import 'package:bookmunity/features/reader/presentation/widgets/reader_settings_sheet.dart';
import 'package:bookmunity/providers/settings_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class ShopBilling implements PlusBilling {
  final _changes = StreamController<bool>.broadcast();
  bool plus = false;
  final bought = <String>[];

  @override
  Stream<bool> get changes => _changes.stream;

  @override
  Future<bool> logIn(String uid) async => plus;

  @override
  Future<void> logOut() async {}

  @override
  Future<bool> refresh() async => plus;

  @override
  Future<List<PlusPlan>> plans() async => const [
    PlusPlan(
      id: 'plus_yearly',
      period: PlusPeriod.yearly,
      price: r'$29.99',
      pricePerMonth: r'$2.50',
      trialDays: 7,
    ),
    PlusPlan(id: 'plus_monthly', period: PlusPeriod.monthly, price: r'$3.99'),
  ];

  @override
  Future<PlusPurchaseOutcome> purchase(PlusPlan plan) async {
    bought.add(plan.id);
    plus = true;
    _changes.add(true);
    return PlusPurchaseOutcome.purchased;
  }

  @override
  Future<PlusPurchaseOutcome> restore() async => PlusPurchaseOutcome.notFound;
}

Widget app(ShopBilling billing, Widget Function(BuildContext) home) =>
    ProviderScope(
      overrides: [
        plusBillingProvider.overrideWithValue(billing),
        currentUidProvider.overrideWith((ref) => 'alice'),
      ],
      child: MaterialApp(
        theme: brutalTheme(dark: false),
        home: Scaffold(body: Builder(builder: home)),
      ),
    );

void main() {
  testWidgets('the paywall shows prices, renewal terms and buys a plan', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    final billing = ShopBilling();
    bool? result;
    await tester.pumpWidget(
      app(
        billing,
        (context) => TextButton(
          onPressed: () async => result = await showPlusPaywall(
            context,
            reason: 'You have converted 3 PDFs this month.',
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('You have converted 3 PDFs this month.'), findsOneWidget);
    expect(find.text(r'$29.99 a year · $2.50 a month'), findsOneWidget);
    expect(find.text(r'$3.99 a month'), findsOneWidget);
    expect(find.text('Start 7-day free trial'), findsOneWidget);
    expect(
      find.textContaining(r'Free for 7 days, then $29.99 a year.'),
      findsOneWidget,
    );
    expect(find.textContaining('Renews automatically'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Privacy Policy'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Restore purchases'), findsOneWidget);
    expect(find.text('Terms of Use'), findsOneWidget);
    expect(find.text('Privacy Policy'), findsOneWidget);

    // Monthly has no trial in this store: the button says so.
    await tester.scrollUntilVisible(
      find.text('Monthly'),
      -200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Monthly'));
    await tester.pump();
    expect(find.text(r'Subscribe for $3.99 a month'), findsOneWidget);

    await tester.ensureVisible(find.text(r'Subscribe for $3.99 a month'));
    await tester.tap(find.text(r'Subscribe for $3.99 a month'));
    await tester.pumpAndSettle();
    expect(billing.bought, ['plus_monthly']);
    expect(find.byType(PaywallScreen), findsNothing);
    expect(result, isTrue);
  });

  testWidgets('Plus page colours are tagged and open the paywall', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    final billing = ShopBilling();
    await tester.pumpWidget(
      app(
        billing,
        (context) => TextButton(
          onPressed: () => showReaderSettingsSheet(context),
          child: const Text('settings'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('settings'));
    await tester.pumpAndSettle();

    for (final name in ['Light', 'Sepia', 'Dark', 'Paper', 'Sage', 'Dusk']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    expect(find.text('Plus'), findsNWidgets(4));

    await tester.tap(find.text('Sage'));
    await tester.pumpAndSettle();
    expect(find.byType(PaywallScreen), findsOneWidget);
    expect(find.textContaining('come with Bookmunity Plus'), findsOneWidget);

    // Buying Plus from there picks the colour that was tapped.
    await tester.tap(find.text('Start 7-day free trial'));
    await tester.pumpAndSettle();
    expect(find.byType(PaywallScreen), findsNothing);
    final container = ProviderScope.containerOf(
      tester.element(find.text('Sage')),
    );
    expect(container.read(settingsProvider).theme, ReaderTheme.sage);
  });
}
