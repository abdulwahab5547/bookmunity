/**
 * The pure part of the push notifications: names, wording, notification ids,
 * FCM message building and who gets notified. Nothing in here talks to
 * Firebase, so it is unit tested directly (test/core.test.mjs).
 *
 * The wording follows lib/features/notifications/friend_alerts.dart, and the
 * ids follow the app's alertId(kind, subject), so a push and a local alert
 * about the same thing replace each other instead of stacking.
 */
import type { MulticastMessage } from 'firebase-admin/messaging';

/** What an alert is about. Also the iOS thread id (alerts group by kind). */
export type AlertKind = 'request' | 'friend' | 'comments' | 'replies' | 'reactions';

/** A notification for one recipient, before it becomes an FCM message. */
export interface Alert {
  kind: AlertKind;
  /** Together with `kind`, identifies what the alert is about. */
  subject: string;
  title: string;
  body: string;
  /** Set for alerts about a post, so the app can open it. */
  postId?: string;
}

/** Longest comment excerpt shown in a notification, ellipsis included. */
export const EXCERPT_LENGTH = 80;

// ---------------------------------------------------------------------------
// Notification ids
// ---------------------------------------------------------------------------

/**
 * 32-bit FNV-1a over the UTF-8 bytes of `text`, as an unsigned number.
 * Offset basis 0x811c9dc5, prime 0x01000193.
 */
export function fnv1a32(text: string): number {
  let hash = 0x811c9dc5;
  for (const byte of new TextEncoder().encode(text)) {
    hash ^= byte;
    // Math.imul keeps the multiplication in 32 bits; >>> 0 makes it unsigned.
    hash = Math.imul(hash, 0x01000193) >>> 0;
  }
  return hash >>> 0;
}

/**
 * Notification id for an alert. Above 1000 so it never collides with the
 * reading reminders, and the same for the same kind and subject, so a newer
 * alert replaces the older one (Android tag / iOS collapse id).
 */
export function alertId(kind: string, subject: string): number {
  return 1000 + (fnv1a32(`${kind}:${subject}`) % 1000000000);
}

// ---------------------------------------------------------------------------
// Wording
// ---------------------------------------------------------------------------

/** How a reader is named: display name, else @username, else "A reader". */
export function readerName(displayName?: unknown, username?: unknown): string {
  const display = typeof displayName === 'string' ? displayName.trim() : '';
  if (display) return display;
  const handle = typeof username === 'string' ? username.trim() : '';
  return handle ? `@${handle}` : 'A reader';
}

/**
 * Shortens `text` to at most `max` characters (counting code points, so
 * emoji are never cut in half), ending with "…" when it was cut. Runs of
 * whitespace, line breaks included, become single spaces.
 */
export function excerpt(text: unknown, max = EXCERPT_LENGTH): string {
  const flat = (typeof text === 'string' ? text : '').replace(/\s+/g, ' ').trim();
  const chars = Array.from(flat);
  if (chars.length <= max) return flat;
  return `${chars.slice(0, max - 1).join('').trimEnd()}…`;
}

/** " about “Title”", or nothing for a post without a title (badges). */
function aboutTitle(postTitle: unknown): string {
  const title = typeof postTitle === 'string' ? postTitle.trim() : '';
  return title ? ` about “${title}”` : '';
}

export function friendRequestAlert(fromUid: string, fromName: string): Alert {
  return {
    kind: 'request',
    subject: fromUid,
    title: 'New friend request',
    body: `${fromName} wants to be friends.`,
  };
}

export function requestAcceptedAlert(toUid: string, toName: string): Alert {
  return {
    kind: 'friend',
    subject: toUid,
    title: 'Friend request accepted',
    body: `${toName} accepted your friend request.`,
  };
}

export function commentAlert(
  postId: string,
  postTitle: unknown,
  commenterName: string,
  text: unknown,
): Alert {
  return {
    kind: 'comments',
    subject: postId,
    title: 'New comment',
    body: `${commenterName} commented on your post${aboutTitle(postTitle)}: “${excerpt(text)}”`,
    postId,
  };
}

export function replyAlert(
  postId: string,
  parentId: string,
  replierName: string,
  text: unknown,
): Alert {
  return {
    kind: 'replies',
    subject: `${postId}:${parentId}`,
    title: 'New reply',
    body: `${replierName} replied to your comment: “${excerpt(text)}”`,
    postId,
  };
}

export function reactionAlert(postId: string, postTitle: unknown, reactorName: string): Alert {
  return {
    kind: 'reactions',
    subject: postId,
    title: 'New reaction',
    body: `${reactorName} reacted to your post${aboutTitle(postTitle)}.`,
    postId,
  };
}

// ---------------------------------------------------------------------------
// FCM message
// ---------------------------------------------------------------------------

/** The FCM message for `alert`, sent to every device token of the recipient. */
export function buildMessage(alert: Alert, tokens: string[]): MulticastMessage {
  const id = alertId(alert.kind, alert.subject);
  const data: Record<string, string> = {
    kind: alert.kind,
    subject: alert.subject,
    alertId: String(id),
    route: 'community',
  };
  if (alert.postId) data.postId = alert.postId;
  return {
    tokens,
    notification: { title: alert.title, body: alert.body },
    android: {
      priority: 'high',
      notification: { channelId: 'friends', tag: `bm-${id}`, icon: 'ic_notification' },
    },
    apns: {
      headers: { 'apns-collapse-id': String(id) },
      payload: { aps: { sound: 'default', 'thread-id': alert.kind } },
    },
    data,
  };
}

/**
 * Whether a failed send means the token is dead and its device doc should be
 * deleted (app uninstalled, token rotated, or not a token at all).
 */
export function isDeadTokenError(error: { code?: string; message?: string } | undefined): boolean {
  if (!error) return false;
  switch (error.code) {
    case 'messaging/registration-token-not-registered':
    case 'messaging/invalid-registration-token':
      return true;
    case 'messaging/invalid-argument':
      // Also used for bad payloads; only a complaint about the token counts.
      return /registration token/i.test(error.message ?? '');
    default:
      return false;
  }
}

// ---------------------------------------------------------------------------
// Recipient decisions (given data the triggers fetched)
// ---------------------------------------------------------------------------

/**
 * Whether the recipient wants friend alerts, from the data of
 * users/{uid}/private/settings. A missing doc or key means on.
 */
export function friendAlertsEnabled(settings: Record<string, unknown> | undefined): boolean {
  const values = settings?.values;
  if (!values || typeof values !== 'object') return true;
  return (values as Record<string, unknown>).friend_alerts !== false;
}

/** Everything known about a recipient when deciding whether to push. */
export interface RecipientState {
  /** Data of users/{uid}/private/settings, undefined when missing. */
  settings: Record<string, unknown> | undefined;
  /** Whether users/{uid}/blocked/{actorUid} exists. */
  blockedActor: boolean;
}

/** Whether to push to a recipient at all (before looking at their devices). */
export function shouldNotify(state: RecipientState): boolean {
  return !state.blockedActor && friendAlertsEnabled(state.settings);
}

/** One recipient of a new comment and the alert they get. */
export interface CommentRecipient {
  uid: string;
  alert: Alert;
}

/**
 * Who hears about a new comment: the post author ("New comment") unless they
 * wrote it, and for a reply the parent comment's author ("New reply") unless
 * they wrote it or already got the post author's alert.
 */
export function commentRecipients(input: {
  postId: string;
  postAuthorUid: string | undefined;
  postTitle: unknown;
  commenterUid: string;
  commenterName: string;
  text: unknown;
  parentId: string;
  /** Author of the parent comment; undefined for top-level comments or when it is gone. */
  parentAuthorUid: string | undefined;
}): CommentRecipient[] {
  const recipients: CommentRecipient[] = [];
  const { postId, postAuthorUid, commenterUid, commenterName, text, parentId, parentAuthorUid } =
    input;
  if (postAuthorUid && postAuthorUid !== commenterUid) {
    recipients.push({
      uid: postAuthorUid,
      alert: commentAlert(postId, input.postTitle, commenterName, text),
    });
  }
  if (
    parentId &&
    parentAuthorUid &&
    parentAuthorUid !== commenterUid &&
    parentAuthorUid !== postAuthorUid
  ) {
    recipients.push({
      uid: parentAuthorUid,
      alert: replyAlert(postId, parentId, commenterName, text),
    });
  }
  return recipients;
}
