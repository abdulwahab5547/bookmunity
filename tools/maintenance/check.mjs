#!/usr/bin/env node
// Checks cleanup.mjs against the local emulators. Seeds a small world with
// the Admin SDK (two real readers plus a profile-only third, three sample
// readers, posts, like and mixed reactions, comments and replies,
// friendships, requests, reviews and personal docs), then runs each task
// as a child process: dry run (nothing may change), --apply (end state is
// checked), and --apply again (nothing may change).
//
// From the repo root:
//
//   PATH="/opt/homebrew/opt/openjdk@21/bin:$PATH" firebase emulators:exec \
//     --only auth,firestore --project demo-bookmunity \
//     "node tools/maintenance/check.mjs"
//
// Exits non-zero if any check fails.

import { spawnSync } from 'node:child_process';
import { mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { initializeApp } from 'firebase-admin/app';
import { getAuth } from 'firebase-admin/auth';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';

if (!process.env.FIRESTORE_EMULATOR_HOST || !process.env.FIREBASE_AUTH_EMULATOR_HOST) {
  console.error('Run under `firebase emulators:exec --only auth,firestore --project demo-bookmunity`.');
  process.exit(1);
}

const here = dirname(fileURLToPath(import.meta.url));
const CLEANUP = join(here, 'cleanup.mjs');
const PROJECT = 'demo-bookmunity';
initializeApp({ projectId: PROJECT });
const db = getFirestore();
const auth = getAuth();

// --------------------------------------------------------------- checks

let failures = 0;
let passes = 0;
function check(condition, label, detail = '') {
  if (condition) {
    passes++;
    console.log(`  ok    ${label}`);
  } else {
    failures++;
    console.log(`  FAIL  ${label}${detail ? `\n        ${detail}` : ''}`);
  }
}
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

// ------------------------------------------------------------ the world

const T = (day) => Timestamp.fromMillis(Date.UTC(2026, 10, day));
const R1 = 'real_r1';
const R2 = 'real_r2';
const R3 = 'real_r3'; // profile only (no auth, no content): target of a one-sided friendship
const S1 = 'seed_s1';
const S2 = 'seed_s2';
const S3 = 'seed_s3';
const GHOST = 'ghost_g'; // deleted account: friend docs but no profile

const PEOPLE = {
  [R1]: { username: 'Reader_One', name: 'Reader One', email: 'reader.one@example.com' },
  [R2]: { username: 'reader_two', name: 'Reader Two', email: 'reader.two@example.com' },
  [R3]: { username: 'reader_three', name: 'Reader Three' },
  [S1]: { username: 'sample_one', name: 'Sample One', email: 'sample_one@seed.bookmunity.app' },
  [S2]: { username: 'sample_two', name: 'Sample Two', email: 'sample_two@seed.bookmunity.app' },
  [S3]: { username: 'sample_three', name: 'Sample Three', email: 'Sample_Three@SEED.bookmunity.app' },
};

const P = {
  r1a: `${R1}_review_pride`,
  r1b: `${R1}_quote_alice`,
  r2a: `${R2}_finished_dracula`,
  r2b: `${R2}_started_emma`,
  s1a: `${S1}_review_frankenstein`,
  s2a: `${S2}_finished_gatsby`,
};
const zero = { like: 0, love: 0, haha: 0, wow: 0, sad: 0 };

async function seed() {
  const writes = [];
  const set = (path, data) => writes.push([path, data]);

  for (const [uid, person] of Object.entries(PEOPLE)) {
    if (person.email) await auth.createUser({ uid, email: person.email, password: 'check-password' });
    const lower = person.username.toLowerCase();
    set(`usernames/${lower}`, { uid });
    set(`profiles/${uid}`, {
      uid, username: person.username, usernameLower: lower, displayName: person.name, bio: '',
      hasPhoto: false, booksFinished: 1, currentStreak: 0, longestStreak: 2, badgeCount: 1,
      createdAt: T(1), updatedAt: T(1),
    });
  }
  // A second username claim found only through `usernames where uid ==`.
  set('usernames/sample_one_old', { uid: S1 });

  const post = (id, author, { visibility = 'public', reactions = {}, commentCount = 0 } = {}) =>
    set(`posts/${id}`, {
      authorUid: author, authorUsername: PEOPLE[author].username, authorDisplayName: PEOPLE[author].name,
      type: 'review', visibility, bookKey: 'pride-and-prejudice-jane-austen', title: 'Pride and Prejudice',
      author: 'Jane Austen', coverUrl: '', rating: 4, text: `A post by ${author}`, quote: '', chapter: '',
      progress: 0, badgeId: '', badgeTitle: '', reactions: { ...zero, ...reactions }, commentCount,
      commentOpId: '', createdAt: T(2), updatedAt: T(2),
    });
  const react = (postId, uid, type) =>
    set(`posts/${postId}/reactions/${uid}`, {
      uid, type, username: PEOPLE[uid].username, displayName: PEOPLE[uid].name, updatedAt: T(3),
    });
  const comment = (postId, id, uid, parentId = '') =>
    set(`posts/${postId}/comments/${id}`, {
      authorUid: uid, authorUsername: PEOPLE[uid].username, authorDisplayName: PEOPLE[uid].name,
      text: `comment ${id}`, parentId, createdAt: T(4),
    });

  // Real post, public: like + mixed reactions, threads across both kinds.
  post(P.r1a, R1, { reactions: { like: 2, love: 1, haha: 1 }, commentCount: 5 });
  react(P.r1a, R2, 'like');
  react(P.r1a, S1, 'like');
  react(P.r1a, S2, 'love');
  react(P.r1a, S3, 'haha');
  comment(P.r1a, 'c1', S1);
  comment(P.r1a, 'c1r1', R2, 'c1'); // real reply to a sample comment: goes with it
  comment(P.r1a, 'c2', R2);
  comment(P.r1a, 'c2r1', S2, 'c2');
  comment(P.r1a, 'c2r2', S3, 'c2');

  // Real post, friends-only, only real activity: must stay as it is.
  post(P.r1b, R1, { visibility: 'friends', reactions: { wow: 1 }, commentCount: 1 });
  react(P.r1b, R2, 'wow');
  comment(P.r1b, 'c10', R2);

  post(P.r2a, R2, { reactions: { like: 2, sad: 1 }, commentCount: 4 });
  react(P.r2a, R1, 'like');
  react(P.r2a, S2, 'sad');
  react(P.r2a, S1, 'like');
  comment(P.r2a, 'c3', R1);
  comment(P.r2a, 'c3r1', S1, 'c3');
  comment(P.r2a, 'c4', S3);
  comment(P.r2a, 'c4r1', R1, 'c4');

  // Counters already drifted low: removing S3's wow and comment must stop at 0.
  post(P.r2b, R2, { reactions: { love: 1 }, commentCount: 0 });
  react(P.r2b, R1, 'love');
  react(P.r2b, S3, 'wow');
  comment(P.r2b, 'c5', S3);

  // Sample readers' own posts, with real and sample activity.
  post(P.s1a, S1, { reactions: { like: 2, love: 1 }, commentCount: 3 });
  react(P.s1a, R1, 'like');
  react(P.s1a, R2, 'love');
  react(P.s1a, S2, 'like');
  comment(P.s1a, 'c6', R1);
  comment(P.s1a, 'c6r1', R2, 'c6');
  comment(P.s1a, 'c7', S2);
  post(P.s2a, S2, { visibility: 'friends', reactions: { like: 1 }, commentCount: 1 });
  react(P.s2a, R2, 'like');
  comment(P.s2a, 'c8', R1);

  // Leftovers under posts that no longer exist.
  set(`posts/${S3}_gone/reactions/${S3}`, { uid: S3, type: 'like', username: 'sample_three', displayName: 'x', updatedAt: T(3) });
  set(`posts/${R1}_gone/comments/c9`, { authorUid: S3, authorUsername: 'sample_three', authorDisplayName: 'x', text: 'x', parentId: '', createdAt: T(4) });

  // Friendships.
  const friend = (owner, other) =>
    set(`users/${owner}/friends/${other}`, {
      uid: other, username: PEOPLE[other]?.username ?? 'gone', displayName: PEOPLE[other]?.name ?? 'Gone', since: T(5),
    });
  const both = (a, b) => { friend(a, b); friend(b, a); };
  both(R1, R2);
  both(R1, S1);
  both(R2, S2);
  both(S1, S2);
  both(S2, S3);
  friend(S3, R2); // one-sided, sample side
  friend(R1, R3); // one-sided between real readers
  both(R2, GHOST); // friend of a deleted account

  // Requests.
  const request = (from, to) =>
    set(`friendRequests/${from}_${to}`, {
      fromUid: from, toUid: to, fromUsername: PEOPLE[from].username, fromDisplayName: PEOPLE[from].name,
      toUsername: PEOPLE[to].username, toDisplayName: PEOPLE[to].name, createdAt: T(6),
    });
  request(S3, R1);
  request(R2, S1);
  request(R2, R3);

  // Reviews.
  const review = (book, uid, rating) =>
    set(`books/${book}/reviews/${uid}`, {
      uid, username: PEOPLE[uid].username, displayName: PEOPLE[uid].name, rating, text: 'ok',
      title: book, author: 'someone', createdAt: T(7), updatedAt: T(7),
    });
  review('pride-and-prejudice-jane-austen', S1, 5);
  review('pride-and-prejudice-jane-austen', R1, 4);
  review('dracula-bram-stoker', S3, 3);

  // Personal docs.
  const personal = { bookKey: 'k', updatedAt: T(8), syncedAt: T(8) };
  set(`users/${S1}`, { createdAt: T(1) });
  set(`users/${S1}/library/b1`, personal);
  set(`users/${S1}/private/settings`, { values: {}, stamps: {}, updatedAt: T(8), syncedAt: T(8) });
  set(`users/${S1}/devices/d1`, { token: 't', platform: 'ios', updatedAt: T(8) });
  set(`users/${S1}/highlights/h1`, personal);
  set(`users/${S1}/blocked/${R2}`, { since: T(8) });
  set(`users/${S2}/activity/a1`, { type: 'started', createdAt: T(8) });
  set(`users/${S2}/sessions/s1`, personal);
  set(`users/${S3}/badges/first_chapter`, { badgeId: 'first_chapter', unlockedAt: T(8), updatedAt: T(8), syncedAt: T(8) });
  set(`users/${S3}/bookmarks/bm1`, personal);
  set(`users/${S3}/readingState/rs1`, personal);
  set(`users/${S3}/extras/x1`, { note: 'a collection the script does not know by name' });
  set(`users/${R1}`, { createdAt: T(1) });
  set(`users/${R1}/library/b1`, personal);
  set(`users/${R1}/private/settings`, { values: {}, stamps: {}, updatedAt: T(8), syncedAt: T(8) });
  set(`users/${R2}/devices/d1`, { token: 't2', platform: 'android', updatedAt: T(8) });
  set(`avatars/${S1}`, { uid: S1, photo: 'x', updatedAt: T(8) });
  set(`avatars/${R1}`, { uid: R1, photo: 'y', updatedAt: T(8) });

  for (let i = 0; i < writes.length; i += 400) {
    const batch = db.batch();
    for (const [path, data] of writes.slice(i, i + 400)) batch.set(db.doc(path), data);
    await batch.commit();
  }
  return writes.length;
}

// ---------------------------------------------------------- inspection

function plain(value) {
  if (value instanceof Timestamp) return `ts:${value.toMillis()}`;
  if (Array.isArray(value)) return value.map(plain);
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.keys(value).sort().map((key) => [key, plain(value[key])]));
  }
  return value;
}

/** Every document in the database (path -> data), plus Auth users. */
async function dump() {
  const docs = {};
  async function walk(collections) {
    for (const collection of collections) {
      for (const ref of await collection.listDocuments()) {
        const snapshot = await ref.get();
        if (snapshot.exists) docs[ref.path] = plain(snapshot.data());
        await walk(await ref.listCollections());
      }
    }
  }
  await walk(await db.listCollections());
  const users = (await auth.listUsers(1000)).users.map((user) => `${user.uid} ${user.email}`).sort();
  return { docs, users };
}

function diff(before, after) {
  const changes = [];
  for (const path of new Set([...Object.keys(before.docs), ...Object.keys(after.docs)])) {
    if (!(path in after.docs)) changes.push(`- ${path}`);
    else if (!(path in before.docs)) changes.push(`+ ${path}`);
    else if (!same(before.docs[path], after.docs[path])) changes.push(`~ ${path}`);
  }
  if (!same(before.users, after.users)) changes.push(`auth users ${before.users.length} -> ${after.users.length}`);
  return changes.sort();
}

function run(task, flags = [], { env = process.env, input } = {}) {
  const result = spawnSync(process.execPath, [CLEANUP, task, ...flags], { env, encoding: 'utf8', input });
  return { code: result.status, out: result.stdout, err: result.stderr };
}

/** The report part of the output (no mode header / footer lines). */
const body = (out) =>
  out
    .split('\n')
    .filter((line) => !/^(Mode:|Done\.|Dry run finished)/.test(line))
    .join('\n');

const sumReactions = (docs, postId) =>
  Object.entries(docs).filter(([path]) => path.startsWith(`posts/${postId}/reactions/`)).length;

/** Dry run, apply, re-apply one task; returns the apply output. */
async function stage(task, { expectRerun }) {
  console.log(`\n=== ${task} ===`);
  const before = await dump();

  const dry = run(task, ['--emulator']);
  check(dry.code === 0, `${task}: dry run exits 0`, dry.err);
  check(/DRY RUN/.test(dry.out), `${task}: dry run says DRY RUN`);
  const afterDry = await dump();
  const dryChanges = diff(before, afterDry);
  check(dryChanges.length === 0, `${task}: dry run changed nothing`, dryChanges.join(', '));
  console.log(indent(dry.out));

  const applied = run(task, ['--emulator', '--apply']);
  check(applied.code === 0, `${task}: --apply exits 0`, applied.err);
  check(body(applied.out) === body(dry.out), `${task}: dry-run report matches what --apply did`,
    `dry:\n${body(dry.out)}\napply:\n${body(applied.out)}`);
  const afterApply = await dump();

  const again = run(task, ['--emulator', '--apply']);
  check(again.code === 0, `${task}: re-run exits 0`, again.err);
  check(expectRerun.test(again.out), `${task}: re-run reports nothing to do`, again.out);
  const rerunChanges = diff(afterApply, await dump());
  check(rerunChanges.length === 0, `${task}: re-run changed nothing`, rerunChanges.join(', '));
  return { before, after: afterApply, out: applied.out };
}

const indent = (text) => text.trimEnd().split('\n').map((line) => `      | ${line}`).join('\n');

// --------------------------------------------------------------- main

async function main() {
  console.log(`Seeding ${PROJECT} on ${process.env.FIRESTORE_EMULATOR_HOST}…`);
  const written = await seed();
  const initial = await dump();
  console.log(`  ${written} docs, ${initial.users.length} auth users`);

  // ---- safety: no --emulator while emulator variables are set
  console.log('\n=== safety ===');
  const refused = run('likes', ['--apply']);
  check(refused.code === 2 && /--emulator/.test(refused.err), 'refuses to run without --emulator while emulator env vars are set', refused.err);
  const badTask = run('nope', ['--emulator']);
  check(badTask.code === 2, 'rejects an unknown task');
  // Live mode with a wrong confirmation must stop before any read or
  // write. The env has no emulator vars and no usable credentials, so
  // nothing could reach the live project even if it tried.
  const liveEnv = { ...process.env };
  delete liveEnv.FIRESTORE_EMULATOR_HOST;
  delete liveEnv.FIREBASE_AUTH_EMULATOR_HOST;
  liveEnv.GOOGLE_APPLICATION_CREDENTIALS = join(tmpdir(), 'no-such-key.json');
  liveEnv.CLOUDSDK_CONFIG = mkdtempSync(join(tmpdir(), 'no-gcloud-'));
  const wrong = run('likes', ['--apply'], { env: liveEnv, input: 'demo-bookmunity\n' });
  check(wrong.code === 1 && /did not match/.test(wrong.err) && /Type the project id/.test(wrong.out),
    'live --apply asks for the project id and aborts on a mismatch', `${wrong.out}\n${wrong.err}`);
  check(diff(initial, await dump()).length === 0, 'safety runs changed nothing');

  // ---- likes
  const likes = await stage('likes', { expectRerun: /Posts changed: 0/ });
  {
    const { docs } = likes.after;
    const reactions = (id) => docs[`posts/${id}`].reactions;
    check(same(reactions(P.r1a), { haha: 1, like: 0, love: 3, sad: 0, wow: 0 }), 'likes: real post r1a like 2 + love 1 -> love 3', JSON.stringify(reactions(P.r1a)));
    check(same(reactions(P.r2a), { haha: 0, like: 0, love: 2, sad: 1, wow: 0 }), 'likes: real post r2a like 2 -> love 2', JSON.stringify(reactions(P.r2a)));
    check(same(reactions(P.s1a), { haha: 0, like: 0, love: 3, sad: 0, wow: 0 }), 'likes: sample post s1a -> love 3');
    check(same(reactions(P.s2a), { haha: 0, like: 0, love: 1, sad: 0, wow: 0 }), 'likes: sample post s2a -> love 1');
    check(same(reactions(P.r1b), likes.before.docs[`posts/${P.r1b}`].reactions), 'likes: post without likes untouched');
    const liveLikes = Object.entries(docs).filter(
      ([path, data]) => /^posts\/[^/]+\/reactions\//.test(path) && data.type === 'like' && docs[path.split('/').slice(0, 2).join('/')],
    );
    check(liveLikes.length === 0, 'likes: no like reaction docs left on existing posts', liveLikes.map(([p]) => p).join(', '));
    for (const id of [P.r1a, P.r2a, P.s1a, P.s2a]) {
      const total = Object.values(reactions(id)).reduce((a, b) => a + b, 0);
      check(total === sumReactions(docs, id), `likes: ${id} counter total matches its reaction docs`);
    }
    const changed = diff(likes.before, likes.after);
    const expected = [
      P.r1a, P.r2a, P.s1a, P.s2a,
      `${P.r1a}/reactions/${R2}`, `${P.r1a}/reactions/${S1}`, `${P.r2a}/reactions/${R1}`, `${P.r2a}/reactions/${S1}`,
      `${P.s1a}/reactions/${R1}`, `${P.s1a}/reactions/${S2}`, `${P.s2a}/reactions/${R2}`,
    ].map((p) => `~ posts/${p}`).sort();
    check(same(changed, expected), 'likes: exactly the expected docs changed', changed.join(', '));
    const r2reaction = likes.after.docs[`posts/${P.r1a}/reactions/${R2}`];
    const r2before = likes.before.docs[`posts/${P.r1a}/reactions/${R2}`];
    check(same({ ...r2reaction, type: 'like' }, r2before) && r2reaction.type === 'love', 'likes: reaction doc only changes type');
  }

  // ---- sample-readers
  const samples = await stage('sample-readers', { expectRerun: /Sample readers \(Auth users [^)]*\): 0/ });
  {
    const { docs, users } = samples.after;
    const sampleIds = [S1, S2, S3];
    check(users.length === 2 && users.every((u) => u.startsWith('real_')), 'samples: only the real auth users remain', users.join(', '));
    const leftovers = Object.entries(docs).filter(
      ([path, data]) => sampleIds.some((id) => path.includes(id) || JSON.stringify(data).includes(id)) || path.startsWith('usernames/sample_'),
    );
    check(leftovers.length === 0, 'samples: nothing left that belongs to or points at a sample reader', leftovers.map(([p]) => p).join(', '));

    const post = (id) => docs[`posts/${id}`];
    check(same(post(P.r1a).reactions, { haha: 0, like: 0, love: 1, sad: 0, wow: 0 }), 'samples: r1a reactions = R2 love only', JSON.stringify(post(P.r1a).reactions));
    check(post(P.r1a).commentCount === 1, 'samples: r1a commentCount 5 -> 1 (c1 + real reply, two sample replies)', String(post(P.r1a).commentCount));
    check(same(post(P.r2a).reactions, { haha: 0, like: 0, love: 1, sad: 0, wow: 0 }), 'samples: r2a reactions = R1 love only', JSON.stringify(post(P.r2a).reactions));
    check(post(P.r2a).commentCount === 1, 'samples: r2a commentCount 4 -> 1', String(post(P.r2a).commentCount));
    check(same(post(P.r2b).reactions, { haha: 0, like: 0, love: 1, sad: 0, wow: 0 }), 'samples: r2b drifted wow stays at 0, never -1', JSON.stringify(post(P.r2b).reactions));
    check(post(P.r2b).commentCount === 0, 'samples: r2b drifted commentCount stays at 0, never -1');
    for (const id of [P.r1a, P.r1b, P.r2a, P.r2b]) {
      const comments = Object.keys(docs).filter((p) => p.startsWith(`posts/${id}/comments/`)).length;
      if (id !== P.r2b) check(post(id).commentCount === comments, `samples: ${id} commentCount matches its ${comments} comment docs`);
      const total = Object.values(post(id).reactions).reduce((a, b) => a + b, 0);
      if (id !== P.r2b) check(total === sumReactions(docs, id), `samples: ${id} reaction total matches its reaction docs`);
    }
    check(!post(P.s1a) && !post(P.s2a), 'samples: sample posts deleted');
    check(!Object.keys(docs).some((p) => p.startsWith(`posts/${P.s1a}/`) || p.startsWith(`posts/${P.s2a}/`)), 'samples: their comments/reactions subcollections deleted');
    check(!docs[`posts/${R1}_gone/comments/c9`], 'samples: their comment under a deleted post removed');
    check(!docs[`users/${R1}/friends/${S1}`] && !docs[`users/${R2}/friends/${S2}`], 'samples: real readers\' side of each friendship removed');

    // Real data untouched apart from the expected counter edits.
    const expectedGone = [
      `posts/${P.r1a}/comments/c1r1`, `posts/${P.r1a}/comments/c2r1`, `posts/${P.r1a}/comments/c2r2`,
      `posts/${P.r2a}/comments/c3r1`, `posts/${P.r2a}/comments/c4r1`, `posts/${P.r2a}/comments/c4`,
      `posts/${P.r1a}/comments/c1`, `posts/${P.r2b}/comments/c5`, `posts/${R1}_gone/comments/c9`,
    ];
    const changed = diff(samples.before, samples.after);
    const realChanges = changed.filter((line) => !/seed_s|usernames\/sample_|auth users/.test(line));
    const expectedChanges = [
      ...expectedGone.map((p) => `- ${p}`),
      `~ posts/${P.r1a}`, `~ posts/${P.r2a}`, `~ posts/${P.r2b}`,
    ].sort();
    check(same(realChanges, expectedChanges), 'samples: real data untouched except expected removals and counters', realChanges.join(', '));
    for (const id of [P.r1a, P.r2a, P.r2b]) {
      const strip = ({ reactions, commentCount, commentOpId, ...rest }) => rest;
      check(same(strip(post(id)), strip(samples.before.docs[`posts/${id}`])), `samples: ${id} other fields untouched`);
    }
    check(docs[`friendRequests/${R2}_${R3}`] && docs[`books/pride-and-prejudice-jane-austen/reviews/${R1}`] && docs[`avatars/${R1}`] && docs[`usernames/reader_one`],
      'samples: real request, review, avatar and username kept');
  }

  // ---- friendships
  const friends = await stage('friendships', { expectRerun: /Friend docs to delete: 0/ });
  {
    check(friends.out.includes(`${R1} -> ${R3}  (no mirror doc)`), 'friendships: reports one-sided real_r1 -> real_r3');
    check(friends.out.includes(`${GHOST} -> ${R2}`), 'friendships: reports ghost_g -> real_r2 (other side points at a deleted account)');
    check(/deleted account[^\n]*: 1\n {2}real_r2 -> ghost_g/.test(friends.out), 'friendships: reports real_r2 -> ghost_g as pointing at a deleted account');
    const changed = diff(friends.before, friends.after);
    const expected = [`- users/${GHOST}/friends/${R2}`, `- users/${R1}/friends/${R3}`, `- users/${R2}/friends/${GHOST}`].sort();
    check(same(changed, expected), 'friendships: exactly those three docs deleted', changed.join(', '));
    const left = Object.keys(friends.after.docs).filter((p) => /^users\/[^/]+\/friends\//.test(p)).sort();
    check(same(left, [`users/${R1}/friends/${R2}`, `users/${R2}/friends/${R1}`]), 'friendships: the two-way real friendship is kept', left.join(', '));
  }

  console.log(`\n${passes} passed, ${failures} failed`);
  process.exit(failures ? 1 : 0);
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
