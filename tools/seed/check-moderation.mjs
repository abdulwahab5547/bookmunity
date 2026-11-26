#!/usr/bin/env node
// Exercises the "REPORTS AND BLOCKING" rules (and the blocking conditions
// added to the Community rules) against the local emulator with the client
// SDK, writing exactly what the app writes. Self-contained: it creates its
// own throwaway readers (@qa_mod_alice, @qa_mod_bob, @qa_mod_carol).
//
//   firebase emulators:exec --only auth,firestore --project demo-bookmunity \
//     "node tools/seed/check-moderation.mjs --emulator"
//
// Exits non-zero if any check fails.

import { initializeApp } from 'firebase/app';
import {
  connectAuthEmulator,
  createUserWithEmailAndPassword,
  getAuth,
  signInWithEmailAndPassword,
  signOut,
} from 'firebase/auth';
import {
  collection,
  connectFirestoreEmulator,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  getFirestore,
  increment,
  orderBy,
  query,
  runTransaction,
  serverTimestamp,
  setDoc,
  updateDoc,
  where,
  writeBatch,
} from 'firebase/firestore';

if (!process.argv.includes('--emulator')) {
  console.error('Only runs against the emulator: node check-moderation.mjs --emulator');
  process.exit(1);
}

const app = initializeApp({ apiKey: 'demo', projectId: 'demo-bookmunity' });
const auth = getAuth(app);
const db = getFirestore(app);
connectAuthEmulator(auth, 'http://127.0.0.1:9099', { disableWarnings: true });
connectFirestoreEmulator(db, '127.0.0.1', 8080);

const PASSWORD = process.env.SEED_PASSWORD ?? 'bookmunity-seed';
const results = [];

async function signIn(username) {
  await signOut(auth);
  const email = `${username}@seed.bookmunity.app`;
  try {
    return (await signInWithEmailAndPassword(auth, email, PASSWORD)).user.uid;
  } catch {
    return (await createUserWithEmailAndPassword(auth, email, PASSWORD)).user.uid;
  }
}

async function ensureProfile(uid, username, displayName) {
  if ((await getDoc(doc(db, 'profiles', uid))).exists()) return;
  const batch = writeBatch(db);
  batch.set(doc(db, 'usernames', username), { uid });
  batch.set(doc(db, 'profiles', uid), {
    uid, username, usernameLower: username, displayName,
    booksFinished: 0, currentStreak: 0, longestStreak: 0, badgeCount: 0,
    createdAt: serverTimestamp(), updatedAt: serverTimestamp(),
  });
  await batch.commit();
}

async function allowed(label, action) {
  try {
    const detail = await action();
    results.push([true, 'allow', label, detail ?? '']);
  } catch (error) {
    results.push([false, 'allow', label, `${error.code ?? ''} ${error.message.split('\n')[0]}`]);
  }
}

async function denied(label, action) {
  try {
    await action();
    results.push([false, 'deny ', label, 'was allowed']);
  } catch (error) {
    const ok = error.code === 'permission-denied';
    results.push([ok, 'deny ', label, ok ? '' : `${error.code} ${error.message}`]);
  }
}

const expect = (condition, message) => {
  if (!condition) throw new Error(message);
  return message;
};

const zero = { like: 0, love: 0, haha: 0, wow: 0, sad: 0 };
const post = (uid, profile, extra = {}) => ({
  authorUid: uid,
  authorUsername: profile.username,
  authorDisplayName: profile.displayName,
  type: 'quote',
  visibility: 'public',
  bookKey: 'emma|jane-austen',
  title: 'Emma',
  author: 'Jane Austen',
  coverUrl: '',
  rating: 0,
  text: 'A note',
  quote: 'Silly things do cease to be silly if they are done by sensible people.',
  chapter: '',
  progress: 0,
  badgeId: '',
  badgeTitle: '',
  reactions: zero,
  commentCount: 0,
  commentOpId: '',
  createdAt: serverTimestamp(),
  updatedAt: serverTimestamp(),
  ...extra,
});

// Mirrors CommunityRepository.setReaction.
const react = (postId, uid, profile, type) =>
  runTransaction(db, async (transaction) => {
    const ref = doc(db, 'posts', postId, 'reactions', uid);
    const current = await transaction.get(ref);
    const before = current.exists() ? current.data().type : null;
    const changes = {};
    if (before) changes[`reactions.${before}`] = increment(-1);
    if (type) changes[`reactions.${type}`] = increment(1);
    transaction.update(doc(db, 'posts', postId), changes);
    if (type) {
      transaction.set(ref, { uid, type, username: profile.username, displayName: profile.displayName, updatedAt: serverTimestamp() });
    } else {
      transaction.delete(ref);
    }
  });

// Mirrors CommunityRepository.addComment / _deleteOne.
const comment = async (postId, uid, profile, text, parentId = '') => {
  const ref = doc(collection(db, 'posts', postId, 'comments'));
  const batch = writeBatch(db);
  batch.set(ref, { authorUid: uid, authorUsername: profile.username, authorDisplayName: profile.displayName, text, parentId, createdAt: serverTimestamp() });
  batch.update(doc(db, 'posts', postId), { commentCount: increment(1), commentOpId: ref.id });
  await batch.commit();
  return ref.id;
};
const uncomment = (postId, commentId) => {
  const batch = writeBatch(db);
  batch.delete(doc(db, 'posts', postId, 'comments', commentId));
  batch.update(doc(db, 'posts', postId), { commentCount: increment(-1), commentOpId: commentId });
  return batch.commit();
};

// Mirrors SocialRepository.sendRequest / acceptRequest.
const sendRequest = (from, fromProfile, to, toProfile) =>
  setDoc(doc(db, 'friendRequests', `${from}_${to}`), {
    fromUid: from, toUid: to,
    fromUsername: fromProfile.username, fromDisplayName: fromProfile.displayName,
    toUsername: toProfile.username, toDisplayName: toProfile.displayName,
    createdAt: serverTimestamp(),
  });
const acceptRequest = (me, meProfile, from, fromProfile) => {
  const batch = writeBatch(db);
  batch.set(doc(db, 'users', me, 'friends', from), { uid: from, username: fromProfile.username, displayName: fromProfile.displayName, since: serverTimestamp() });
  batch.set(doc(db, 'users', from, 'friends', me), { uid: me, username: meProfile.username, displayName: meProfile.displayName, since: serverTimestamp() });
  batch.delete(doc(db, 'friendRequests', `${from}_${me}`));
  return batch.commit();
};

// Mirrors SocialRepository.block: the block plus ending the friendship and
// pending requests both ways, in one batch.
const block = async (me, other, otherProfile) => {
  const requests = await Promise.all([
    getDocs(query(collection(db, 'friendRequests'), where('fromUid', '==', me), where('toUid', '==', other))),
    getDocs(query(collection(db, 'friendRequests'), where('toUid', '==', me), where('fromUid', '==', other))),
  ]);
  const batch = writeBatch(db);
  batch.set(doc(db, 'users', me, 'blocked', other), { uid: other, username: otherProfile.username, displayName: otherProfile.displayName, createdAt: serverTimestamp() });
  batch.delete(doc(db, 'users', me, 'friends', other));
  batch.delete(doc(db, 'users', other, 'friends', me));
  for (const result of requests) for (const d of result.docs) batch.delete(d.ref);
  await batch.commit();
  return `${requests[0].size + requests[1].size} request(s) removed`;
};

const report = (reporter, extra = {}) => ({
  reporterUid: reporter,
  targetType: 'post',
  targetUid: 'someone',
  postId: 'someone_post',
  reason: 'spam',
  details: '',
  snapshot: 'Buy cheap followers',
  createdAt: serverTimestamp(),
  ...extra,
});

// ------------------------------------------------------------- setup

const alice = { username: 'qa_mod_alice', displayName: 'Mod Alice' };
const bob = { username: 'qa_mod_bob', displayName: 'Mod Bob' };
const carol = { username: 'qa_mod_carol', displayName: 'Mod Carol' };
const bobUid = await signIn(bob.username);
await ensureProfile(bobUid, bob.username, bob.displayName);
const carolUid = await signIn(carol.username);
await ensureProfile(carolUid, carol.username, carol.displayName);
const aliceUid = await signIn(alice.username);
await ensureProfile(aliceUid, alice.username, alice.displayName);

const run = Date.now();
const alicePublic = `${aliceUid}_modpub${run}`;
const aliceFriends = `${aliceUid}_modfr${run}`;
const carolPublic = `${carolUid}_modpub${run}`;

// Alice: a public and a friends-only post; Bob becomes her friend.
await setDoc(doc(db, 'posts', alicePublic), post(aliceUid, alice));
await setDoc(doc(db, 'posts', aliceFriends), post(aliceUid, alice, { visibility: 'friends' }));
for (const d of (await getDocs(collection(db, 'users', aliceUid, 'blocked'))).docs) await deleteDoc(d.ref);
await deleteDoc(doc(db, 'users', aliceUid, 'friends', bobUid));
await deleteDoc(doc(db, 'users', bobUid, 'friends', aliceUid));
await sendRequest(aliceUid, alice, bobUid, bob);

await signIn(bob.username);
for (const d of (await getDocs(collection(db, 'users', bobUid, 'blocked'))).docs) await deleteDoc(d.ref);
await acceptRequest(bobUid, bob, aliceUid, alice);
await react(alicePublic, bobUid, bob, 'like');
const bobComment = await comment(alicePublic, bobUid, bob, 'Before the block');

await signIn(carol.username);
for (const d of (await getDocs(collection(db, 'users', carolUid, 'blocked'))).docs) await deleteDoc(d.ref);
await setDoc(doc(db, 'posts', carolPublic), post(carolUid, carol));

await signIn(alice.username);
const aliceOnCarol = await comment(carolPublic, aliceUid, alice, 'Alice on Carol’s post');

// ------------------------------------------------------- before blocking

await signIn(bob.username);
await allowed('Friend reads the friends-only post before any block', async () =>
  expect((await getDoc(doc(db, 'posts', aliceFriends))).exists(), 'readable'));

// ------------------------------------------------- a block alone (rules)
// Alice blocks Bob without removing the friendship first: the rules alone
// must still protect her.
await signIn(alice.username);
await allowed('Alice blocks Bob (blocked doc only)', () =>
  setDoc(doc(db, 'users', aliceUid, 'blocked', bobUid), { uid: bobUid, username: bob.username, displayName: bob.displayName, createdAt: serverTimestamp() }));
await allowed('Alice lists her blocked readers', async () => {
  const result = await getDocs(collection(db, 'users', aliceUid, 'blocked'));
  return expect(result.size === 1, '1 blocked reader');
});

await signIn(bob.username);
await denied('Blocked friend reads Alice’s friends-only post', () =>
  getDoc(doc(db, 'posts', aliceFriends)));
await denied('Blocked friend lists Alice’s posts in a friends feed (authorUid in)', () =>
  getDocs(query(collection(db, 'posts'), where('authorUid', 'in', [bobUid, aliceUid]), orderBy('createdAt', 'desc'))));
await allowed('Blocked reader still sees Alice’s public post', async () =>
  expect((await getDoc(doc(db, 'posts', alicePublic))).exists(), 'readable'));
await denied('Blocked reader changes his reaction on Alice’s post', () => react(alicePublic, bobUid, bob, 'love'));
await allowed('Blocked reader may remove his old reaction', async () => {
  await react(alicePublic, bobUid, bob, null);
  const data = (await getDoc(doc(db, 'posts', alicePublic))).data();
  return expect(data.reactions.like === 0, 'like back to 0');
});
await denied('Blocked reader reacts to Alice’s post', () => react(alicePublic, bobUid, bob, 'haha'));
await denied('Blocked reader comments on Alice’s post', () => comment(alicePublic, bobUid, bob, 'Hello?'));
await denied('Blocked reader replies to Alice’s comment on Carol’s post', () =>
  comment(carolPublic, bobUid, bob, 'Replying to Alice', aliceOnCarol));
await allowed('Blocked reader still comments on Carol’s post', async () => {
  const id = await comment(carolPublic, bobUid, bob, 'Hi Carol');
  await uncomment(carolPublic, id);
});
await allowed('Blocked reader may delete his own old comment on Alice’s post', () =>
  uncomment(alicePublic, bobComment));
await denied('Blocked reader sends Alice a friend request', () => sendRequest(bobUid, bob, aliceUid, alice));
await denied('Blocked reader reads Alice’s blocked list', () =>
  getDocs(collection(db, 'users', aliceUid, 'blocked')));
await denied('Blocked reader reads the block document about him', () =>
  getDoc(doc(db, 'users', aliceUid, 'blocked', bobUid)));
await denied('Blocked reader deletes Alice’s block', () =>
  deleteDoc(doc(db, 'users', aliceUid, 'blocked', bobUid)));
await denied('Someone writes into Alice’s blocked list', () =>
  setDoc(doc(db, 'users', aliceUid, 'blocked', carolUid), { uid: carolUid, username: carol.username, displayName: carol.displayName, createdAt: serverTimestamp() }));
await denied('Counter forgery: Bob bumps Alice’s like count with no reaction', () =>
  updateDoc(doc(db, 'posts', alicePublic), { 'reactions.like': increment(1) }));

// ------------------------------------------------- the app's block batch

await signIn(alice.username);
await allowed('Alice unblocks Bob', () => deleteDoc(doc(db, 'users', aliceUid, 'blocked', bobUid)));
await denied('Block doc with extra fields', () =>
  setDoc(doc(db, 'users', aliceUid, 'blocked', bobUid), { uid: bobUid, username: bob.username, displayName: bob.displayName, createdAt: serverTimestamp(), note: 'x' }));
await denied('Block doc whose uid does not match its id', () =>
  setDoc(doc(db, 'users', aliceUid, 'blocked', bobUid), { uid: carolUid, username: bob.username, displayName: bob.displayName, createdAt: serverTimestamp() }));
await denied('Blocking yourself', () =>
  setDoc(doc(db, 'users', aliceUid, 'blocked', aliceUid), { uid: aliceUid, username: alice.username, displayName: alice.displayName, createdAt: serverTimestamp() }));

await signIn(bob.username);
await allowed('After unblock Bob can react again', () => react(alicePublic, bobUid, bob, 'wow'));
await allowed('Bob sends Carol a friend request (pending at block time)', () => sendRequest(bobUid, bob, carolUid, carol));

await signIn(carol.username);
await allowed('Carol blocks Bob with the app’s batch (removes his request)', () => block(carolUid, bobUid, bob));
await allowed('The pending request is gone', async () => {
  const result = await getDocs(query(collection(db, 'friendRequests'), where('toUid', '==', carolUid)));
  return expect(result.docs.every((d) => d.data().fromUid !== bobUid), 'no request from Bob');
});
await signIn(alice.username);
await allowed('Alice blocks Bob with the app’s batch (ends the friendship)', () => block(aliceUid, bobUid, bob));
await allowed('Friendship removed on both sides', async () => {
  const mine = await getDoc(doc(db, 'users', aliceUid, 'friends', bobUid));
  const his = await getDoc(doc(db, 'users', bobUid, 'friends', aliceUid));
  return expect(!mine.exists() && !his.exists(), 'both friend docs deleted');
});
await allowed('The blocker herself is not restricted (Alice comments on Carol’s post)', async () => {
  const id = await comment(carolPublic, aliceUid, alice, 'Still here');
  await uncomment(carolPublic, id);
});

await signIn(bob.username);
await denied('Blocked reader can’t re-friend: request to Alice', () => sendRequest(bobUid, bob, aliceUid, alice));
await allowed('Counters still match: Alice’s post', async () => {
  await signIn(alice.username);
  const data = (await getDoc(doc(db, 'posts', alicePublic))).data();
  const reactions = await getDocs(collection(db, 'posts', alicePublic, 'reactions'));
  const comments = await getDocs(collection(db, 'posts', alicePublic, 'comments'));
  const counted = { ...zero };
  for (const d of reactions.docs) counted[d.data().type] += 1;
  const ok = Object.keys(zero).every((k) => counted[k] === data.reactions[k]) && comments.size === data.commentCount;
  return expect(ok, `reactions ${JSON.stringify(data.reactions)}, ${data.commentCount} comments`);
});

// -------------------------------------------------------------- reports

await signIn(alice.username);
await allowed('Report a post', () => setDoc(doc(collection(db, 'reports')), report(aliceUid)));
await allowed('Report a comment', () =>
  setDoc(doc(collection(db, 'reports')), report(aliceUid, { targetType: 'comment', commentId: 'c1', reason: 'harassment', details: 'Rude reply' })));
await allowed('Report a review', () => {
  const { postId, ...rest } = report(aliceUid, { targetType: 'review', bookKey: 'emma|jane-austen', reason: 'spoilers' });
  return setDoc(doc(collection(db, 'reports')), rest);
});
await allowed('Report a profile', () => {
  const { postId, ...rest } = report(aliceUid, { targetType: 'profile', reason: 'other' });
  return setDoc(doc(collection(db, 'reports')), rest);
});
const reportRef = doc(collection(db, 'reports'));
await setDoc(reportRef, report(aliceUid));
await denied('Reporter reads her report', () => getDoc(reportRef));
await denied('Anyone lists reports', () => getDocs(collection(db, 'reports')));
await denied('Reporter edits her report', () => updateDoc(reportRef, { details: 'changed' }));
await denied('Reporter deletes her report', () => deleteDoc(reportRef));
await denied('Report in someone else’s name', () => setDoc(doc(collection(db, 'reports')), report(bobUid)));
await denied('Reporting yourself', () => setDoc(doc(collection(db, 'reports')), report(aliceUid, { targetUid: aliceUid })));
await denied('Report with an unknown reason', () => setDoc(doc(collection(db, 'reports')), report(aliceUid, { reason: 'boring' })));
await denied('Report with an unknown target type', () => setDoc(doc(collection(db, 'reports')), report(aliceUid, { targetType: 'book' })));
await denied('Post report without postId', () => {
  const { postId, ...rest } = report(aliceUid);
  return setDoc(doc(collection(db, 'reports')), rest);
});
await denied('Comment report without commentId', () =>
  setDoc(doc(collection(db, 'reports')), report(aliceUid, { targetType: 'comment' })));
await denied('Details over 500 characters', () =>
  setDoc(doc(collection(db, 'reports')), report(aliceUid, { details: 'x'.repeat(501) })));
await denied('Snapshot over 1000 characters', () =>
  setDoc(doc(collection(db, 'reports')), report(aliceUid, { snapshot: 'x'.repeat(1001) })));
await denied('Report with extra fields', () =>
  setDoc(doc(collection(db, 'reports')), report(aliceUid, { status: 'resolved' })));
await denied('Report with a client-chosen time', () =>
  setDoc(doc(collection(db, 'reports')), report(aliceUid, { createdAt: new Date(2020, 0, 1) })));
await signOut(auth);
await denied('Signed-out report', () => setDoc(doc(collection(db, 'reports')), report('anyone')));

// -------------------------------------------------------------- output

let failures = 0;
for (const [ok, kind, label, detail] of results) {
  if (!ok) failures++;
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${kind}  ${label}${detail ? `  (${detail})` : ''}`);
}
console.log(`\n${results.length - failures}/${results.length} checks passed.`);
process.exit(failures ? 1 : 0);
