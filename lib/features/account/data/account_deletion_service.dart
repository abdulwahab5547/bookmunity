import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/sync/remote_store.dart';
import '../../social/data/community_models.dart';
import '../../social/data/community_repository.dart';
import '../../social/data/social_models.dart';

/// What the deletion is busy with, for the progress screen.
enum AccountDeletionStep {
  posts('Removing your posts'),
  comments('Removing your comments'),
  reactions('Removing your reactions'),
  reviews('Removing your reviews and ratings'),
  friends('Removing your friends and friend requests'),
  library('Removing your library and reading data'),
  profile('Removing your profile'),
  account('Closing your account'),
  device('Clearing this device');

  const AccountDeletionStep(this.label);

  final String label;
}

/// Deletes everything in Firestore that belongs to, or points to, one
/// account. Layout: docs/cloud-data.md ("Deleting an account"); the rules it
/// relies on are in the ACCOUNT DELETION block of firestore.rules.
///
/// Safe to run again after a failure: every step looks up what is still
/// there and deletes only that, so a second run finishes the job. Content
/// that hangs off other people's posts goes first, while friendships (and
/// so read access to friends-only posts) still exist; the profile goes
/// last, so the account stays recognisable until everything else is gone.
///
/// Counted documents (comments, reactions) are removed through
/// [CommunityRepository] so post counters stay right.
class AccountDeletionService {
  AccountDeletionService(
    this._db,
    this.uid, {
    this.timeout = const Duration(seconds: 30),
  }) : _community = CommunityRepository(_db, uid);

  final FirebaseFirestore _db;
  final CommunityRepository _community;

  /// The account being deleted (the signed-in user).
  final String uid;

  /// Longest wait for one read or write before giving up (e.g. offline);
  /// anything already sent still completes and a re-run skips it.
  final Duration timeout;

  /// Firestore allows 500 writes per batch; stay well below.
  static const batchLimit = 400;

  /// Collections under `users/{uid}/` deleted wholesale. `friends` is
  /// handled separately because each friendship has a mirror document.
  static const personalCollections = [
    ...SyncCollections.all,
    SyncCollections.private,
    'activity',
    // Readers this account blocked (see moderation_providers.dart).
    'blocked',
    // Push registrations (see push_messages.dart).
    'devices',
  ];

  static const _server = GetOptions(source: Source.server);

  /// Deletes all cloud data of the account. The Firebase Auth user is left
  /// alone; delete it afterwards.
  Future<void> deleteCloudData({
    void Function(AccountDeletionStep step)? onStep,
  }) async {
    onStep?.call(AccountDeletionStep.posts);
    await deletePosts();
    onStep?.call(AccountDeletionStep.comments);
    await deleteComments();
    onStep?.call(AccountDeletionStep.reactions);
    await deleteReactions();
    onStep?.call(AccountDeletionStep.reviews);
    await _deleteAll(
      _db.collectionGroup('reviews').where('uid', isEqualTo: uid),
    );
    onStep?.call(AccountDeletionStep.friends);
    await deleteFriends();
    onStep?.call(AccountDeletionStep.library);
    for (final name in personalCollections) {
      await _deleteAll(_user(uid).collection(name));
    }
    onStep?.call(AccountDeletionStep.profile);
    await deleteProfile();
  }

  // -------------------------------------------------------------- posts

  /// The user's posts, each with its comments and reactions.
  Future<void> deletePosts() => _drain(
    _db.collection('posts').where('authorUid', isEqualTo: uid),
    (doc) => _net(_community.deletePost(doc.id)),
  );

  // ----------------------------------------------------------- comments

  /// The user's comments on other people's posts (their own posts' comments
  /// went with the posts). A top-level comment takes its replies with it,
  /// as when it is deleted in the app.
  Future<void> deleteComments() => _drain(
    _db.collectionGroup('comments').where('authorUid', isEqualTo: uid),
    (found) async {
      final doc = await _net(found.reference.get(_server));
      // Already gone, e.g. a reply removed together with its parent.
      if (!doc.exists) return;
      final postRef = doc.reference.parent.parent!;
      final comment = PostComment.fromDoc(doc);
      switch (await _postAccess(postRef)) {
        case _PostAccess.missing:
          // Left over from a deleted post: no counter to keep right.
          await _net(doc.reference.delete());
        case _PostAccess.hidden:
          // E.g. a friends-only post after being unfriended: replies can't
          // be listed, but the comment itself may still be removed.
          await _net(_community.deleteComment(postRef.id, comment));
        case _PostAccess.readable:
          final replies = comment.isReply
              ? const <PostComment>[]
              : (await _net(
                  postRef
                      .collection('comments')
                      .where('parentId', isEqualTo: comment.id)
                      .get(_server),
                )).docs.map(PostComment.fromDoc).toList();
          await _net(
            _community.deleteComment(postRef.id, comment, replies: replies),
          );
      }
    },
  );

  // ---------------------------------------------------------- reactions

  /// The user's reactions on other people's posts, removed with their
  /// counter.
  Future<void> deleteReactions() => _drain(
    _db.collectionGroup('reactions').where('uid', isEqualTo: uid),
    (doc) async {
      final postRef = doc.reference.parent.parent!;
      if (await _postAccess(postRef) == _PostAccess.missing) {
        await _net(doc.reference.delete());
      } else {
        await _net(_community.setReaction(postRef.id, null, _anonymous));
      }
    },
  );

  // ------------------------------------------------------------ friends

  /// Friend requests in both directions, then both sides of every
  /// friendship.
  Future<void> deleteFriends() async {
    final requests = _db.collection('friendRequests');
    await _deleteAll(requests.where('fromUid', isEqualTo: uid));
    await _deleteAll(requests.where('toUid', isEqualTo: uid));

    final friends = _user(uid).collection('friends');
    while (true) {
      // Two deletes per friend.
      final page = await _net(friends.limit(batchLimit ~/ 2).get(_server));
      if (page.docs.isEmpty) return;
      final batch = _db.batch();
      for (final doc in page.docs) {
        batch
          ..delete(_user(doc.id).collection('friends').doc(uid))
          ..delete(doc.reference);
      }
      await _net(batch.commit());
    }
  }

  // ------------------------------------------------------------ profile

  /// Photo, then the username and profile together (the rules require
  /// both in one write, so a username is never freed while a profile still
  /// shows it).
  Future<void> deleteProfile() async {
    await _net(_db.collection('avatars').doc(uid).delete());
    final usernames = _db.collection('usernames');
    final profileRef = _db.collection('profiles').doc(uid);
    final profile = await _net(profileRef.get(_server));
    final claimed = await _net(
      usernames.where('uid', isEqualTo: uid).get(_server),
    );
    final names = {
      ...claimed.docs.map((doc) => doc.id),
      if (profile.data()?['usernameLower'] case final String lower) lower,
    };
    final batch = _db.batch();
    for (final name in names) {
      batch.delete(usernames.doc(name));
    }
    if (profile.exists) batch.delete(profileRef);
    await _net(batch.commit());
  }

  // ------------------------------------------------------------ helpers

  DocumentReference<Map<String, dynamic>> _user(String owner) =>
      _db.collection('users').doc(owner);

  /// Only used to remove a reaction, which needs no profile fields.
  Profile get _anonymous => Profile(
    uid: uid,
    username: '',
    displayName: '',
    booksFinished: 0,
    currentStreak: 0,
    longestStreak: 0,
    badgeCount: 0,
  );

  Future<T> _net<T>(Future<T> future) => future.timeout(timeout);

  Future<_PostAccess> _postAccess(
    DocumentReference<Map<String, dynamic>> postRef,
  ) async {
    try {
      final post = await _net(postRef.get(_server));
      return post.exists ? _PostAccess.readable : _PostAccess.missing;
    } on FirebaseException catch (error) {
      if (error.code == 'permission-denied') return _PostAccess.hidden;
      rethrow;
    }
  }

  /// Deletes every document matching [query], up to [batchLimit] per
  /// write.
  Future<void> _deleteAll(Query<Map<String, dynamic>> query) async {
    while (true) {
      final page = await _net(query.limit(batchLimit).get(_server));
      if (page.docs.isEmpty) return;
      final batch = _db.batch();
      for (final doc in page.docs) {
        batch.delete(doc.reference);
      }
      await _net(batch.commit());
      if (page.docs.length < batchLimit) return;
    }
  }

  /// Runs [handle] on every document matching [query] until none is left.
  /// Each handled document must disappear from the query; one that comes
  /// back is an error, not an endless loop.
  Future<void> _drain(
    Query<Map<String, dynamic>> query,
    Future<void> Function(QueryDocumentSnapshot<Map<String, dynamic>> doc)
    handle,
  ) async {
    final handled = <String>{};
    while (true) {
      final page = await _net(query.limit(50).get(_server));
      final fresh = [
        for (final doc in page.docs)
          if (handled.add(doc.reference.path)) doc,
      ];
      if (fresh.isEmpty) {
        if (page.docs.isEmpty) return;
        throw StateError('Could not delete ${page.docs.first.reference.path}.');
      }
      for (final doc in fresh) {
        await handle(doc);
      }
    }
  }
}

enum _PostAccess { readable, hidden, missing }
