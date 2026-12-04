/**
 * Bookmunity Cloud Functions: push notifications for the social layer.
 *
 *   friendRequests/{id} created               -> "New friend request" to toUid
 *   friendRequests/{id} deleted (accepted)    -> "Friend request accepted" to fromUid
 *   posts/{postId}/comments/{id} created      -> "New comment" to the post author,
 *                                                "New reply" to the parent comment's author
 *   posts/{postId}/reactions/{uid} created    -> "New reaction" to the post author
 *
 * Wording and ids live in core.ts; sending in push.ts.
 */
import { initializeApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';
import { setGlobalOptions } from 'firebase-functions/v2';
import { onDocumentCreated, onDocumentDeleted } from 'firebase-functions/v2/firestore';

import {
  commentRecipients,
  friendRequestAlert,
  reactionAlert,
  readerName,
  requestAcceptedAlert,
} from './core.js';
import { notify } from './push.js';

/**
 * Region of every function. Firestore triggers (2nd gen) must run in the
 * same location as the Firestore database: change this if the (default)
 * database is not in us-central1 (a multi-region "nam5" database also uses
 * us-central1; "eur3" uses europe-west1, etc.).
 */
export const REGION = 'us-central1';

setGlobalOptions({ region: REGION, maxInstances: 10 });

initializeApp();

const asString = (value: unknown): string => (typeof value === 'string' ? value : '');

/** A friend request was sent: tell the recipient. */
export const onFriendRequestCreated = onDocumentCreated('friendRequests/{requestId}', async (event) => {
  const request = event.data?.data();
  if (!request) return;
  const fromUid = asString(request.fromUid);
  const toUid = asString(request.toUid);
  if (!fromUid || !toUid || fromUid === toUid) return;

  const name = readerName(request.fromDisplayName, request.fromUsername);
  await notify(toUid, fromUid, friendRequestAlert(fromUid, name));
});

/**
 * A friend request went away. Accepting writes both friend docs and deletes
 * the request in one batch, so if the sender now has the recipient as a
 * friend the request was accepted: tell the sender. Declined or cancelled
 * requests leave no friend doc and send nothing.
 */
export const onFriendRequestDeleted = onDocumentDeleted('friendRequests/{requestId}', async (event) => {
  const request = event.data?.data();
  if (!request) return;
  const fromUid = asString(request.fromUid);
  const toUid = asString(request.toUid);
  if (!fromUid || !toUid || fromUid === toUid) return;

  const friend = await getFirestore().doc(`users/${fromUid}/friends/${toUid}`).get();
  if (!friend.exists) return;

  const name = readerName(request.toDisplayName, request.toUsername);
  await notify(fromUid, toUid, requestAcceptedAlert(toUid, name));
});

/** A comment or reply was added: tell the post author and the replied-to reader. */
export const onCommentCreated = onDocumentCreated(
  'posts/{postId}/comments/{commentId}',
  async (event) => {
    const comment = event.data?.data();
    if (!comment) return;
    const { postId } = event.params;
    const commenterUid = asString(comment.authorUid);
    if (!commenterUid) return;
    const parentId = asString(comment.parentId);

    const db = getFirestore();
    const post = db.doc(`posts/${postId}`);
    // The post and (for a reply) the parent comment in one round trip.
    const [postSnap, parentSnap] = await db.getAll(
      post,
      ...(parentId ? [post.collection('comments').doc(parentId)] : []),
    );
    if (!postSnap.exists) return; // Post deleted in the meantime.

    const recipients = commentRecipients({
      postId,
      postAuthorUid: asString(postSnap.get('authorUid')) || undefined,
      postTitle: postSnap.get('title'),
      commenterUid,
      commenterName: readerName(comment.authorDisplayName, comment.authorUsername),
      text: comment.text,
      parentId,
      parentAuthorUid: asString(parentSnap?.get('authorUid')) || undefined,
    });
    await Promise.all(recipients.map(({ uid, alert }) => notify(uid, commenterUid, alert)));
  },
);

/**
 * A reader reacted to a post for the first time (changing the reaction type
 * is an update and sends nothing): tell the post author.
 */
export const onReactionCreated = onDocumentCreated(
  'posts/{postId}/reactions/{reactorUid}',
  async (event) => {
    const reaction = event.data?.data();
    if (!reaction) return;
    const { postId, reactorUid } = event.params;

    const post = await getFirestore().doc(`posts/${postId}`).get();
    if (!post.exists) return;
    const authorUid = asString(post.get('authorUid'));
    if (!authorUid || authorUid === reactorUid) return;

    const name = readerName(reaction.displayName, reaction.username);
    await notify(authorUid, reactorUid, reactionAlert(postId, post.get('title'), name));
  },
);
