#!/usr/bin/env node
// Checks the ACCOUNT DELETION rules (firestore.rules) against the local
// emulator with the client SDK. It builds a small world (three friends and
// a stranger, posts, comments, replies, reactions, reviews, requests and
// library data), tries the forgeries that must be denied, then runs the
// same steps as AccountDeletionService (lib/features/account) as the
// account owner and checks everything is gone and every counter is right.
//
// Starts from an empty emulator; no seeding needed:
//
//   firebase emulators:exec --only auth,firestore --project demo-bookmunity \
//     "node tools/seed/check-account-deletion.mjs --emulator"
//
// Exits non-zero if any check fails.

import { initializeApp } from 'firebase/app';
import {
  connectAuthEmulator,
  createUserWithEmailAndPassword,
  deleteUser,
  getAuth,
  signInWithEmailAndPassword,
  signOut,
} from 'firebase/auth';
import {
  Timestamp,
  collection,
  collectionGroup,
  connectFirestoreEmulator,
  deleteDoc,
  doc,
  getCountFromServer,
  getDoc,
  getDocs,
  getFirestore,
  increment,
  query,
  runTransaction,
  serverTimestamp,
  setDoc,
  where,
  writeBatch,
} from 'firebase/firestore';

import { BOOKS } from './data.mjs';

if (!process.argv.includes('--emulator')) {
  console.error('Only runs against the emulator: node check-account-deletion.mjs --emulator');
  process.exit(1);
}

const app = initializeApp({ apiKey: 'demo', projectId: 'demo-bookmunity' });
const auth = getAuth(app);
const db = getFirestore(app);
connectAuthEmulator(auth, 'http://127.0.0.1:9099', { disableWarnings: true });
connectFirestoreEmulator(db, '127.0.0.1', 8080);

const PASSWORD = 'bookmunity-delete-check';
const results = [];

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

// ------------------------------------------------------------ helpers

const people = {};

async function as(name) {
  await signOut(auth);
  const email = `${people[name].username}@delete-check.bookmunity.app`;
  await signInWithEmailAndPassword(auth, email, PASSWORD);
  return people[name];
}

async function createAccount(name) {
  const username = `del_${name}_${Date.now() % 100000}`;
  const email = `${username}@delete-check.bookmunity.app`;
  await signOut(auth);
  const uid = (await createUserWithEmailAndPassword(auth, email, PASSWORD)).user.uid;
  people[name] = { uid, username, displayName: `Del ${name}` };
  const batch = writeBatch(db);
  batch.set(doc(db, 'usernames', username), { uid });
  batch.set(doc(db, 'profiles', uid), {
    uid, username, usernameLower: username, displayName: `Del ${name}`,
    booksFinished: 0, currentStreak: 0, longestStreak: 0, badgeCount: 0,
    createdAt: serverTimestamp(), updatedAt: serverTimestamp(),
  });
  await batch.commit();
}

const zero = { like: 0, love: 0, haha: 0, wow: 0, sad: 0 };
const book = BOOKS.pride;
const newPost = async (who, suffix, visibility = 'public') => {
  const id = `${who.uid}_${suffix}`;
  await setDoc(doc(db, 'posts', id), {
    authorUid: who.uid, authorUsername: who.username, authorDisplayName: who.displayName,
    type: 'quote', visibility, bookKey: book.key, title: book.title, author: book.author,
    coverUrl: '', rating: 0, text: '', quote: 'A quote', chapter: '', progress: 0,
    badgeId: '', badgeTitle: '', reactions: zero, commentCount: 0, commentOpId: '',
    createdAt: serverTimestamp(), updatedAt: serverTimestamp(),
  });
  return id;
};

// Mirrors CommunityRepository.setReaction.
const react = (postId, who, type) =>
  runTransaction(db, async (transaction) => {
    const ref = doc(db, 'posts', postId, 'reactions', who.uid);
    const current = await transaction.get(ref);
    const before = current.exists() ? current.data().type : null;
    if (before === type) return;
    const changes = {};
    if (before) changes[`reactions.${before}`] = increment(-1);
    if (type) changes[`reactions.${type}`] = increment(1);
    transaction.update(doc(db, 'posts', postId), changes);
    if (type) {
      transaction.set(ref, { uid: who.uid, type, username: who.username, displayName: who.displayName, updatedAt: serverTimestamp() });
    } else {
      transaction.delete(ref);
    }
  });

// Mirrors CommunityRepository.addComment / _deleteOne.
const comment = async (postId, who, text, parentId = '') => {
  const ref = doc(collection(db, 'posts', postId, 'comments'));
  const batch = writeBatch(db);
  batch.set(ref, { authorUid: who.uid, authorUsername: who.username, authorDisplayName: who.displayName, text, parentId, createdAt: serverTimestamp() });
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

async function befriend(from, to) {
  const sender = await as(from);
  const recipient = people[to];
  await setDoc(doc(db, 'friendRequests', `${sender.uid}_${recipient.uid}`), {
    fromUid: sender.uid, toUid: recipient.uid,
    fromUsername: sender.username, fromDisplayName: sender.displayName,
    toUsername: recipient.username, toDisplayName: recipient.displayName,
    createdAt: serverTimestamp(),
  });
  await as(to);
  const batch = writeBatch(db);
  batch.set(doc(db, 'users', recipient.uid, 'friends', sender.uid), {
    uid: sender.uid, username: sender.username, displayName: sender.displayName, since: serverTimestamp(),
  });
  batch.set(doc(db, 'users', sender.uid, 'friends', recipient.uid), {
    uid: recipient.uid, username: recipient.username, displayName: recipient.displayName, since: serverTimestamp(),
  });
  batch.delete(doc(db, 'friendRequests', `${sender.uid}_${recipient.uid}`));
  await batch.commit();
}

async function request(from, to) {
  const sender = await as(from);
  const recipient = people[to];
  await setDoc(doc(db, 'friendRequests', `${sender.uid}_${recipient.uid}`), {
    fromUid: sender.uid, toUid: recipient.uid,
    fromUsername: sender.username, fromDisplayName: sender.displayName,
    toUsername: recipient.username, toDisplayName: recipient.displayName,
    createdAt: serverTimestamp(),
  });
}

const counters = async (postId) => {
  const data = (await getDoc(doc(db, 'posts', postId))).data();
  const reactions = (await getDocs(collection(db, 'posts', postId, 'reactions'))).docs.map((d) => d.data().type);
  const comments = (await getCountFromServer(collection(db, 'posts', postId, 'comments'))).data().count;
  for (const type of Object.keys(zero)) {
    const actual = reactions.filter((t) => t === type).length;
    expect(data.reactions[type] === actual, `${postId}: ${type} ${data.reactions[type]} != ${actual}`);
  }
  expect(data.commentCount === comments, `${postId}: commentCount ${data.commentCount} != ${comments}`);
  return `${comments} comments, ${reactions.length} reactions`;
};

// -------------------------------------------------------------- setup

for (const name of ['me', 'amy', 'bob', 'cat']) await createAccount(name);
const { me, amy, bob, cat } = people;
await befriend('amy', 'me');
await befriend('bob', 'me');
await befriend('amy', 'bob');
await request('me', 'cat');
await request('cat', 'me');

// Amy: a public post and a friends-only post. Bob: a public post he will
// delete without its children (an interrupted clean-up).
await as('amy');
const amyPublic = await newPost(amy, 'public');
const amyFriends = await newPost(amy, 'friends', 'friends');
await as('bob');
const bobGone = await newPost(bob, 'gone');

await as('me');
await setDoc(doc(db, 'avatars', me.uid), { uid: me.uid, photo: 'x', updatedAt: serverTimestamp() });
const myPost = await newPost(me, 'mine');
const myTop = await comment(amyPublic, me, 'My comment');
await comment(amyFriends, me, 'On a friends-only post');
await react(amyPublic, me, 'like');
await react(amyFriends, me, 'love');
await comment(bobGone, me, 'Soon orphaned');
await react(bobGone, me, 'wow');
await setDoc(doc(db, 'books', book.key, 'reviews', me.uid), {
  uid: me.uid, username: me.username, displayName: me.displayName, rating: 4, text: '',
  title: book.title, author: book.author, createdAt: serverTimestamp(), updatedAt: serverTimestamp(),
});
const now = Timestamp.now();
await setDoc(doc(db, 'users', me.uid, 'library', 'pride'), {
  bookKey: book.key, title: book.title, author: book.author, shelf: 'finished', progress: 100,
  addedAt: now, deleted: false, updatedAt: now, syncedAt: serverTimestamp(),
});
await setDoc(doc(db, 'users', me.uid, 'highlights', 'h1'), {
  bookKey: book.key, cfiRange: 'cfi', selectedText: 'text', color: 0,
  createdAt: now, updatedAt: now, deleted: false, syncedAt: serverTimestamp(),
});
await setDoc(doc(db, 'users', me.uid, 'badges', 'first_book'), {
  badgeId: 'first_book', unlockedAt: now, updatedAt: now, syncedAt: serverTimestamp(),
});
await setDoc(doc(db, 'users', me.uid, 'private', 'settings'), {
  values: {}, stamps: {}, updatedAt: now, syncedAt: serverTimestamp(),
});
await setDoc(doc(db, 'users', me.uid, 'activity', 'a1'), {
  type: 'finished', title: book.title, author: book.author, bookKey: book.key,
  badgeId: '', badgeTitle: '', rating: 0, createdAt: serverTimestamp(),
});

await as('amy');
await comment(myPost, amy, 'Nice');
await as('bob');
await react(myPost, bob, 'love');
const bobTop = await comment(amyPublic, bob, 'Bob here');
await comment(amyPublic, bob, 'Reply to me', myTop);
await react(amyPublic, bob, 'like');
await deleteDoc(doc(db, 'posts', bobGone));
await as('me');
await comment(amyPublic, me, 'Reply to Bob', bobTop);
// Amy unfriends me: her friends-only post is now hidden from me, but my
// comment and reaction on it are still there.
await as('amy');
const unfriend = writeBatch(db);
unfriend.delete(doc(db, 'users', amy.uid, 'friends', me.uid));
unfriend.delete(doc(db, 'users', me.uid, 'friends', amy.uid));
await unfriend.commit();

// ------------------------------------------------- what must be denied

await as('cat');
await denied('Stranger lists my comments (collection group)', () =>
  getDocs(query(collectionGroup(db, 'comments'), where('authorUid', '==', me.uid))));
await denied('Stranger lists my reactions (collection group)', () =>
  getDocs(query(collectionGroup(db, 'reactions'), where('uid', '==', me.uid))));
await denied('Stranger lists all comments (collection group)', () =>
  getDocs(collectionGroup(db, 'comments')));
await denied('Stranger deletes my profile', () => deleteDoc(doc(db, 'profiles', me.uid)));
await denied('Stranger deletes my username with my profile', () => {
  const batch = writeBatch(db);
  batch.delete(doc(db, 'usernames', me.username));
  batch.delete(doc(db, 'profiles', me.uid));
  return batch.commit();
});
await denied('Stranger deletes my username', () => deleteDoc(doc(db, 'usernames', me.username)));
await denied('Stranger deletes my side of a friendship', () =>
  deleteDoc(doc(db, 'users', me.uid, 'friends', bob.uid)));
await denied('Stranger deletes Bob\'s friend entry for me', () =>
  deleteDoc(doc(db, 'users', bob.uid, 'friends', me.uid)));
await denied('Stranger removes my reaction with its counter', () => {
  const batch = writeBatch(db);
  batch.delete(doc(db, 'posts', amyPublic, 'reactions', me.uid));
  batch.update(doc(db, 'posts', amyPublic), { 'reactions.like': increment(-1) });
  return batch.commit();
});
await denied('Stranger lowers a counter on a friends-only post', () =>
  runTransaction(db, async (t) => t.update(doc(db, 'posts', amyFriends), { 'reactions.love': increment(-1) })));

await as('me');
await denied('Deleting my username while my profile stays', () =>
  deleteDoc(doc(db, 'usernames', me.username)));
await denied('Deleting my profile while my username stays', () =>
  deleteDoc(doc(db, 'profiles', me.uid)));
await denied('Reading Amy\'s friends-only post after being unfriended', () =>
  getDoc(doc(db, 'posts', amyFriends)));
await denied('Lowering a counter on a hidden post without removing my reaction', () =>
  runTransaction(db, async (t) => t.update(doc(db, 'posts', amyFriends), { 'reactions.love': increment(-1) })));
await denied('Deleting someone else\'s comment on a hidden post', async () => {
  await as('amy');
  const amysOwn = await comment(amyFriends, amy, 'Amy only');
  await as('me');
  return uncomment(amyFriends, amysOwn);
});

// ------------------------------------- the deletion, as the app runs it

await as('me');
await allowed('Delete my posts with their comments and reactions', async () => {
  const mine = await getDocs(query(collection(db, 'posts'), where('authorUid', '==', me.uid)));
  for (const post of mine.docs) {
    const children = [
      ...(await getDocs(collection(db, 'posts', post.id, 'comments'))).docs,
      ...(await getDocs(collection(db, 'posts', post.id, 'reactions'))).docs,
    ];
    await deleteDoc(post.ref);
    const batch = writeBatch(db);
    for (const child of children) batch.delete(child.ref);
    await batch.commit();
  }
  return `${mine.size} post(s)`;
});

const postAccess = async (postRef) => {
  try {
    return (await getDoc(postRef)).exists() ? 'readable' : 'missing';
  } catch (error) {
    if (error.code === 'permission-denied') return 'hidden';
    throw error;
  }
};

await allowed('Find and delete my comments (readable, hidden and orphaned posts)', async () => {
  const found = await getDocs(query(collectionGroup(db, 'comments'), where('authorUid', '==', me.uid)));
  const kinds = [];
  for (const found_ of found.docs) {
    if (!(await getDoc(found_.ref)).exists()) continue;
    const postRef = found_.ref.parent.parent;
    const access = await postAccess(postRef);
    kinds.push(access);
    if (access === 'missing') {
      await deleteDoc(found_.ref);
    } else if (access === 'hidden') {
      await uncomment(postRef.id, found_.id);
    } else {
      if (found_.data().parentId === '') {
        const replies = await getDocs(query(collection(postRef, 'comments'), where('parentId', '==', found_.id)));
        for (const reply of replies.docs) await uncomment(postRef.id, reply.id);
      }
      await uncomment(postRef.id, found_.id);
    }
  }
  return kinds.sort().join(', ');
});

await allowed('Find and remove my reactions (readable, hidden and orphaned posts)', async () => {
  const found = await getDocs(query(collectionGroup(db, 'reactions'), where('uid', '==', me.uid)));
  const kinds = [];
  for (const reaction of found.docs) {
    const postRef = reaction.ref.parent.parent;
    const access = await postAccess(postRef);
    kinds.push(access);
    if (access === 'missing') await deleteDoc(reaction.ref);
    else await react(postRef.id, me, null);
  }
  return kinds.sort().join(', ');
});

await allowed('Delete my reviews (collection group)', async () => {
  const found = await getDocs(query(collectionGroup(db, 'reviews'), where('uid', '==', me.uid)));
  for (const review of found.docs) await deleteDoc(review.ref);
  return `${found.size} review(s)`;
});

await allowed('Delete friend requests in both directions', async () => {
  const sent = await getDocs(query(collection(db, 'friendRequests'), where('fromUid', '==', me.uid)));
  const received = await getDocs(query(collection(db, 'friendRequests'), where('toUid', '==', me.uid)));
  const batch = writeBatch(db);
  for (const d of [...sent.docs, ...received.docs]) batch.delete(d.ref);
  await batch.commit();
  return `${sent.size + received.size} request(s)`;
});

await allowed('Delete both sides of every friendship', async () => {
  const friends = await getDocs(collection(db, 'users', me.uid, 'friends'));
  const batch = writeBatch(db);
  for (const friend of friends.docs) {
    batch.delete(doc(db, 'users', friend.id, 'friends', me.uid));
    batch.delete(friend.ref);
  }
  await batch.commit();
  return `${friends.size} friend(s)`;
});

await allowed('Delete my library, highlights, badges, settings and activity', async () => {
  let total = 0;
  for (const name of ['library', 'readingState', 'highlights', 'bookmarks', 'sessions', 'badges', 'private', 'activity']) {
    const docs = await getDocs(collection(db, 'users', me.uid, name));
    const batch = writeBatch(db);
    for (const d of docs.docs) batch.delete(d.ref);
    await batch.commit();
    total += docs.size;
  }
  return `${total} document(s)`;
});

await allowed('Delete my photo, then username and profile together', async () => {
  await deleteDoc(doc(db, 'avatars', me.uid));
  const batch = writeBatch(db);
  batch.delete(doc(db, 'usernames', me.username));
  batch.delete(doc(db, 'profiles', me.uid));
  await batch.commit();
});

await allowed('No comment or reaction of mine is left anywhere', async () => {
  const comments = await getDocs(query(collectionGroup(db, 'comments'), where('authorUid', '==', me.uid)));
  const reactions = await getDocs(query(collectionGroup(db, 'reactions'), where('uid', '==', me.uid)));
  expect(comments.size + reactions.size === 0, `${comments.size} comment(s), ${reactions.size} reaction(s) left`);
});

await allowed('Delete the Auth user last', () => deleteUser(auth.currentUser));

// ----------------------------------------------------------- results

await as('bob');
await allowed('Nothing of mine is left (checked as Bob)', async () => {
  const left = [
    ...(await getDocs(query(collection(db, 'friendRequests'), where('fromUid', '==', bob.uid)))).docs,
    ...(await getDocs(collection(db, 'users', bob.uid, 'friends'))).docs.filter((d) => d.id === me.uid),
    ...(await getDocs(collection(db, 'users', me.uid, 'friends'))).docs,
    ...(await getDocs(collection(db, 'users', me.uid, 'library'))).docs,
    ...(await getDocs(collection(db, 'users', me.uid, 'badges'))).docs,
    ...(await getDocs(query(collectionGroup(db, 'reviews'), where('uid', '==', me.uid)))).docs,
    ...(await getDocs(collection(db, 'posts', amyPublic, 'comments'))).docs.filter((d) => d.data().authorUid === me.uid),
    ...(await getDocs(collection(db, 'posts', amyPublic, 'reactions'))).docs.filter((d) => d.id === me.uid),
  ];
  for (const path of [`profiles/${me.uid}`, `usernames/${me.username}`, `avatars/${me.uid}`, `posts/${myPost}`]) {
    expect(!(await getDoc(doc(db, path))).exists(), `${path} still exists`);
  }
  expect(left.length === 0, `${left.length} document(s) left: ${left.map((d) => d.ref.path).join(', ')}`);
  return 'profile, username, photo, posts, comments, reactions, reviews, friends, library';
});
await allowed('Bob\'s comment, reaction and friendship with Amy are kept', async () => {
  const comments = (await getDocs(collection(db, 'posts', amyPublic, 'comments'))).docs.map((d) => d.data().text);
  expect(comments.length === 1 && comments[0] === 'Bob here', `comments left: ${comments.join(' | ')}`);
  expect((await getDoc(doc(db, 'users', bob.uid, 'friends', amy.uid))).exists(), 'Bob lost Amy');
  return comments.join(', ');
});
await allowed('Counters on Amy\'s public post match its documents', () => counters(amyPublic));
await as('amy');
await allowed('Counters on Amy\'s friends-only post match its documents', () => counters(amyFriends));
await as('cat');
await allowed('The username is free again', async () => {
  expect(!(await getDoc(doc(db, 'usernames', me.username))).exists(), 'still taken');
});

// ------------------------------------------------------------- report

await signOut(auth);
let failures = 0;
for (const [ok, kind, label, detail] of results) {
  if (!ok) failures++;
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${kind}  ${label}${detail ? `  (${detail})` : ''}`);
}
console.log(`\n${results.length - failures}/${results.length} checks passed.`);
process.exit(failures ? 1 : 0);
