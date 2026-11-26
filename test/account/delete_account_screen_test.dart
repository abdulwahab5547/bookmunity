import 'dart:async';

import 'package:bookmunity/app/app_messenger.dart';
import 'package:bookmunity/controllers/auth_controller.dart';
import 'package:bookmunity/design/brutal_theme.dart';
import 'package:bookmunity/design/brutal_widgets.dart';
import 'package:bookmunity/features/account/data/account_deletion_flow.dart';
import 'package:bookmunity/features/account/data/account_deletion_service.dart';
import 'package:bookmunity/features/account/presentation/delete_account_section.dart';
import 'package:bookmunity/features/social/data/social_providers.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeFlow implements AccountDeletionFlow {
  FakeFlow(this.reauthMethod);

  @override
  final ReauthMethod reauthMethod;

  final passwords = <String>[];
  bool confirm = true;
  Object? reauthError;
  Object? deleteError;
  int deletions = 0;
  Completer<void>? gate;

  @override
  Future<bool> reauthenticate({String password = ''}) async {
    passwords.add(password);
    if (reauthError case final error?) throw error;
    return confirm;
  }

  @override
  Future<void> deleteAccount({
    void Function(AccountDeletionStep step)? onStep,
  }) async {
    deletions++;
    onStep?.call(AccountDeletionStep.comments);
    await gate?.future;
    if (deleteError case final error?) throw error;
  }
}

class FakeUser extends Fake implements User {}

Widget app(FakeFlow flow) => ProviderScope(
  overrides: [
    accountDeletionFlowProvider.overrideWithValue(flow),
    authUserProvider.overrideWith((ref) => Stream.value(FakeUser())),
  ],
  child: MaterialApp(
    scaffoldMessengerKey: appMessengerKey,
    theme: brutalTheme(dark: false),
    home: const Scaffold(
      body: SingleChildScrollView(child: DeleteAccountSection()),
    ),
  ),
);

Finder get deleteButton => find.text('Delete my account');

bool enabled(WidgetTester tester) =>
    tester
        .widget<BrutalPressable>(
          find.ancestor(
            of: deleteButton,
            matching: find.byType(BrutalPressable),
          ),
        )
        .onPressed !=
    null;

Future<void> openScreen(WidgetTester tester, FakeFlow flow) async {
  // Tall enough that the whole confirmation list is built.
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app(flow));
  await tester.pumpAndSettle();
  expect(find.text('Danger zone'), findsOneWidget);
  await tester.tap(find.text('Delete account'));
  await tester.pumpAndSettle();
}

Future<void> tapDelete(WidgetTester tester) async {
  await tester.ensureVisible(deleteButton);
  await tester.tap(deleteButton);
}

void main() {
  testWidgets('explains what is deleted and needs password and checkbox', (
    tester,
  ) async {
    final flow = FakeFlow(ReauthMethod.password);
    await openScreen(tester, flow);

    expect(find.textContaining("can't be undone"), findsOneWidget);
    expect(find.text('Your profile, username and photo'), findsOneWidget);
    expect(find.text('Your highlights, notes and bookmarks'), findsOneWidget);
    expect(
      find.text('Your posts, reviews, ratings, comments and reactions'),
      findsOneWidget,
    );
    expect(find.text('Your friends and friend requests'), findsOneWidget);
    expect(find.textContaining('Book files and covers'), findsOneWidget);
    expect(enabled(tester), isFalse);

    await tester.enterText(find.byType(TextField), 'secret');
    await tester.pump();
    expect(enabled(tester), isFalse, reason: 'checkbox not ticked');

    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(enabled(tester), isTrue);

    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(enabled(tester), isFalse, reason: 'password missing');
    expect(flow.deletions, 0);
  });

  testWidgets('wrong password shows the message and deletes nothing', (
    tester,
  ) async {
    final flow = FakeFlow(ReauthMethod.password)
      ..reauthError = Exception('Incorrect password. Please try again.');
    await openScreen(tester, flow);
    await tester.enterText(find.byType(TextField), 'wrong');
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tapDelete(tester);
    await tester.pumpAndSettle();

    expect(flow.passwords, ['wrong']);
    expect(find.text('Incorrect password. Please try again.'), findsOneWidget);
    expect(flow.deletions, 0);
    expect(enabled(tester), isTrue, reason: 'can try again');
  });

  testWidgets('shows progress, then returns to the start with a message', (
    tester,
  ) async {
    final flow = FakeFlow(ReauthMethod.google)..gate = Completer<void>();
    await openScreen(tester, flow);
    expect(find.byType(TextField), findsNothing);
    expect(
      find.text('You will be asked to choose your Google account again.'),
      findsOneWidget,
    );
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tapDelete(tester);
    await tester.pump();

    expect(find.text('Deleting your account…'), findsOneWidget);
    expect(find.text(AccountDeletionStep.comments.label), findsOneWidget);

    // Back is blocked while deleting.
    final popped = await tester.binding.handlePopRoute();
    await tester.pump();
    expect(popped, isTrue);
    expect(find.text('Deleting your account…'), findsOneWidget);

    flow.gate!.complete();
    await tester.pumpAndSettle();
    expect(flow.deletions, 1);
    expect(find.text('Deleting your account…'), findsNothing);
    expect(find.text('Danger zone'), findsOneWidget);
    expect(find.text('Your account has been deleted.'), findsOneWidget);
  });

  testWidgets('closing the Google picker cancels quietly', (tester) async {
    final flow = FakeFlow(ReauthMethod.google)..confirm = false;
    await openScreen(tester, flow);
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tapDelete(tester);
    await tester.pumpAndSettle();

    expect(flow.deletions, 0);
    expect(find.text('Delete my account'), findsOneWidget);
    expect(enabled(tester), isTrue);
  });

  testWidgets('a failed deletion can be tried again', (tester) async {
    final flow = FakeFlow(ReauthMethod.google)
      ..deleteError = TimeoutException('slow');
    await openScreen(tester, flow);
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tapDelete(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining('Network error'), findsOneWidget);
    expect(find.textContaining('stays deleted'), findsOneWidget);

    flow.deleteError = null;
    await tapDelete(tester);
    await tester.pumpAndSettle();
    expect(flow.deletions, 2);
    expect(find.text('Your account has been deleted.'), findsOneWidget);
  });

  testWidgets('the danger zone is hidden when signed out', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authUserProvider.overrideWith((ref) => Stream.value(null))],
        child: const MaterialApp(home: Scaffold(body: DeleteAccountSection())),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Delete account'), findsNothing);
  });
}
