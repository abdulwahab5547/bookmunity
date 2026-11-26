import 'package:bookmunity/design/brutal_theme.dart';
import 'package:bookmunity/features/social/data/community_models.dart';
import 'package:bookmunity/features/social/data/community_providers.dart';
import 'package:bookmunity/features/social/data/community_repository.dart';
import 'package:bookmunity/features/social/data/moderation_models.dart';
import 'package:bookmunity/features/social/data/social_models.dart';
import 'package:bookmunity/features/social/data/social_providers.dart';
import 'package:bookmunity/features/social/data/social_repository.dart';
import 'package:bookmunity/features/social/presentation/blocked_readers_screen.dart';
import 'package:bookmunity/features/social/presentation/book_page_screen.dart';
import 'package:bookmunity/features/social/presentation/community_screen.dart';
import 'package:bookmunity/features/social/presentation/friend_profile_screen.dart';
import 'package:bookmunity/features/social/presentation/moderation_widgets.dart';
import 'package:bookmunity/features/social/presentation/post_detail_screen.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const book = BookRef(bookKey: 'emma|jane-austen', title: 'Emma');

Profile person(String uid, String name) => Profile(
  uid: uid,
  username: name.toLowerCase(),
  displayName: name,
  booksFinished: 0,
  currentStreak: 0,
  longestStreak: 0,
  badgeCount: 0,
);

Map<String, Object?> profileDoc(String uid, String name) => {
  'uid': uid,
  'username': name.toLowerCase(),
  'usernameLower': name.toLowerCase(),
  'displayName': name,
  'booksFinished': 0,
  'currentStreak': 0,
  'longestStreak': 0,
  'badgeCount': 0,
  'createdAt': Timestamp.fromDate(DateTime(2026, 1, 1)),
};

/// Me, Ana and Ben, with one public quote each (Ana's newest).
Future<FakeFirebaseFirestore> seed() async {
  final db = FakeFirebaseFirestore();
  for (final (uid, name) in [('me', 'Me'), ('ana', 'Ana'), ('ben', 'Ben')]) {
    await db.collection('profiles').doc(uid).set(profileDoc(uid, name));
  }
  var minute = 0;
  for (final (uid, name) in [('me', 'Me'), ('ben', 'Ben'), ('ana', 'Ana')]) {
    await db.collection('posts').doc('${uid}_q').set({
      ...PostDraft(
        type: PostType.quote,
        book: book,
        quote: 'Quote by $name',
      ).toCreateMap(person(uid, name)),
      'createdAt': Timestamp.fromDate(
        DateTime.now().subtract(Duration(minutes: 30 - minute++)),
      ),
    });
  }
  return db;
}

Future<void> pumpApp(
  WidgetTester tester,
  FakeFirebaseFirestore db,
  Widget home,
) async {
  tester.view.physicalSize = const Size(720, 1600);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        socialRepositoryProvider.overrideWithValue(SocialRepository(db, 'me')),
        communityRepositoryProvider.overrideWithValue(
          CommunityRepository(db, 'me'),
        ),
      ],
      child: MaterialApp(theme: brutalTheme(dark: false), home: home),
    ),
  );
  await tester.pumpAndSettle();
}

Future<List<Map<String, dynamic>>> reports(FakeFirebaseFirestore db) async => [
  for (final doc in (await db.collection('reports').get()).docs) doc.data(),
];

Future<bool> isBlocked(FakeFirebaseFirestore db, String uid) async =>
    (await db.doc('users/me/blocked/$uid').get()).exists;

Future<void> openEveryone(WidgetTester tester) async {
  await tester.tap(find.text('Everyone'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('Report a post: reasons, details, thanks, hidden, also block', (
    tester,
  ) async {
    final db = await seed();
    await pumpApp(tester, db, const CommunityScreen());
    await openEveryone(tester);
    expect(find.text('“Quote by Ana”'), findsOneWidget);

    // Ana's post is the newest, so its menu is the first one.
    await tester.tap(find.byTooltip('Post options').first);
    await tester.pumpAndSettle();
    expect(find.text('Block Ana'), findsOneWidget);
    await tester.tap(find.text('Report post'));
    await tester.pumpAndSettle();

    expect(find.text('Report this post'), findsOneWidget);
    for (final reason in ReportReason.values) {
      expect(find.text(reason.label), findsOneWidget);
    }
    // Nothing is sent until a reason is chosen.
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    expect(await reports(db), isEmpty);

    await tester.tap(find.text('Spoilers without warning'));
    await tester.enterText(find.byType(TextField), 'Gives away the ending');
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();

    final [report] = await reports(db);
    expect(report['reporterUid'], 'me');
    expect(report['targetType'], 'post');
    expect(report['targetUid'], 'ana');
    expect(report['postId'], 'ana_q');
    expect(report['reason'], 'spoilers');
    expect(report['details'], 'Gives away the ending');
    expect(report['snapshot'], contains('Quote by Ana'));

    expect(find.text('Thanks for letting us know'), findsOneWidget);
    expect(find.text('“Quote by Ana”'), findsNothing);
    // Ben's post is still there.
    expect(find.text('“Quote by Ben”'), findsOneWidget);

    await tester.tap(find.text('Also block Ana'));
    await tester.pumpAndSettle();
    expect(await isBlocked(db, 'ana'), isTrue);
    expect(find.text('Thanks for letting us know'), findsNothing);
    expect(find.text('You blocked Ana.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Own posts offer Delete, never Report or Block', (tester) async {
    final db = await seed();
    await pumpApp(tester, db, const CommunityScreen());
    // The Friends tab shows only my own post (no friends yet).
    expect(find.text('“Quote by Me”'), findsOneWidget);
    await tester.tap(find.byTooltip('Post options'));
    await tester.pumpAndSettle();
    expect(find.text('Delete post'), findsOneWidget);
    expect(find.text('Report post'), findsNothing);
    expect(find.textContaining('Block'), findsNothing);
  });

  testWidgets('Block a post author from the menu hides all their posts', (
    tester,
  ) async {
    final db = await seed();
    await pumpApp(tester, db, const CommunityScreen());
    await openEveryone(tester);
    await tester.tap(find.byTooltip('Post options').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Block Ana'));
    await tester.pumpAndSettle();
    expect(find.text('Block Ana?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Block'));
    await tester.pumpAndSettle();
    expect(await isBlocked(db, 'ana'), isTrue);
    expect(find.text('“Quote by Ana”'), findsNothing);
    expect(find.text('“Quote by Ben”'), findsOneWidget);
  });

  testWidgets('Report sheet details are limited to 500 characters', (
    tester,
  ) async {
    final db = await seed();
    final target = ReportTarget.profile(person('ana', 'Ana'));
    await pumpApp(
      tester,
      db,
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showReportSheet(context, target),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Report this reader'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'x' * 700);
    await tester.pump();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text.length, ModerationLimits.details);
    await tester.tap(find.text('Harassment or bullying'));
    await tester.pump();
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    final [report] = await reports(db);
    expect(report['targetType'], 'profile');
    expect(report['reason'], 'harassment');
    expect(report.containsKey('postId'), isFalse);
    expect(find.text('Thanks for letting us know'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Thanks for letting us know'), findsNothing);
  });

  testWidgets('Comments: long-press to report, blocked comments hidden', (
    tester,
  ) async {
    final db = await seed();
    final comments = db.collection('posts').doc('me_q').collection('comments');
    for (final (id, uid, name, text, parent) in [
      ('c1', 'ana', 'Ana', 'Nice quote', ''),
      ('c2', 'ben', 'Ben', 'Meh', ''),
      ('r1', 'ben', 'Ben', 'Ben replies to Ana', 'c1'),
    ]) {
      await comments.doc(id).set({
        'authorUid': uid,
        'authorUsername': name.toLowerCase(),
        'authorDisplayName': name,
        'text': text,
        'parentId': parent,
        'createdAt': Timestamp.now(),
      });
    }
    await pumpApp(tester, db, const PostDetailScreen(postId: 'me_q'));
    expect(find.text('Nice quote'), findsOneWidget);

    await tester.longPress(find.text('Nice quote'));
    await tester.pumpAndSettle();
    // On my own post I may also delete it.
    expect(find.text('Delete comment'), findsOneWidget);
    await tester.tap(find.text('Report comment'));
    await tester.pumpAndSettle();
    expect(find.text('Report this comment'), findsOneWidget);
    await tester.tap(find.text('Harassment or bullying'));
    await tester.pump();
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    final [report] = await reports(db);
    expect(report['targetType'], 'comment');
    expect(report['postId'], 'me_q');
    expect(report['commentId'], 'c1');
    expect(report['snapshot'], 'Nice quote');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    // The reported comment goes, and its replies with it.
    expect(find.text('Nice quote'), findsNothing);
    expect(find.text('Ben replies to Ana'), findsNothing);

    // Block Ben from the comment menu: his comment disappears too.
    await tester.tap(find.byTooltip('Comment options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Block Ben'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Block'));
    await tester.pumpAndSettle();
    expect(await isBlocked(db, 'ben'), isTrue);
    expect(find.text('Meh'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('A blocked reader’s profile shows the blocked state', (
    tester,
  ) async {
    final db = await seed();
    await SocialRepository(
      db,
      'me',
    ).block(const ReaderRef(uid: 'ana', username: 'ana', displayName: 'Ana'));
    await pumpApp(tester, db, const FriendProfileScreen(uid: 'ana'));
    expect(find.text('You’ve blocked this reader'), findsOneWidget);
    expect(find.text('Add friend'), findsNothing);
    expect(find.textContaining('Quote by Ana'), findsNothing);

    await tester.tap(find.text('Unblock'));
    await tester.pumpAndSettle();
    expect(await isBlocked(db, 'ana'), isFalse);
    expect(find.text('You’ve blocked this reader'), findsNothing);
    expect(find.text('Add friend'), findsOneWidget);
  });

  testWidgets('Block from a profile ends the friendship', (tester) async {
    final db = await seed();
    await db.doc('users/me/friends/ana').set({
      'uid': 'ana',
      'username': 'ana',
      'displayName': 'Ana',
    });
    await db.doc('users/ana/friends/me').set({
      'uid': 'me',
      'username': 'me',
      'displayName': 'Me',
    });
    await pumpApp(tester, db, const FriendProfileScreen(uid: 'ana'));
    await tester.tap(find.byTooltip('Reader options'));
    await tester.pumpAndSettle();
    expect(find.text('Remove friend'), findsOneWidget);
    expect(find.text('Report reader'), findsOneWidget);
    await tester.tap(find.text('Block reader'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Block'));
    await tester.pumpAndSettle();
    expect(await isBlocked(db, 'ana'), isTrue);
    expect((await db.doc('users/me/friends/ana').get()).exists, isFalse);
    expect((await db.doc('users/ana/friends/me').get()).exists, isFalse);
    expect(find.text('You’ve blocked this reader'), findsOneWidget);
  });

  testWidgets('Reviews can be reported from the book page', (tester) async {
    final db = await seed();
    final reviews = db
        .collection('books')
        .doc(book.docKey)
        .collection('reviews');
    for (final (uid, name, text) in [
      ('ana', 'Ana', 'The butler did it'),
      ('me', 'Me', 'My own review'),
    ]) {
      await reviews.doc(uid).set({
        'uid': uid,
        'username': name.toLowerCase(),
        'displayName': name,
        'rating': 3,
        'text': text,
        'updatedAt': Timestamp.now(),
      });
    }
    await pumpApp(tester, db, const BookPageScreen(book: book));
    expect(find.text('The butler did it'), findsOneWidget);
    // Only other readers' reviews have the menu.
    expect(find.byTooltip('Review options'), findsOneWidget);
    await tester.tap(find.byTooltip('Review options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Spoilers without warning'));
    await tester.pump();
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    final [report] = await reports(db);
    expect(report['targetType'], 'review');
    expect(report['bookKey'], book.docKey);
    expect(report['targetUid'], 'ana');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('The butler did it'), findsNothing);
    expect(find.text('My own review'), findsOneWidget);
  });

  testWidgets('Blocked readers screen lists readers and unblocks them', (
    tester,
  ) async {
    final db = await seed();
    await pumpApp(tester, db, const BlockedReadersScreen());
    expect(find.text('No one is blocked'), findsOneWidget);

    final repo = SocialRepository(db, 'me');
    await repo.block(
      const ReaderRef(uid: 'ana', username: 'ana', displayName: 'Ana'),
    );
    await repo.block(
      const ReaderRef(uid: 'ben', username: 'ben', displayName: 'Ben'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Ana'), findsOneWidget);
    expect(find.text('Ben'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Unblock').first);
    await tester.pumpAndSettle();
    final remaining = await db.collection('users/me/blocked').get();
    expect(remaining.docs, hasLength(1));
    expect(find.byType(BlockedReaderTile), findsOneWidget);
  });
}
