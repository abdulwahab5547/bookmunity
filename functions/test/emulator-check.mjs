#!/usr/bin/env node
// Exercises the push notification triggers end to end in the emulators.
// The functions run in dry-run mode there, so instead of calling FCM they
// write each built message to `_pushLog`, which this script checks.
//
// Build first, then run from the repo root:
//
//   npm --prefix functions run build
//   firebase emulators:exec --only auth,firestore,functions --project demo-bookmunity \
//     "node functions/test/emulator-check.mjs"
//
// Seeds data with the Admin SDK (rules do not apply). Exits non-zero if any
// check fails.

import assert from 'node:assert/strict';

import { initializeApp } from 'firebase-admin/app';
import { FieldValue, getFirestore } from 'firebase-admin/firestore';

import { alertId } from '../lib/core.js';

if (!process.env.FIRESTORE_EMULATOR_HOST) {
  console.error('FIRESTORE_EMULATOR_HOST is not set: run this through `firebase emulators:exec`.');
  process.exit(1);
}

initializeApp({ projectId: process.env.GCLOUD_PROJECT || 'demo-bookmunity' });
const db = getFirestore();

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// --- Readers ---------------------------------------------------------------
// alice: posts and receives most alerts (two devices)
// bob, carol: friends-to-be who comment and react
// dave: blocked by alice
// erin: has friend alerts turned off
// nameless: no display name, so shows as @nameless
const readers = {
  alice: { username: 'alice', displayName: 'Alice A' },
  bob: { username: 'bob', displayName: 'Bob B' },
  carol: { username: 'carol', displayName: 'Carol C' },
  dave: { username: 'dave', displayName: 'Dave D' },
  erin: { username: 'erin', displayName: 'Erin E' },
  nameless: { username: 'nameless', displayName: '  ' },
};

async function seed() {
  const batch = db.batch();
  for (const [uid, reader] of Object.entries(readers)) {
    batch.set(db.doc(`profiles/${uid}`), { uid, ...reader, usernameLower: reader.username });
    batch.set(db.doc(`users/${uid}/devices/phone`), {
      token: `tok-${uid}`,
      platform: 'android',
      updatedAt: FieldValue.serverTimestamp(),
    });
  }
  batch.set(db.doc('users/alice/devices/tablet'), {
    token: 'tok-alice-ipad',
    platform: 'ios',
    updatedAt: FieldValue.serverTimestamp(),
  });
  batch.set(db.doc('users/alice/blocked/dave'), { uid: 'dave', username: 'dave', displayName: 'Dave D' });
  batch.set(db.doc('users/erin/private/settings'), { values: { friend_alerts: false } });
  batch.set(db.doc('users/bob/private/settings'), { values: { friend_alerts: true } });
  batch.set(db.doc('posts/alice_review_dune'), {
    authorUid: 'alice',
    authorUsername: 'alice',
    authorDisplayName: 'Alice A',
    type: 'review',
    visibility: 'public',
    title: 'Dune',
    text: 'Great',
    reactions: { like: 0, love: 0, haha: 0, wow: 0, sad: 0 },
    commentCount: 0,
  });
  batch.set(db.doc('posts/alice_badge_x'), {
    authorUid: 'alice',
    type: 'badge',
    visibility: 'public',
    title: '',
    reactions: { like: 0, love: 0, haha: 0, wow: 0, sad: 0 },
    commentCount: 0,
  });
  await batch.commit();
}

function request(from, to) {
  return db.doc(`friendRequests/${from}_${to}`).set({
    fromUid: from,
    toUid: to,
    fromUsername: readers[from].username,
    fromDisplayName: readers[from].displayName,
    toUsername: readers[to].username,
    toDisplayName: readers[to].displayName,
    createdAt: FieldValue.serverTimestamp(),
  });
}

/** What the app's accept does: both friend docs and the request delete in one batch. */
async function accept(from, to) {
  const batch = db.batch();
  batch.set(db.doc(`users/${from}/friends/${to}`), { uid: to, ...readers[to] });
  batch.set(db.doc(`users/${to}/friends/${from}`), { uid: from, ...readers[from] });
  batch.delete(db.doc(`friendRequests/${from}_${to}`));
  await batch.commit();
}

function comment(postId, id, author, text, parentId = '') {
  return db.doc(`posts/${postId}/comments/${id}`).set({
    authorUid: author,
    authorUsername: readers[author].username,
    authorDisplayName: readers[author].displayName,
    text,
    parentId,
    createdAt: FieldValue.serverTimestamp(),
  });
}

function react(postId, reactor, type = 'like') {
  return db.doc(`posts/${postId}/reactions/${reactor}`).set({
    uid: reactor,
    type,
    username: readers[reactor].username,
    displayName: readers[reactor].displayName,
    updatedAt: FieldValue.serverTimestamp(),
  });
}

// --- Scenario --------------------------------------------------------------

const longText = 'This is a long comment that goes on and on about sandworms, spice and politics until it gets cut.';

await seed();
// Give the functions emulator a moment to finish loading the triggers.
await sleep(1500);

// 1. Friend request -> recipient. 2. Accepted -> sender.
await request('bob', 'alice');
await sleep(1500); // Let the create trigger run before the delete.
await accept('bob', 'alice');

// Declined request: created then deleted without friend docs. Only the
// "new request" alert, never "accepted".
await request('carol', 'alice');
await sleep(1500);
await db.doc('friendRequests/carol_alice').delete();

// Blocked sender and alerts-off recipient: nothing.
await request('dave', 'alice');
await request('bob', 'erin');

// Nameless sender shows as @nameless.
await request('nameless', 'bob');

// 3. Comments and replies.
await comment('alice_review_dune', 'c1', 'bob', 'Loved it!'); // alice: comments
await comment('alice_review_dune', 'c2', 'carol', longText, 'c1'); // alice: comments, bob: replies
await comment('alice_review_dune', 'c3', 'alice', 'Thanks Bob', 'c1'); // bob: replies (merged id)
await comment('alice_review_dune', 'c4', 'bob', 'Me again', 'c1'); // alice only (own parent)
await comment('alice_review_dune', 'c5', 'dave', 'Blocked comment'); // alice blocked dave: nothing
await comment('alice_badge_x', 'c6', 'carol', 'Congrats'); // no title: no "about"

// 4. Reactions: create notifies, update does not, own reaction does not.
await react('alice_review_dune', 'carol', 'like');
await react('alice_review_dune', 'alice', 'love');
await react('alice_badge_x', 'bob', 'wow');
await sleep(1500);
await react('alice_review_dune', 'carol', 'love'); // update

// --- Expected log ------------------------------------------------------------

const commentsDune = 'Carol C commented on your post about “Dune”: “';
const expected = [
  { to: 'alice', kind: 'request', subject: 'bob', title: 'New friend request', body: 'Bob B wants to be friends.' },
  { to: 'bob', kind: 'friend', subject: 'alice', title: 'Friend request accepted', body: 'Alice A accepted your friend request.' },
  { to: 'alice', kind: 'request', subject: 'carol', title: 'New friend request', body: 'Carol C wants to be friends.' },
  { to: 'bob', kind: 'request', subject: 'nameless', title: 'New friend request', body: '@nameless wants to be friends.' },
  { to: 'alice', kind: 'comments', subject: 'alice_review_dune', title: 'New comment', body: 'Bob B commented on your post about “Dune”: “Loved it!”' },
  { to: 'alice', kind: 'comments', subject: 'alice_review_dune', title: 'New comment', bodyStartsWith: commentsDune },
  { to: 'bob', kind: 'replies', subject: 'alice_review_dune:c1', title: 'New reply', bodyStartsWith: 'Carol C replied to your comment: “This is a long' },
  { to: 'bob', kind: 'replies', subject: 'alice_review_dune:c1', title: 'New reply', body: 'Alice A replied to your comment: “Thanks Bob”' },
  { to: 'alice', kind: 'comments', subject: 'alice_review_dune', title: 'New comment', body: 'Bob B commented on your post about “Dune”: “Me again”' },
  { to: 'alice', kind: 'comments', subject: 'alice_badge_x', title: 'New comment', body: 'Carol C commented on your post: “Congrats”' },
  { to: 'alice', kind: 'reactions', subject: 'alice_review_dune', title: 'New reaction', body: 'Carol C reacted to your post about “Dune”.' },
  { to: 'alice', kind: 'reactions', subject: 'alice_badge_x', title: 'New reaction', body: 'Bob B reacted to your post.' },
];

async function readLog() {
  const snap = await db.collection('_pushLog').get();
  return snap.docs.map((d) => d.data());
}

// Wait for the expected entries, then a little longer so that any unwanted
// extra entry (blocked, alerts off, declined, update) has time to show up.
const deadline = Date.now() + 30000;
let log = await readLog();
while (log.length < expected.length && Date.now() < deadline) {
  await sleep(500);
  log = await readLog();
}
await sleep(4000);
log = await readLog();

let failures = 0;
function check(name, fn) {
  try {
    fn();
    console.log(`ok   ${name}`);
  } catch (error) {
    failures++;
    console.log(`FAIL ${name}\n     ${error.message.split('\n').join('\n     ')}`);
  }
}

const unmatched = [...log];
for (const want of expected) {
  const label = `${want.kind} -> ${want.to}: ${want.body ?? want.bodyStartsWith + '…'}`;
  check(label, () => {
    const index = unmatched.findIndex(
      (e) =>
        e.recipientUid === want.to &&
        e.kind === want.kind &&
        e.subject === want.subject &&
        e.message.notification.title === want.title &&
        (want.body
          ? e.message.notification.body === want.body
          : e.message.notification.body.startsWith(want.bodyStartsWith)),
    );
    assert.ok(index >= 0, `no matching _pushLog entry; got:\n${JSON.stringify(log.map(summary), null, 1)}`);
    const [entry] = unmatched.splice(index, 1);
    const id = alertId(want.kind, want.subject);
    const m = entry.message;
    assert.equal(entry.alertId, id);
    assert.deepEqual(m.tokens, want.to === 'alice' ? ['tok-alice', 'tok-alice-ipad'].sort() : [`tok-${want.to}`]);
    assert.deepEqual(m.android, {
      priority: 'high',
      notification: { channelId: 'friends', tag: `bm-${id}`, icon: 'ic_notification' },
    });
    assert.deepEqual(m.apns, {
      headers: { 'apns-collapse-id': String(id) },
      payload: { aps: { sound: 'default', 'thread-id': want.kind } },
    });
    assert.equal(m.data.kind, want.kind);
    assert.equal(m.data.subject, want.subject);
    assert.equal(m.data.alertId, String(id));
    assert.equal(m.data.route, 'community');
    if (['comments', 'replies', 'reactions'].includes(want.kind)) {
      assert.equal(m.data.postId, want.subject.split(':')[0]);
    } else {
      assert.equal(m.data.postId, undefined);
    }
  });
}

check('long comment is cut to 80 characters with …', () => {
  const entry = log.find((e) => e.message.notification.body.startsWith(commentsDune));
  assert.ok(entry);
  const quoted = entry.message.notification.body.slice(commentsDune.length, -1);
  assert.ok(quoted.endsWith('…'), quoted);
  assert.ok(Array.from(quoted).length <= 80, quoted);
});

check('nothing else was sent (blocked, alerts off, declined, self, reaction update)', () => {
  assert.deepEqual(unmatched.map(summary), []);
});
check('nothing reached erin (friend_alerts=false)', () => {
  assert.ok(!log.some((e) => e.recipientUid === 'erin'));
});
check('nothing from dave reached alice (blocked)', () => {
  assert.ok(!log.some((e) => e.actorUid === 'dave'));
});

function summary(e) {
  return `${e.recipientUid} ${e.kind} ${e.subject}: ${e.message.notification.body}`;
}

console.log(failures ? `\n${failures} check(s) failed` : `\nAll ${expected.length + 4} checks passed`);
process.exit(failures ? 1 : 0);
