#!/usr/bin/env node
// Checks how many friends one Friends-feed query may cover before the rules
// refuse it. The rules check every author of the query (friendship and
// block: two lookups each) and Firestore allows 20 lookups per query, so
// the app queries CommunityLimits.friendsPerFeedQuery (10) friends at a
// time. If someone adds a lookup to canReadPost, this check fails and the
// app's group size has to come down.
//
//   firebase emulators:exec --only firestore --project demo-bookmunity \
//     "node tools/seed/check-feed-limit.mjs"
//
// Emulator only. Starts from an empty database and writes its data as the
// emulator owner (bypassing the rules); only the feed queries go through
// the rules. Exits non-zero if a check fails.

const FRIENDS_PER_QUERY = 10; // keep in step with CommunityLimits

const host = process.env.FIRESTORE_EMULATOR_HOST;
if (!host) {
  console.error('Run this through `firebase emulators:exec` (see above).');
  process.exit(2);
}
const project = 'demo-bookmunity';
const base = `http://${host}/v1/projects/${project}/databases/(default)/documents`;
const name = (path) => `projects/${project}/databases/(default)/documents/${path}`;
const str = (value) => ({ stringValue: value });

// An unsigned ID token, which the emulator accepts.
const token = (uid) => {
  const enc = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  return `${enc({ alg: 'none', typ: 'JWT' })}.${enc({
    sub: uid, user_id: uid, iat: 0, exp: 9999999999, aud: project,
    iss: `https://securetoken.google.com/${project}`,
  })}.`;
};

async function asOwner(writes) {
  for (let i = 0; i < writes.length; i += 400) {
    const res = await fetch(`${base}:commit`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: 'Bearer owner' },
      body: JSON.stringify({ writes: writes.slice(i, i + 400) }),
    });
    if (!res.ok) throw new Error(`setup failed: ${await res.text()}`);
  }
}

const set = (path, fields) => ({ update: { name: name(path), fields } });
const friends = Array.from({ length: FRIENDS_PER_QUERY + 1 }, (_, i) => `friend${i}`);
const setup = [];
for (const friend of friends) {
  setup.push(
    set(`users/me/friends/${friend}`, { uid: str(friend) }),
    set(`users/${friend}/friends/me`, { uid: str('me') }),
  );
  for (const visibility of ['public', 'friends']) {
    setup.push(set(`posts/${friend}_${visibility}`, {
      authorUid: str(friend),
      visibility: str(visibility),
      createdAt: { timestampValue: new Date().toISOString() },
    }));
  }
}
await asOwner(setup);

// The query the app sends: posts by these authors, newest first.
async function feed(authors) {
  const res = await fetch(`${base}:runQuery`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token('me')}` },
    body: JSON.stringify({
      structuredQuery: {
        from: [{ collectionId: 'posts' }],
        where: {
          fieldFilter: {
            field: { fieldPath: 'authorUid' },
            op: 'IN',
            value: { arrayValue: { values: authors.map(str) } },
          },
        },
        orderBy: [{ field: { fieldPath: 'createdAt' }, direction: 'DESCENDING' }],
        limit: 50,
      },
    }),
  });
  return res.ok;
}

let failed = 0;
function check(label, ok) {
  if (!ok) failed++;
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${label}`);
}

check(`me + ${FRIENDS_PER_QUERY} friends in one query is allowed`,
  await feed(['me', ...friends.slice(0, FRIENDS_PER_QUERY)]));
check(`me + ${FRIENDS_PER_QUERY + 1} friends in one query is refused (the limit is real)`,
  !(await feed(['me', ...friends])));
check('a stranger in the query is refused',
  !(await feed(['me', 'stranger'])));

process.exit(failed ? 1 : 0);
