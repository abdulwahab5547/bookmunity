import 'package:bookmunity/features/account/data/account_deletion_service.dart';
import 'package:bookmunity/features/social/data/community_models.dart';
import 'package:bookmunity/features/social/data/community_repository.dart';
import 'package:bookmunity/features/social/data/social_models.dart';
import 'package:bookmunity/features/social/data/social_repository.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

Profile profile(String uid) => Profile(
  uid: uid,
  username: 'user_$uid',
  displayName: 'User $uid',
  booksFinished: 0,
  currentStreak: 0,
  longestStreak: 0,
  badgeCount: 0,
);

const book = BookRef(bookKey: 'emma|jane-austen', title: 'Emma', author: 'A');

const quote = PostDraft(type: PostType.quote, book: book, quote: 'Q');

Future<Post> load(FakeFirebaseFirestore db, String id) async =>
    Post.fromDoc(await db.collection('posts').doc(id).get())!;

Future<int> count(Query<Map<String, dynamic>> query) async =>
    (await query.get()).docs.length;

/// A small world: "me" (the account being deleted), friends "amy" and
/// "bob", and "cat", who never touched anything of mine.
class World {
  World(this.db);

  final FakeFirebaseFirestore db;
  late final me = CommunityRepository(db, 'me');
  late final amy = CommunityRepository(db, 'amy');
  late final bob = CommunityRepository(db, 'bob');
  late String myPost;
  late String amyPost;
  late String bobPost;

  Future<void> build() async {
    for (final uid in ['me', 'amy', 'bob', 'cat']) {
      await SocialRepository(db, uid).createProfile(
        username: 'u_$uid',
        displayName: uid,
        stats: ProfileStats.zero,
      );
    }
    await db.collection('avatars').doc('me').set({'uid': 'me', 'photo': 'x'});
    await db.collection('avatars').doc('amy').set({'uid': 'amy'});

    // Friendships and requests, as the app writes them.
    for (final friend in ['amy', 'bob']) {
      await db.doc('users/me/friends/$friend').set({'uid': friend});
      await db.doc('users/$friend/friends/me').set({'uid': 'me'});
    }
    await db.doc('users/amy/friends/bob').set({'uid': 'bob'});
    await db.doc('users/bob/friends/amy').set({'uid': 'amy'});
    await db.doc('friendRequests/me_cat').set({
      'fromUid': 'me',
      'toUid': 'cat',
    });
    await db.doc('friendRequests/cat_me').set({
      'fromUid': 'cat',
      'toUid': 'me',
    });
    await db.doc('friendRequests/cat_amy').set({
      'fromUid': 'cat',
      'toUid': 'amy',
    });

    // My post with others' comments and reactions.
    myPost = await me.createPost(quote, profile('me'));
    await amy.addComment(myPost, 'Nice', profile('amy'));
    await bob.setReaction(myPost, ReactionType.love, profile('bob'));

    // Amy's post: my top-level comment (with Bob's reply), my reply to
    // Bob, my reaction, and Bob's own comment and reaction.
    amyPost = await amy.createPost(quote, profile('amy'));
    await me.addComment(amyPost, 'Mine', profile('me'));
    await bob.addComment(amyPost, 'Bob here', profile('bob'));
    final comments = await amy.watchComments(amyPost).first;
    final mine = comments.firstWhere((c) => c.authorUid == 'me');
    final bobs = comments.firstWhere((c) => c.authorUid == 'bob');
    await bob.addComment(amyPost, 'Reply', profile('bob'), parentId: mine.id);
    await me.addComment(amyPost, 'Me too', profile('me'), parentId: bobs.id);
    await me.setReaction(amyPost, ReactionType.like, profile('me'));
    await bob.setReaction(amyPost, ReactionType.like, profile('bob'));

    // Leftovers under a post that was deleted already.
    await db.doc('posts/gone/comments/c1').set({
      'authorUid': 'me',
      'parentId': '',
    });
    await db.doc('posts/gone/reactions/me').set({'uid': 'me', 'type': 'wow'});

    // Bob's post with only my reaction.
    bobPost = await bob.createPost(quote, profile('bob'));
    await me.setReaction(bobPost, ReactionType.haha, profile('me'));

    // Reviews.
    for (final uid in ['me', 'amy']) {
      await SocialRepository(db, uid).saveReview(
        me: profile(uid),
        bookKey: book.bookKey,
        title: 'Emma',
        author: 'A',
        rating: 4,
        text: '',
      );
    }

    // Personal library data.
    for (final name in AccountDeletionService.personalCollections) {
      for (var i = 0; i < 3; i++) {
        await db.doc('users/me/$name/doc$i').set({'n': i});
      }
    }
    await db.doc('users/amy/library/emma').set({'title': 'Emma'});
  }
}

void main() {
  late FakeFirebaseFirestore db;
  late World world;

  setUp(() async {
    db = FakeFirebaseFirestore();
    world = World(db);
    await world.build();
  });

  Future<void> expectMeGone() async {
    expect(
      await count(db.collection('posts').where('authorUid', isEqualTo: 'me')),
      0,
    );
    expect(
      await count(
        db.collectionGroup('comments').where('authorUid', isEqualTo: 'me'),
      ),
      0,
    );
    expect(
      await count(
        db.collectionGroup('reactions').where('uid', isEqualTo: 'me'),
      ),
      0,
    );
    expect(
      await count(db.collectionGroup('reviews').where('uid', isEqualTo: 'me')),
      0,
    );
    expect(
      await count(
        db.collection('friendRequests').where('fromUid', isEqualTo: 'me'),
      ),
      0,
    );
    expect(
      await count(
        db.collection('friendRequests').where('toUid', isEqualTo: 'me'),
      ),
      0,
    );
    for (final name in [
      ...AccountDeletionService.personalCollections,
      'friends',
    ]) {
      expect(await count(db.collection('users/me/$name')), 0, reason: name);
    }
    expect((await db.doc('users/amy/friends/me').get()).exists, isFalse);
    expect((await db.doc('users/bob/friends/me').get()).exists, isFalse);
    expect((await db.doc('profiles/me').get()).exists, isFalse);
    expect((await db.doc('usernames/u_me').get()).exists, isFalse);
    expect((await db.doc('avatars/me').get()).exists, isFalse);
  }

  test('deletes everything of the account and nothing else', () async {
    final steps = <AccountDeletionStep>[];
    await AccountDeletionService(db, 'me').deleteCloudData(onStep: steps.add);

    await expectMeGone();
    expect(steps, [
      AccountDeletionStep.posts,
      AccountDeletionStep.comments,
      AccountDeletionStep.reactions,
      AccountDeletionStep.reviews,
      AccountDeletionStep.friends,
      AccountDeletionStep.library,
      AccountDeletionStep.profile,
    ]);

    // My post went with its comments and reactions.
    expect((await db.doc('posts/${world.myPost}').get()).exists, isFalse);
    expect(await count(db.collection('posts/${world.myPost}/comments')), 0);
    expect(await count(db.collection('posts/${world.myPost}/reactions')), 0);

    // Amy's post keeps only Bob's comment and reaction, counters match.
    final amyPost = await load(db, world.amyPost);
    final left = await world.amy.watchComments(world.amyPost).first;
    expect(left.map((c) => c.text), ['Bob here']);
    expect(amyPost.commentCount, 1);
    expect(amyPost.reactions, {ReactionType.like: 1});
    expect(
      (await load(db, world.bobPost)).reactions,
      isEmpty,
      reason: 'my reaction on Bob\'s post is uncounted',
    );

    // Leftovers of a deleted post are cleaned up too.
    expect(await count(db.collection('posts/gone/comments')), 0);
    expect(await count(db.collection('posts/gone/reactions')), 0);

    // Other people's data stays.
    for (final path in [
      'profiles/amy',
      'profiles/cat',
      'usernames/u_amy',
      'avatars/amy',
      'users/amy/friends/bob',
      'users/bob/friends/amy',
      'friendRequests/cat_amy',
      'users/amy/library/emma',
      'books/${reviewDocKey(book.bookKey)}/reviews/amy',
      'posts/${world.amyPost}',
      'posts/${world.bobPost}',
    ]) {
      expect((await db.doc(path).get()).exists, isTrue, reason: path);
    }
  });

  test('a run that stopped halfway is finished by running again', () async {
    final service = AccountDeletionService(db, 'me');
    await service.deletePosts();
    await service.deleteReactions();
    await service.deleteFriends();

    await service.deleteCloudData();
    await expectMeGone();
    expect((await load(db, world.amyPost)).commentCount, 1);
    expect((await load(db, world.amyPost)).reactions, {ReactionType.like: 1});

    // And once more with nothing left: no errors, no counter changes.
    await service.deleteCloudData();
    expect((await load(db, world.amyPost)).commentCount, 1);
    expect((await load(db, world.amyPost)).reactions, {ReactionType.like: 1});
  });

  test('the username is found even when the profile is already gone', () async {
    await db.doc('profiles/me').delete();
    await AccountDeletionService(db, 'me').deleteProfile();
    expect((await db.doc('usernames/u_me').get()).exists, isFalse);
    expect((await db.doc('usernames/u_amy').get()).exists, isTrue);
  });

  test('large collections are deleted in batches of at most 400', () async {
    // The fake, like Firestore, rejects batches over 500 writes.
    for (var start = 0; start < 950; start += 400) {
      final batch = db.batch();
      for (var i = start; i < start + 400 && i < 950; i++) {
        batch.set(db.doc('users/me/sessions/s$i'), {'n': i});
      }
      await batch.commit();
    }
    for (var i = 0; i < 450; i++) {
      await db.doc('users/me/friends/f$i').set({'uid': 'f$i'});
      await db.doc('users/f$i/friends/me').set({'uid': 'me'});
    }
    await AccountDeletionService(db, 'me').deleteCloudData();
    expect(await count(db.collection('users/me/sessions')), 0);
    expect(
      await count(db.collectionGroup('friends').where('uid', isEqualTo: 'me')),
      0,
    );
  });
}
