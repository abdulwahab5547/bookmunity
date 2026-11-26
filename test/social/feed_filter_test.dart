import 'package:bookmunity/features/social/data/community_models.dart';
import 'package:bookmunity/features/social/data/community_providers.dart';
import 'package:bookmunity/features/social/data/community_repository.dart';
import 'package:bookmunity/features/social/data/feed_pager.dart';
import 'package:bookmunity/features/social/data/moderation_models.dart';
import 'package:bookmunity/features/social/data/moderation_providers.dart';
import 'package:bookmunity/features/social/data/social_models.dart';
import 'package:bookmunity/features/social/data/social_providers.dart';
import 'package:bookmunity/features/social/data/social_repository.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Newest-first ints served [pageSize] at a time.
class _ListSource implements PagedSource<int> {
  _ListSource(this.items);

  final List<int> items;
  var _offset = 0;
  var fetches = 0;

  @override
  Future<SourcePage<int>> fetch(int count) async {
    fetches++;
    final page = items.skip(_offset).take(count).toList();
    _offset += page.length;
    return SourcePage(page, exhausted: _offset >= items.length);
  }
}

Profile person(String uid) => Profile(
  uid: uid,
  username: uid,
  displayName: uid.toUpperCase(),
  booksFinished: 0,
  currentStreak: 0,
  longestStreak: 0,
  badgeCount: 0,
);

void main() {
  group('MergedPager with a filter', () {
    DateTime? time(int minute) => DateTime(2026, 1, 1, 0, minute);

    test('skipped items do not leave pages short', () async {
      // Two sources; every even minute is "blocked".
      final pager = MergedPager<int>(
        [
          _ListSource([for (var i = 59; i >= 0; i -= 2) i]),
          _ListSource([for (var i = 58; i >= 0; i -= 2) i]),
        ],
        timeOf: time,
        where: (minute) => minute.isOdd,
      );
      final first = await pager.next(10);
      expect(first, [59, 57, 55, 53, 51, 49, 47, 45, 43, 41]);
      final rest = <int>[];
      while (pager.hasMore) {
        rest.addAll(await pager.next(10));
      }
      expect([...first, ...rest], [for (var i = 59; i >= 0; i -= 2) i]);
    });

    test('the filter can change between pages', () async {
      final blocked = <int>{};
      final pager = MergedPager<int>(
        [
          _ListSource([for (var i = 30; i > 0; i--) i]),
        ],
        timeOf: time,
        where: (minute) => !blocked.contains(minute % 3),
      );
      expect(await pager.next(5), [30, 29, 28, 27, 26]);
      blocked.add(0); // e.g. a reader blocked while scrolling
      expect(await pager.next(5), [25, 23, 22, 20, 19]);
    });

    test('stops after maxSkipped hidden items and carries on later', () async {
      final source = _ListSource([for (var i = 59; i >= 0; i--) i]);
      final pager = MergedPager<int>(
        [source],
        timeOf: time,
        where: (minute) => minute < 5,
        maxSkipped: 20,
      );
      expect(await pager.next(10), isEmpty);
      expect(pager.hasMore, isTrue);
      expect(await pager.next(10), isEmpty);
      expect(await pager.next(10), [4, 3, 2, 1, 0]);
      expect(pager.hasMore, isFalse);
    });
  });

  group('feeds hide blocked readers and reported posts', () {
    late FakeFirebaseFirestore db;
    late ProviderContainer container;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = FakeFirebaseFirestore();
      // 40 public posts, newest first alternating ana / bad.
      for (var i = 0; i < 40; i++) {
        final author = i.isEven ? 'ana' : 'bad';
        await db.collection('posts').doc('${author}_$i').set({
          ...const PostDraft(
            type: PostType.quote,
            book: BookRef(bookKey: 'emma', title: 'Emma'),
            quote: 'Q',
          ).toCreateMap(person(author)),
          'createdAt': Timestamp.fromDate(DateTime(2026, 1, 1, 0, 59 - i)),
        });
      }
      container = ProviderContainer(
        overrides: [
          socialRepositoryProvider.overrideWithValue(
            SocialRepository(db, 'me'),
          ),
          communityRepositoryProvider.overrideWithValue(
            CommunityRepository(db, 'me'),
          ),
        ],
      );
      addTearDown(container.dispose);
    });

    Future<FeedState> loaded(FeedQuery query) async {
      for (var i = 0; i < 100; i++) {
        final state = container.read(feedProvider(query));
        if (state.loaded && !state.loading) return state;
        await pumpEventQueue();
      }
      throw StateError('Feed did not load');
    }

    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await pumpEventQueue();
      }
    }

    test('a blocked reader never appears, and pages stay full', () async {
      await SocialRepository(
        db,
        'me',
      ).block(const ReaderRef(uid: 'bad', username: 'bad', displayName: 'Bad'));
      final sub = container.listen(feedProvider(FeedQuery.everyone), (_, _) {});
      addTearDown(sub.close);
      var state = await loaded(FeedQuery.everyone);
      expect(state.items, hasLength(CommunityRepository.pageSize));
      expect(state.items.every((p) => p.authorUid == 'ana'), isTrue);

      await container
          .read(feedProvider(FeedQuery.everyone).notifier)
          .loadMore();
      state = await loaded(FeedQuery.everyone);
      expect(state.items, hasLength(20));
      expect(state.items.map((p) => p.id).toSet(), {
        for (var i = 0; i < 40; i += 2) 'ana_$i',
      });
      expect(state.hasMore, isFalse);
    });

    test('blocking or reporting removes loaded posts at once', () async {
      final sub = container.listen(feedProvider(FeedQuery.everyone), (_, _) {});
      addTearDown(sub.close);
      var state = await loaded(FeedQuery.everyone);
      expect(state.items.any((p) => p.authorUid == 'bad'), isTrue);

      await container
          .read(moderationProvider)
          .block(const ReaderRef(uid: 'bad', username: 'bad', displayName: ''));
      await settle();
      state = container.read(feedProvider(FeedQuery.everyone));
      expect(state.items.any((p) => p.authorUid == 'bad'), isFalse);

      container.read(moderationProvider).hide(HiddenKeys.post('ana_0'));
      await settle();
      state = container.read(feedProvider(FeedQuery.everyone));
      expect(state.items.map((p) => p.id), isNot(contains('ana_0')));
      expect(container.read(hiddenContentProvider), {'post:ana_0'});

      // Later pages keep skipping them.
      await container
          .read(feedProvider(FeedQuery.everyone).notifier)
          .loadMore();
      state = await loaded(FeedQuery.everyone);
      expect(state.items.every((p) => p.authorUid == 'ana'), isTrue);
      expect(state.items, hasLength(19));
    });

    test(
      'reactions lists and incoming requests leave blocked readers out',
      () async {
        final post = db.collection('posts').doc('ana_0');
        await post.collection('reactions').doc('bad').set({
          'uid': 'bad',
          'type': 'like',
          'username': 'bad',
          'displayName': 'Bad',
        });
        await post.collection('reactions').doc('ben').set({
          'uid': 'ben',
          'type': 'love',
          'username': 'ben',
          'displayName': 'Ben',
        });
        await db.collection('friendRequests').doc('ben_me').set({
          'fromUid': 'ben',
          'toUid': 'me',
        });
        final blockedSub = container.listen(blockedUidsProvider, (_, _) {});
        addTearDown(blockedSub.close);
        await SocialRepository(db, 'me').block(
          const ReaderRef(uid: 'bad', username: 'bad', displayName: 'Bad'),
        );
        // A request that slipped in (the rules refuse new ones).
        await db.collection('friendRequests').doc('bad_me').set({
          'fromUid': 'bad',
          'toUid': 'me',
        });
        await settle();
        expect(container.read(blockedUidsProvider), {'bad'});

        final reactions = await container.read(
          reactionsListProvider('ana_0').future,
        );
        expect(reactions.map((r) => r.uid), ['ben']);

        final requestsSub = container.listen(
          incomingRequestsProvider,
          (_, _) {},
        );
        addTearDown(requestsSub.close);
        await settle();
        final requests = container.read(incomingRequestsProvider).requireValue;
        expect(requests.map((r) => r.fromUid), ['ben']);
      },
    );
  });
}
