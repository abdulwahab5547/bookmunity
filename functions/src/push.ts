/**
 * Delivery: checks a recipient's settings and block list, looks up their
 * device tokens, and sends (or, in dry run, logs) the FCM message. Also
 * removes device docs whose tokens FCM says are dead.
 */
import { getFirestore, FieldValue, type DocumentReference } from 'firebase-admin/firestore';
import { getMessaging } from 'firebase-admin/messaging';
import { logger } from 'firebase-functions';

import { alertId, buildMessage, isDeadTokenError, shouldNotify, type Alert } from './core.js';

/** Where dry-run messages go, for the emulator check to read. */
export const PUSH_LOG = '_pushLog';

/**
 * No real pushes when PUSH_DRY_RUN=1 or inside the functions emulator: the
 * built message is written to `_pushLog` instead.
 */
export function isDryRun(): boolean {
  return process.env.PUSH_DRY_RUN === '1' || process.env.FUNCTIONS_EMULATOR === 'true';
}

/**
 * Pushes `alert` to every device of `recipientUid`, unless they turned friend
 * alerts off or blocked `actorUid` (the reader who caused the alert).
 */
export async function notify(recipientUid: string, actorUid: string, alert: Alert): Promise<void> {
  const db = getFirestore();
  const user = db.collection('users').doc(recipientUid);

  // Settings and block check in one round trip.
  const [settings, blocked] = await db.getAll(
    user.collection('private').doc('settings'),
    user.collection('blocked').doc(actorUid),
  );
  if (!shouldNotify({ settings: settings.data(), blockedActor: blocked.exists })) {
    logger.debug('Push skipped (alerts off or actor blocked)', { recipientUid, kind: alert.kind });
    return;
  }

  // One device doc per install. Several docs may share a token (reinstall
  // before the old doc was cleaned up), so send each token once.
  const devices = await user.collection('devices').get();
  const refsByToken = new Map<string, DocumentReference[]>();
  for (const device of devices.docs) {
    const token = device.get('token');
    if (typeof token !== 'string' || token.length === 0) continue;
    refsByToken.set(token, [...(refsByToken.get(token) ?? []), device.ref]);
  }
  const tokens = [...refsByToken.keys()];
  if (tokens.length === 0) return;

  const message = buildMessage(alert, tokens);

  if (isDryRun()) {
    await db.collection(PUSH_LOG).add({
      recipientUid,
      actorUid,
      kind: alert.kind,
      subject: alert.subject,
      alertId: alertId(alert.kind, alert.subject),
      message,
      createdAt: FieldValue.serverTimestamp(),
    });
    return;
  }

  // sendEachForMulticast takes up to 500 tokens; nobody has that many installs.
  const result = await getMessaging().sendEachForMulticast(message);

  const dead: DocumentReference[] = [];
  result.responses.forEach((response, index) => {
    if (response.success) return;
    if (isDeadTokenError(response.error)) {
      dead.push(...(refsByToken.get(tokens[index]) ?? []));
    } else {
      logger.warn('Push failed', {
        recipientUid,
        kind: alert.kind,
        code: response.error?.code,
        message: response.error?.message,
      });
    }
  });
  if (dead.length > 0) {
    const batch = db.batch();
    for (const ref of dead) batch.delete(ref);
    await batch.commit();
    logger.info('Removed dead device tokens', { recipientUid, count: dead.length });
  }
}
