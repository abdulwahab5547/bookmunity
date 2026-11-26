import 'package:cloud_firestore/cloud_firestore.dart';

import 'community_models.dart';
import 'social_models.dart';

// Reports and blocking. Field names and limits mirror the "REPORTS AND
// BLOCKING" block in firestore.rules; change both together. See
// docs/cloud-data.md#reports-and-blocking.

/// Limits enforced by firestore.rules.
abstract final class ModerationLimits {
  /// Optional details the reporter types.
  static const details = 500;

  /// Copy of the reported text, kept so moderators can read it even after
  /// the original is deleted.
  static const snapshot = 1000;

  /// Reported items remembered (and hidden) per account.
  static const hiddenItems = 300;
}

/// Why something was reported. [name] is what is stored.
enum ReportReason {
  spam('Spam or scam'),
  harassment('Harassment or bullying'),
  hate('Hate speech'),
  sexualOrViolent('Sexual or violent content'),
  spoilers('Spoilers without warning'),
  other('Something else');

  const ReportReason(this.label);

  final String label;
}

/// What kind of thing a report is about. [name] is what is stored.
enum ReportTargetType {
  post('post'),
  comment('comment'),
  review('review'),
  profile('reader');

  const ReportTargetType(this.noun);

  /// "post", "comment", "review", "reader" (for sheet titles).
  final String noun;
}

/// The reader behind some content: enough to block them.
class ReaderRef {
  const ReaderRef({
    required this.uid,
    required this.username,
    required this.displayName,
  });

  final String uid;
  final String username;
  final String displayName;

  /// Display name, or @username when there is none.
  String get name => displayName.isEmpty ? '@$username' : displayName;
}

/// Something that can be reported, with the fields the report stores.
class ReportTarget {
  const ReportTarget._({
    required this.type,
    required this.reader,
    required this.snapshot,
    this.postId = '',
    this.commentId = '',
    this.bookKey = '',
  });

  factory ReportTarget.post(Post post) => ReportTarget._(
    type: ReportTargetType.post,
    reader: ReaderRef(
      uid: post.authorUid,
      username: post.authorUsername,
      displayName: post.authorDisplayName,
    ),
    postId: post.id,
    snapshot: _join([
      post.title,
      post.badgeTitle,
      if (post.quote.isNotEmpty) '“${post.quote}”',
      post.text,
    ]),
  );

  factory ReportTarget.comment(String postId, PostComment comment) =>
      ReportTarget._(
        type: ReportTargetType.comment,
        reader: ReaderRef(
          uid: comment.authorUid,
          username: comment.authorUsername,
          displayName: comment.authorDisplayName,
        ),
        postId: postId,
        commentId: comment.id,
        snapshot: comment.text,
      );

  /// [bookKey] is the book's key as used by `books/{bookKey}`.
  factory ReportTarget.review(String bookKey, Review review, {String? title}) =>
      ReportTarget._(
        type: ReportTargetType.review,
        reader: ReaderRef(
          uid: review.uid,
          username: review.username,
          displayName: review.displayName,
        ),
        bookKey: reviewDocKey(bookKey),
        snapshot: _join([?title, '${review.rating}/5', review.text]),
      );

  factory ReportTarget.profile(Profile profile) => ReportTarget._(
    type: ReportTargetType.profile,
    reader: ReaderRef(
      uid: profile.uid,
      username: profile.username,
      displayName: profile.displayName,
    ),
    snapshot: _join([
      '${profile.displayName} (@${profile.username})',
      profile.bio,
    ]),
  );

  final ReportTargetType type;

  /// Whose content it is.
  final ReaderRef reader;

  final String postId;
  final String commentId;
  final String bookKey;

  /// The reported text (clipped when stored).
  final String snapshot;

  /// Key used to hide the item from the reporter.
  String get hiddenKey => switch (type) {
    ReportTargetType.post => HiddenKeys.post(postId),
    ReportTargetType.comment => HiddenKeys.comment(postId, commentId),
    ReportTargetType.review => HiddenKeys.review(bookKey, reader.uid),
    ReportTargetType.profile => HiddenKeys.profile(reader.uid),
  };

  /// The `reports/{id}` document, exactly as the rules accept it.
  Map<String, Object> toReportMap({
    required String reporterUid,
    required ReportReason reason,
    String details = '',
  }) => {
    'reporterUid': reporterUid,
    'targetType': type.name,
    'targetUid': reader.uid,
    if (postId.isNotEmpty) 'postId': postId,
    if (commentId.isNotEmpty) 'commentId': commentId,
    if (bookKey.isNotEmpty) 'bookKey': bookKey,
    'reason': reason.name,
    'details': _clip(details, ModerationLimits.details),
    'snapshot': _clip(snapshot, ModerationLimits.snapshot),
    'createdAt': FieldValue.serverTimestamp(),
  };

  static String _join(List<String> parts) =>
      parts.map((part) => part.trim()).where((p) => p.isNotEmpty).join('\n');

  static String _clip(String value, int max) {
    final trimmed = value.trim();
    return trimmed.length > max ? trimmed.substring(0, max) : trimmed;
  }
}

/// Keys of reported items hidden from the reporter.
abstract final class HiddenKeys {
  static String post(String postId) => 'post:$postId';
  static String comment(String postId, String commentId) =>
      'comment:$postId/$commentId';
  static String review(String bookKey, String uid) =>
      'review:${reviewDocKey(bookKey)}/$uid';
  static String profile(String uid) => 'profile:$uid';
}

/// `users/{me}/blocked/{uid}`: a reader the user blocked.
class BlockedReader {
  const BlockedReader({
    required this.uid,
    required this.username,
    required this.displayName,
    this.createdAt,
  });

  factory BlockedReader.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data() ?? const {};
    final username = data['username'];
    final displayName = data['displayName'];
    final createdAt = data['createdAt'];
    return BlockedReader(
      uid: doc.id,
      username: username is String ? username : '',
      displayName: displayName is String ? displayName : '',
      createdAt: createdAt is Timestamp ? createdAt.toDate() : null,
    );
  }

  final String uid;
  final String username;
  final String displayName;
  final DateTime? createdAt;

  String get name => displayName.isEmpty ? '@$username' : displayName;
}

/// What the user does not want to see: blocked readers and reported items.
class ContentFilter {
  const ContentFilter({this.blocked = const {}, this.hidden = const {}});

  static const none = ContentFilter();

  /// Uids of blocked readers.
  final Set<String> blocked;

  /// [HiddenKeys] of reported items.
  final Set<String> hidden;

  bool isBlocked(String uid) => blocked.contains(uid);

  bool showsPost(Post post) =>
      !blocked.contains(post.authorUid) &&
      !hidden.contains(HiddenKeys.post(post.id));

  bool showsComment(String postId, PostComment comment) =>
      !blocked.contains(comment.authorUid) &&
      !hidden.contains(HiddenKeys.comment(postId, comment.id));

  bool showsReview(String bookKey, Review review) =>
      !blocked.contains(review.uid) &&
      !hidden.contains(HiddenKeys.review(bookKey, review.uid));

  /// Threads without blocked or reported comments. A hidden top-level
  /// comment takes its replies with it.
  List<CommentThread> threads(String postId, List<PostComment> comments) => [
    for (final thread in CommentThread.group(comments))
      if (showsComment(postId, thread.comment))
        CommentThread(thread.comment, [
          for (final reply in thread.replies)
            if (showsComment(postId, reply)) reply,
        ]),
  ];
}
