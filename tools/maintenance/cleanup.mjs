#!/usr/bin/env node
// One-off Firestore maintenance for Bookmunity, with the Admin SDK.
//
//   node tools/maintenance/cleanup.mjs <task> [--apply] [--emulator]
//
// Tasks (run in this order): likes, sample-readers, friendships.
// See README.md in this folder for what each one does.
//
// Dry run by default: prints what it would change and writes nothing.
// --apply writes. --emulator talks to the local emulators
// (FIRESTORE_EMULATOR_HOST / FIREBASE_AUTH_EMULATOR_HOST, as set by
// `firebase emulators:exec`) with projectId demo-bookmunity; without it the
// script uses Application Default Credentials against project bookmunity
// and asks you to type the project id before writing anything.
//
// Every task is safe to re-run: it looks at what is there now and only
// changes what still needs changing.

import { createInterface } from 'node:readline/promises';

import { applicationDefault, initializeApp } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
import { FieldPath, getFirestore } from 'firebase-admin/firestore';

const LIVE_PROJECT = 'bookmunity';
const EMULATOR_PROJECT = 'demo-bookmunity';
const SAMPLE_EMAIL_DOMAIN = '@seed.bookmunity.app';
const REACTIONS = ['like', 'love', 'haha', 'wow', 'sad'];
// Collections under users/{uid}/ removed wholesale (mirrors
// AccountDeletionService.personalCollections). `friends` is handled on its
// own because every friendship has a mirror document.
const PERSONAL_COLLECTIONS = [
  'library', 'readingState', 'highlights', 'bookmarks', 'sessions', 'badges',
  'private', 'activity', 'blocked', 'devices',
];
const BATCH_LIMIT = 400;
const PAGE_SIZE = 300;

// ---------------------------------------------------------------- args

const args = process.argv.slice(2);
const task = args.find((arg) => !arg.startsWith('--'));
const APPLY = args.includes('--apply');
const EMULATOR = args.includes('--emulator');
const unknown = args.filter((arg) => arg.startsWith('--') && !['--apply', '--emulator'].includes(arg));

const TASKS = { likes, 'sample-readers': sampleReaders, friendships };

function usage(message) {
  if (message) console.error(message);
  console.error('Usage: node cleanup.mjs <likes|sample-readers|friendships> [--apply] [--emulator]');
  process.exit(2);
}
if (!task || !TASKS[task]) usage(task ? `Unknown task "${task}".` : 'No task given.');
if (unknown.length) usage(`Unknown option ${unknown.join(', ')}.`);

// ---------------------------------------------------------------- setup

const firestoreHost = process.env.FIRESTORE_EMULATOR_HOST;
const authHost = process.env.FIREBASE_AUTH_EMULATOR_HOST;
let projectId;
if (EMULATOR) {
  if (!firestoreHost || !authHost) {
    usage('--emulator needs FIRESTORE_EMULATOR_HOST and FIREBASE_AUTH_EMULATOR_HOST (run it under `firebase emulators:exec --only auth,firestore`).');
  }
  projectId = EMULATOR_PROJECT;
  initializeApp({ projectId });
} else {
  // The Admin SDK silently switches to an emulator when these are set;
  // refuse instead of guessing which database is meant.
  if (firestoreHost || authHost) {
    usage('FIRESTORE_EMULATOR_HOST / FIREBASE_AUTH_EMULATOR_HOST are set. Pass --emulator, or unset them to use the live project.');
  }
  projectId = LIVE_PROJECT;
  initializeApp({ credential: applicationDefault(), projectId });
}
const db = getFirestore();
const auth = getAuth();

const log = (...parts) => console.log(...parts);
const int = (value) => (typeof value === 'number' && Number.isFinite(value) ? Math.trunc(value) : 0);

// ------------------------------------------------- dry-run aware storage
//
// In a dry run every write lands in `overlay` (path -> data, or null for a
// delete) instead of Firestore, and every read sees the overlay. So the
// dry run walks exactly the same code path as --apply and its report
// (including counters touched more than once) matches what --apply does.

const overlay = new Map();

function clone(value) {
  if (Array.isArray(value)) return value.map(clone);
  if (value && Object.getPrototypeOf(value) === Object.prototype) {
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, clone(v)]));
  }
  return value;
}

/** A snapshot-like view: { id, ref, exists, data() }, overlay applied. */
function view(snapshot) {
  const { ref } = snapshot;
  if (overlay.has(ref.path)) {
    const data = overlay.get(ref.path);
    return { id: ref.id, ref, exists: data !== null, data: () => (data === null ? undefined : clone(data)) };
  }
  return { id: ref.id, ref, exists: snapshot.exists, data: () => snapshot.data() };
}

function overlayUpdate(current, ref, changes) {
  const data = clone(current ?? {});
  for (const [key, value] of Object.entries(changes)) {
    const parts = key.split('.');
    let target = data;
    for (const part of parts.slice(0, -1)) {
      if (!target[part] || typeof target[part] !== 'object') target[part] = {};
      target = target[part];
    }
    target[parts.at(-1)] = value;
  }
  overlay.set(ref.path, data);
}

async function getDoc(ref) {
  return view(await ref.get());
}

/** Query results with the overlay applied (dry-run deletes drop out). */
async function getDocs(query) {
  return (await query.get()).docs.map(view).filter((doc) => doc.exists);
}

/** Every document matching [query], paged by document id. */
async function* pages(query, size = PAGE_SIZE) {
  let last = null;
  while (true) {
    let page = query.orderBy(FieldPath.documentId()).limit(size);
    if (last) page = page.startAfter(last);
    const snapshot = await page.get();
    if (snapshot.empty) return;
    const docs = snapshot.docs.map(view).filter((doc) => doc.exists);
    if (docs.length) yield docs;
    if (snapshot.size < size) return;
    last = snapshot.docs.at(-1);
  }
}

async function allDocs(query) {
  const docs = [];
  for await (const page of pages(query)) docs.push(...page);
  return docs;
}

/** Batched writes, at most BATCH_LIMIT per commit. No-op in a dry run. */
class Writer {
  constructor() {
    this.batch = null;
    this.pending = 0;
    this.written = 0;
  }

  async delete(ref) {
    if (!APPLY) return void overlay.set(ref.path, null);
    await this.#add((batch) => batch.delete(ref));
  }

  async update(ref, changes, current) {
    if (!APPLY) return overlayUpdate(current, ref, changes);
    await this.#add((batch) => batch.update(ref, changes));
  }

  async #add(op) {
    this.batch ??= db.batch();
    op(this.batch);
    this.pending++;
    if (this.pending >= BATCH_LIMIT) await this.flush();
  }

  async flush() {
    if (!this.batch) return;
    await this.batch.commit();
    this.written += this.pending;
    this.batch = null;
    this.pending = 0;
  }
}

/**
 * Runs [fn] in a Firestore transaction (--apply) or against the overlay
 * (dry run). [fn] gets { getDoc, getDocs, update, delete }; reads first,
 * then writes, as Firestore requires.
 */
function transaction(fn) {
  if (!APPLY) {
    return fn({
      getDoc,
      getDocs,
      update: (ref, changes, current) => overlayUpdate(current, ref, changes),
      delete: (ref) => overlay.set(ref.path, null),
    });
  }
  return db.runTransaction((t) =>
    fn({
      getDoc: async (ref) => view(await t.get(ref)),
      getDocs: async (query) => (await t.get(query)).docs.map(view),
      update: (ref, changes) => t.update(ref, changes),
      delete: (ref) => t.delete(ref),
    }),
  );
}

/** The five-key reactions map the rules require (hasAll). */
function reactionMap(raw) {
  const source = raw && typeof raw === 'object' ? raw : {};
  return Object.fromEntries(REACTIONS.map((type) => [type, Math.max(0, int(source[type]))]));
}

const postOf = (childRef) => childRef.parent.parent;

// ---------------------------------------------------------------- likes

/**
 * The app replaced the like reaction with love: reaction docs of type like
 * become love, and each post's reactions.like count moves into
 * reactions.love. Counts are computed from the post doc inside a
 * transaction, so a re-run (like == 0) never adds anything twice.
 */
async function likes() {
  let postsScanned = 0;
  let postsChanged = 0;
  let docsChanged = 0;
  let likesMoved = 0;

  for await (const page of pages(db.collection('posts'))) {
    for (const post of page) {
      postsScanned++;
      const likeQuery = post.ref.collection('reactions').where('type', '==', 'like');
      const likeDocs = await getDocs(likeQuery);
      if (int(post.data().reactions?.like) <= 0 && likeDocs.length === 0) continue;

      // Normally one transaction per post. A post with more like reactions
      // than fit in one transaction gets its reaction docs converted in
      // batches first; the counter still moves in a transaction.
      const tooMany = likeDocs.length > BATCH_LIMIT;
      if (tooMany) {
        const writer = new Writer();
        for (const doc of likeDocs) await writer.update(doc.ref, { type: 'love' }, doc.data());
        await writer.flush();
      }

      const result = await transaction(async (t) => {
        const current = await t.getDoc(post.ref);
        if (!current.exists) return null;
        const docs = tooMany ? [] : await t.getDocs(likeQuery);
        const before = reactionMap(current.data().reactions);
        const moved = before.like;
        if (moved > 0) {
          const after = { ...before, love: before.love + moved, like: 0 };
          t.update(post.ref, { reactions: after }, current.data());
        }
        for (const doc of docs) t.update(doc.ref, { type: 'love' }, doc.data());
        return { before, moved, docs: tooMany ? likeDocs.length : docs.length };
      });
      if (!result || (result.moved === 0 && result.docs === 0)) continue;

      postsChanged++;
      docsChanged += result.docs;
      likesMoved += result.moved;
      const parts = [];
      if (result.moved > 0) {
        parts.push(`reactions.like ${result.before.like} -> 0, reactions.love ${result.before.love} -> ${result.before.love + result.moved}`);
      }
      if (result.docs > 0) parts.push(`${result.docs} reaction doc(s) like -> love`);
      log(`  posts/${post.id}: ${parts.join('; ')}`);
    }
  }

  log('');
  log(`Posts scanned: ${postsScanned}`);
  log(`Posts changed: ${postsChanged}`);
  log(`Like counts moved to love: ${likesMoved}`);
  log(`Reaction docs like -> love: ${docsChanged}`);
}

// ---------------------------------------------------------- friendships

/**
 * Every friendship is users/{a}/friends/{b} plus users/{b}/friends/{a}.
 * Deletes friend docs that point at a uid with no profile (a deleted
 * account) and the lonely side of one-sided friendships. A side whose
 * mirror is itself being deleted counts as one-sided, so one run is enough.
 */
async function friendships() {
  const docs = [];
  for await (const page of pages(db.collectionGroup('friends'))) {
    for (const doc of page) {
      const owner = postOf(doc.ref);
      // Only users/{uid}/friends/{friendUid}.
      if (!owner || owner.parent.id !== 'users' || owner.parent.parent) continue;
      docs.push({ owner: owner.id, friend: doc.id, ref: doc.ref });
    }
  }
  const edges = new Set(docs.map(({ owner, friend }) => `${owner}/${friend}`));

  const uids = [...new Set(docs.flatMap(({ owner, friend }) => [owner, friend]))];
  const withProfile = new Set();
  for (let i = 0; i < uids.length; i += 100) {
    const refs = uids.slice(i, i + 100).map((uid) => db.collection('profiles').doc(uid));
    for (const snapshot of await db.getAll(...refs)) {
      if (snapshot.exists) withProfile.add(snapshot.id);
    }
  }

  const dangling = docs.filter(({ friend }) => !withProfile.has(friend));
  const oneSided = docs.filter(
    ({ owner, friend }) =>
      withProfile.has(friend) && (!edges.has(`${friend}/${owner}`) || !withProfile.has(owner)),
  );

  log(`Friend docs scanned: ${docs.length} (${uids.length} readers)`);
  log('');
  log(`One-sided friendships: ${oneSided.length}`);
  for (const { owner, friend } of oneSided) {
    const why = edges.has(`${friend}/${owner}`) ? `the other side points at ${owner}, who has no profile` : 'no mirror doc';
    log(`  ${owner} -> ${friend}  (${why})`);
  }
  log(`Friend docs pointing at a deleted account (no profiles/{uid}): ${dangling.length}`);
  for (const { owner, friend } of dangling) log(`  ${owner} -> ${friend}`);

  const writer = new Writer();
  for (const { ref } of [...oneSided, ...dangling]) await writer.delete(ref);
  await writer.flush();
  log('');
  log(`Friend docs to delete: ${oneSided.length + dangling.length}`);
}

// ------------------------------------------------------- sample readers

/**
 * Removes the sample readers made by tools/seed/seed.mjs (Auth users with
 * an @seed.bookmunity.app email) and everything they own or left on other
 * people's posts, mirroring AccountDeletionService in
 * lib/features/account/data/account_deletion_service.dart.
 */
async function sampleReaders() {
  const readers = [];
  let pageToken;
  do {
    const result = await auth.listUsers(1000, pageToken);
    for (const user of result.users) {
      if (user.email?.toLowerCase().endsWith(SAMPLE_EMAIL_DOMAIN)) readers.push(user);
    }
    pageToken = result.pageToken;
  } while (pageToken);
  readers.sort((a, b) => a.email.localeCompare(b.email));

  log(`Sample readers (Auth users *${SAMPLE_EMAIL_DOMAIN}): ${readers.length}`);
  const totals = {};
  const counterChanges = [];
  for (const user of readers) {
    const counts = await removeReader(user, counterChanges);
    for (const [key, value] of Object.entries(counts)) totals[key] = (totals[key] ?? 0) + value;
  }

  log('');
  log(`Counter changes on remaining posts: ${counterChanges.length}`);
  for (const line of counterChanges) log(`  ${line}`);
  log('');
  log('Totals:');
  for (const [key, value] of Object.entries(totals)) log(`  ${key}: ${value}`);
}

async function removeReader(user, counterChanges) {
  const { uid } = user;
  const profile = await getDoc(db.collection('profiles').doc(uid));
  const username = profile.exists ? profile.data().username : '(no profile)';
  log('');
  log(`@${username}  ${user.email}  uid ${uid}`);

  const counts = {
    'posts': 0,
    'comments on their posts': 0,
    'reactions on their posts': 0,
    'their comments on other posts': 0,
    'replies to their comments': 0,
    'their reactions on other posts': 0,
    'reviews': 0,
    'friend requests': 0,
    'friend docs (both sides)': 0,
    'personal docs': 0,
    'usernames': 0,
    'profiles': 0,
    'avatars': 0,
    'user docs': 0,
    'auth users': 0,
  };
  const writer = new Writer();

  // 1. Their posts, each with its comments and reactions. Children first:
  //    if this stops halfway the post is still there for a re-run to find.
  for (const post of await allDocs(db.collection('posts').where('authorUid', '==', uid))) {
    const comments = await allDocs(post.ref.collection('comments'));
    const reactions = await allDocs(post.ref.collection('reactions'));
    for (const doc of [...comments, ...reactions]) await writer.delete(doc.ref);
    await writer.flush();
    await writer.delete(post.ref);
    await writer.flush();
    counts['posts']++;
    counts['comments on their posts'] += comments.length;
    counts['reactions on their posts'] += reactions.length;
  }
  log(`  posts: ${counts['posts']} (with ${counts['comments on their posts']} comments, ${counts['reactions on their posts']} reactions)`);

  // 2. Their comments on other people's posts. A top-level comment takes
  //    its replies (by anyone) with it, as when deleted in the app. One
  //    transaction per comment: commentCount drops by what was really
  //    deleted, never below 0.
  for (const found of await allDocs(db.collectionGroup('comments').where('authorUid', '==', uid))) {
    const postRef = postOf(found.ref);
    const result = await transaction(async (t) => {
      const comment = await t.getDoc(found.ref);
      if (!comment.exists) return null; // a reply already removed with its parent
      const post = await t.getDoc(postRef);
      const { parentId } = comment.data();
      const isReply = typeof parentId === 'string' && parentId !== '';
      const replies = isReply
        ? []
        : (await t.getDocs(postRef.collection('comments').where('parentId', '==', comment.id))).filter(
            (doc) => doc.exists && doc.ref.path !== comment.ref.path,
          );
      let change = null;
      if (post.exists) {
        const before = int(post.data().commentCount);
        const after = Math.max(0, before - 1 - replies.length);
        t.update(postRef, { commentCount: after, commentOpId: comment.id }, post.data());
        change = `posts/${postRef.id}: commentCount ${before} -> ${after}${before - after < 1 + replies.length ? ' (counter was already too low; stopped at 0)' : ''}`;
      }
      for (const reply of replies) t.delete(reply.ref);
      t.delete(comment.ref);
      return { replies: replies.length, change, orphan: !post.exists };
    });
    if (!result) continue;
    counts['their comments on other posts']++;
    counts['replies to their comments'] += result.replies;
    if (result.change) counterChanges.push(result.change);
  }
  log(`  comments on other posts: ${counts['their comments on other posts']} (+${counts['replies to their comments']} replies to them)`);

  // 3. Their reactions on other people's posts (docs keyed by their uid),
  //    each removed with its counter, never below 0.
  for (const found of await allDocs(db.collectionGroup('reactions').where('uid', '==', uid))) {
    const postRef = postOf(found.ref);
    const result = await transaction(async (t) => {
      const reaction = await t.getDoc(found.ref);
      if (!reaction.exists) return null;
      const post = await t.getDoc(postRef);
      const type = reaction.data().type;
      let change = null;
      if (post.exists && REACTIONS.includes(type)) {
        const before = reactionMap(post.data().reactions);
        const after = { ...before, [type]: Math.max(0, before[type] - 1) };
        t.update(postRef, { reactions: after }, post.data());
        change = `posts/${postRef.id}: reactions.${type} ${before[type]} -> ${after[type]}${before[type] === 0 ? ' (counter was already 0; left at 0)' : ''}`;
      }
      t.delete(reaction.ref);
      return { change };
    });
    if (!result) continue;
    counts['their reactions on other posts']++;
    if (result.change) counterChanges.push(result.change);
  }
  log(`  reactions on other posts: ${counts['their reactions on other posts']}`);

  // 4. Reviews and ratings.
  for (const doc of await allDocs(db.collectionGroup('reviews').where('uid', '==', uid))) {
    await writer.delete(doc.ref);
    counts['reviews']++;
  }
  log(`  reviews: ${counts['reviews']}`);

  // 5. Friend requests both ways, then both sides of each friendship.
  const requests = db.collection('friendRequests');
  const requestDocs = new Map();
  for (const field of ['fromUid', 'toUid']) {
    for (const doc of await allDocs(requests.where(field, '==', uid))) requestDocs.set(doc.ref.path, doc);
  }
  for (const doc of requestDocs.values()) await writer.delete(doc.ref);
  counts['friend requests'] = requestDocs.size;

  const friendDocs = await allDocs(db.collection('users').doc(uid).collection('friends'));
  for (const doc of friendDocs) {
    const mirror = await getDoc(db.collection('users').doc(doc.id).collection('friends').doc(uid));
    if (mirror.exists) {
      await writer.delete(mirror.ref);
      counts['friend docs (both sides)']++;
    }
    await writer.delete(doc.ref);
    counts['friend docs (both sides)']++;
  }
  await writer.flush();
  log(`  friend requests: ${counts['friend requests']}; friendships: ${friendDocs.length} (${counts['friend docs (both sides)']} docs)`);

  // 6. Everything else under users/{uid}: the known collections plus any
  //    other subcollection found there.
  const userRef = db.collection('users').doc(uid);
  const existing = (await userRef.listCollections()).map((ref) => ref.id);
  const names = [...new Set([...PERSONAL_COLLECTIONS, ...existing])].filter((name) => name !== 'friends');
  const perCollection = [];
  for (const name of names) {
    const docs = await allDocs(userRef.collection(name));
    for (const doc of docs) await writer.delete(doc.ref);
    if (docs.length) perCollection.push(`${name} ${docs.length}`);
    counts['personal docs'] += docs.length;
  }
  await writer.flush();
  log(`  personal docs: ${counts['personal docs']}${perCollection.length ? ` (${perCollection.join(', ')})` : ''}`);

  // 7. Avatar, usernames + profile (together, as the app does), user doc.
  const avatar = await getDoc(db.collection('avatars').doc(uid));
  if (avatar.exists) {
    await writer.delete(avatar.ref);
    counts['avatars']++;
  }
  const usernames = new Map();
  for (const doc of await allDocs(db.collection('usernames').where('uid', '==', uid))) usernames.set(doc.id, doc);
  const lower = profile.exists ? profile.data().usernameLower : null;
  if (typeof lower === 'string' && lower && !usernames.has(lower)) {
    // Only free the name if it is really this reader's.
    const claim = await getDoc(db.collection('usernames').doc(lower));
    if (claim.exists && claim.data().uid === uid) usernames.set(lower, claim);
  }
  for (const doc of usernames.values()) await writer.delete(doc.ref);
  counts['usernames'] = usernames.size;
  if (profile.exists) {
    await writer.delete(profile.ref);
    counts['profiles']++;
  }
  const userDoc = await getDoc(userRef);
  if (userDoc.exists) {
    await writer.delete(userRef);
    counts['user docs']++;
  }
  await writer.flush();
  log(`  usernames: ${[...usernames.keys()].join(', ') || 'none'}; profile: ${profile.exists ? 'yes' : 'no'}; avatar: ${avatar.exists ? 'yes' : 'no'}; users/${uid}: ${userDoc.exists ? 'yes' : 'no'}`);

  // 8. Last, the Auth user, so a failed run is found again by a re-run.
  if (APPLY) await auth.deleteUser(uid);
  counts['auth users']++;
  log('  auth user: delete');
  return counts;
}

// ------------------------------------------------------------------ run

async function confirmLiveWrite() {
  const rl = createInterface({ input: process.stdin, output: process.stdout });
  const answer = await rl.question(`\nThis will WRITE to the live project "${projectId}". Type the project id to continue: `);
  rl.close();
  if (answer.trim() !== projectId) {
    console.error('Project id did not match. Nothing was written.');
    process.exit(1);
  }
}

async function main() {
  log(`Task: ${task}`);
  log(`Project: ${projectId} ${EMULATOR ? `(emulator, firestore ${firestoreHost}, auth ${authHost})` : '(LIVE, Application Default Credentials)'}`);
  log(APPLY ? 'Mode: APPLY (writes)' : 'Mode: DRY RUN (nothing is written; add --apply to write)');
  if (APPLY && !EMULATOR) await confirmLiveWrite();
  log('');
  await TASKS[task]();
  log('');
  log(APPLY ? 'Done. Changes written.' : 'Dry run finished. Nothing was written.');
}

main()
  .then(() => process.exit(0))
  .catch((error) => {
    console.error(`\nFailed: ${error.code ?? ''} ${error.message}`);
    if (!EMULATOR && /credential|authenticat|permission/i.test(error.message)) {
      console.error('Check GOOGLE_APPLICATION_CREDENTIALS (service-account key) or `gcloud auth application-default login`. See README.md.');
    }
    process.exit(1);
  });
