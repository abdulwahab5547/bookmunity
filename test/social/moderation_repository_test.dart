import 'package:bookmunity/features/social/data/community_models.dart';
import 'package:bookmunity/features/social/data/moderation_models.dart';
import 'package:bookmunity/features/social/data/social_models.dart';
import 'package:bookmunity/features/social/data/social_repository.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

Profile person(String uid, {String bio = ''}) => Profile(
  uid: uid,
  username: 'user_$uid',
  displayName: 'User $uid',
  booksFinished: 0,
  currentStreak: 0,
  longestStreak: 0,
  badgeCount: 0,
  bio: bio,
);

const ana = ReaderRef(uid: 'ana', username: 'ana', displayName: 'Ana');

Post anasQuote() => Post.fromMap('ana_q1', {
  ...PostDraft(
    type: PostType.quote,
    book: const BookRef(bookKey: 'emma|jane-austen', title: 'Emma'),
    quote: 'Q' * 900,
    text: 'N' * 900,
  ).toCreateMap(person('ana')),
})!;

void main() {
  late FakeFirebaseFirestore db;
  late SocialRepository repo;

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = SocialRepository(db, 'me');
  });

  Future<List<Map<String, dynamic>>> reports() async => [
    for (final doc in (await db.collection('reports').get()).docs) doc.data(),
  ];

  group('report', () {
    test(
      'a post report stores the target, reason and a clipped snapshot',
      () async {
        await repo.report(
          ReportTarget.post(anasQuote()),
          ReportReason.spoilers,
          details: '  Ruins the ending. ${'x' * 600}',
        );
        final [report] = await reports();
        expect(report['reporterUid'], 'me');
        expect(report['targetType'], 'post');
        expect(report['targetUid'], 'ana');
        expect(report['postId'], 'ana_q1');
        expect(report.containsKey('commentId'), isFalse);
        expect(report.containsKey('bookKey'), isFalse);
        expect(report['reason'], 'spoilers');
        expect(report['details'], startsWith('Ruins the ending.'));
        expect((report['details'] as String).length, ModerationLimits.details);
        final snapshot = report['snapshot'] as String;
        expect(snapshot, startsWith('Emma\n“QQQ'));
        expect(snapshot.length, ModerationLimits.snapshot);
        expect(report['createdAt'], isA<Timestamp>());
        // Exactly the keys the rules allow.
        expect(report.keys.toSet(), {
          'reporterUid',
          'targetType',
          'targetUid',
          'postId',
          'reason',
          'details',
          'snapshot',
          'createdAt',
        });
      },
    );

    test('comment, review and profile reports carry their own ids', () async {
      const comment = PostComment(
        id: 'c1',
        authorUid: 'ana',
        authorUsername: 'ana',
        authorDisplayName: 'Ana',
        text: 'Rude words',
      );
      await repo.report(
        ReportTarget.comment('ana_q1', comment),
        ReportReason.harassment,
      );
      const review = Review(
        uid: 'ben',
        username: 'ben',
        displayName: 'Ben',
        rating: 1,
        text: 'Spoilers here',
      );
      await repo.report(
        ReportTarget.review('a/b', review, title: 'Emma'),
        ReportReason.spoilers,
      );
      await repo.report(
        ReportTarget.profile(person('cat', bio: 'Buy followers')),
        ReportReason.spam,
      );
      final all = await reports();
      final byType = {for (final r in all) r['targetType']: r};
      expect(byType['comment']!['postId'], 'ana_q1');
      expect(byType['comment']!['commentId'], 'c1');
      expect(byType['comment']!['snapshot'], 'Rude words');
      expect(byType['review']!['bookKey'], 'a-b');
      expect(byType['review']!['targetUid'], 'ben');
      expect(byType['review']!['snapshot'], 'Emma\n1/5\nSpoilers here');
      expect(byType['review']!.containsKey('postId'), isFalse);
      expect(byType['profile']!['targetUid'], 'cat');
      expect(byType['profile']!['snapshot'], contains('Buy followers'));
      expect(byType['profile']!.containsKey('postId'), isFalse);
    });

    test('own content cannot be reported', () async {
      expect(
        () =>
            repo.report(ReportTarget.profile(person('me')), ReportReason.spam),
        throwsArgumentError,
      );
      expect(await reports(), isEmpty);
    });
  });

  group('block', () {
    Future<void> befriend(String other) async {
      await db
          .collection('users')
          .doc('me')
          .collection('friends')
          .doc(other)
          .set({'uid': other});
      await db
          .collection('users')
          .doc(other)
          .collection('friends')
          .doc('me')
          .set({'uid': 'me'});
    }

    Future<void> request(String from, String to) => db
        .collection('friendRequests')
        .doc('${from}_$to')
        .set({'fromUid': from, 'toUid': to});

    test('ends the friendship and pending requests both ways', () async {
      await befriend('ana');
      await request('me', 'ana');
      await request('ana', 'me');
      await request('ben', 'me');
      await request('me', 'ben');

      await repo.block(ana);

      final blocked = await db
          .collection('users')
          .doc('me')
          .collection('blocked')
          .doc('ana')
          .get();
      expect(blocked.data()!['uid'], 'ana');
      expect(blocked.data()!['username'], 'ana');
      expect(blocked.data()!['displayName'], 'Ana');
      expect(blocked.data()!['createdAt'], isA<Timestamp>());
      expect((await db.doc('users/me/friends/ana').get()).exists, isFalse);
      expect((await db.doc('users/ana/friends/me').get()).exists, isFalse);
      final requests = (await db.collection('friendRequests').get()).docs
          .map((d) => d.id)
          .toSet();
      // Requests with other readers are untouched.
      expect(requests, {'ben_me', 'me_ben'});
    });

    test('lists blocked readers and unblocks them', () async {
      await repo.block(ana);
      await repo.block(
        const ReaderRef(uid: 'ben', username: 'ben', displayName: ''),
      );
      final list = await repo.watchBlocked().first;
      expect(list.map((r) => r.uid), containsAll(['ana', 'ben']));
      expect(list.firstWhere((r) => r.uid == 'ben').name, '@ben');

      await repo.unblock('ana');
      final after = await repo.watchBlocked().first;
      expect(after.map((r) => r.uid), ['ben']);
    });

    test('blocking yourself is refused', () {
      expect(
        () => repo.block(
          const ReaderRef(uid: 'me', username: 'me', displayName: 'Me'),
        ),
        throwsArgumentError,
      );
    });
  });

  group('ContentFilter', () {
    PostComment c(String id, String author, {String parent = ''}) =>
        PostComment(
          id: id,
          authorUid: author,
          authorUsername: author,
          authorDisplayName: author,
          text: id,
          parentId: parent,
        );

    test('hides blocked authors and reported items', () {
      final filter = ContentFilter(
        blocked: {'bad'},
        hidden: {
          HiddenKeys.post('p2'),
          HiddenKeys.comment('p1', 'c3'),
          HiddenKeys.review('a/b', 'ben'),
        },
      );
      final post = anasQuote();
      expect(filter.showsPost(post), isTrue);
      expect(filter.showsPost(Post.fromMap('p2', {'type': 'quote'})!), isFalse);
      expect(
        filter.showsPost(
          Post.fromMap('p3', {'type': 'quote', 'authorUid': 'bad'})!,
        ),
        isFalse,
      );
      const review = Review(
        uid: 'ben',
        username: 'ben',
        displayName: 'Ben',
        rating: 3,
        text: '',
      );
      // The same review key whatever form the book key comes in.
      expect(filter.showsReview('a/b', review), isFalse);
      expect(filter.showsReview('a-b', review), isFalse);
      expect(filter.showsReview('c', review), isTrue);
    });

    test('threads drop blocked or reported comments and their replies', () {
      final filter = ContentFilter(
        blocked: {'bad'},
        hidden: {HiddenKeys.comment('p1', 'c3')},
      );
      final threads = filter.threads('p1', [
        c('c1', 'ana'),
        c('r1', 'bad', parent: 'c1'),
        c('r2', 'ben', parent: 'c1'),
        c('c2', 'bad'),
        c('r3', 'ana', parent: 'c2'),
        c('c3', 'ben'),
        c('c4', 'ben'),
      ]);
      expect(threads.map((t) => t.comment.id), ['c1', 'c4']);
      expect(threads.first.replies.map((r) => r.id), ['r2']);
    });
  });
}
