# Firestore maintenance (one-off)

`cleanup.mjs` fixes up data in the `bookmunity` Firestore with the Firebase
Admin SDK. It is meant to be run once by the project owner, from a laptop.

```bash
cd tools/maintenance && npm install && cd ../..
node tools/maintenance/cleanup.mjs <task>            # dry run: prints, writes nothing
node tools/maintenance/cleanup.mjs <task> --apply    # writes (asks you to type the project id)
```

**Always dry-run first**, read the report, then run the same task with
`--apply`. The dry run goes through exactly the same steps as `--apply`, so
its report is what `--apply` will do (as long as nobody changes the data in
between). Every task is safe to re-run: a second `--apply` finds nothing left
to do, and a run that stopped halfway (network, Ctrl-C) is finished by
running it again.

## Tasks, in this order

1. **`likes`** — the app replaced the 👍 reaction (`like`) with ❤️ (`love`).
   Every `posts/{postId}/reactions/{uid}` doc with `type: 'like'` becomes
   `type: 'love'`, and on every post `reactions.love += reactions.like`,
   `reactions.like = 0`. The counts are computed from the post doc itself in
   one transaction per post, so a re-run never counts twice, and the map
   always keeps all five keys (`like, love, haha, wow, sad`) the rules need.
2. **`sample-readers`** — removes the sample readers made by
   `tools/seed/seed.mjs` (the Auth users whose email ends with
   `@seed.bookmunity.app`, found with the Admin Auth API) and everything they
   left, like the app's own account deletion
   (`lib/features/account/data/account_deletion_service.dart`):
   - their posts, with each post's `comments` and `reactions`;
   - their comments on other people's posts, with the replies to those
     comments (by anyone), lowering each post's `commentCount`;
   - their reactions on other people's posts, lowering `reactions[type]`;
   - their reviews (`books/*/reviews/{uid}`);
   - friend requests from or to them, and both sides of each friendship;
   - everything under `users/{uid}` (library, readingState, highlights,
     bookmarks, sessions, badges, private, activity, blocked, devices, and any
     other subcollection found there), then `users/{uid}`;
   - `avatars/{uid}`, their `usernames/{name}` claims, `profiles/{uid}`, and
     last the Auth user (so an interrupted run is picked up again).

   Counters on real readers' posts are changed in a transaction per comment
   or reaction and never go below 0. The report lists every counter change.
3. **`friendships`** — every friendship is two docs,
   `users/{a}/friends/{b}` and `users/{b}/friends/{a}`. Deletes the lonely
   side of one-sided friendships (reported as `a -> b`) and friend docs that
   point at a uid with no `profiles/{uid}` doc (deleted accounts). Run it
   after `sample-readers`, which can leave such docs behind (e.g. a real
   reader's half of a one-sided friendship with a sample reader).

## Authentication (live project)

Without `--emulator` the script uses Application Default Credentials against
project `bookmunity`:

- **Service-account key (recommended):** Firebase console → *Project
  settings* → *Service accounts* → *Generate new private key*. Save the JSON
  **outside the repo** (or at least never commit it; `.gitignore` here
  ignores `*service-account*.json` as a safety net) and point to it:

  ```bash
  export GOOGLE_APPLICATION_CREDENTIALS="$HOME/keys/bookmunity-admin.json"
  ```

  Delete the key in the console (and the file) when you are done.
- **Or your own Google account:** `gcloud auth application-default login`
  (as an owner of the project). Listing Auth users this way may also need
  `gcloud auth application-default set-quota-project bookmunity`.

The script refuses to run against the live project while
`FIRESTORE_EMULATOR_HOST` / `FIREBASE_AUTH_EMULATOR_HOST` are set (the Admin
SDK would silently use the emulator), and `--apply` asks you to type
`bookmunity` before it writes anything.

Run it when few people are using the app: a reader who taps a reaction on the
exact post being migrated in the same second may see their tap fail and need
to tap again.

## Testing against the emulator

`--emulator` uses `FIRESTORE_EMULATOR_HOST` / `FIREBASE_AUTH_EMULATOR_HOST`
(set by `firebase emulators:exec`) with project `demo-bookmunity`.
`check.mjs` seeds a small world (real and sample readers, posts with like and
mixed reactions, comments and replies, friendships including one-sided and
deleted-account ones, requests, reviews, personal docs), runs each task as a
dry run (must change nothing), with `--apply` (checks the end state and
counters) and again (must change nothing). From the repo root (needs Java 21):

```bash
PATH="/opt/homebrew/opt/openjdk@21/bin:$PATH" firebase emulators:exec \
  --only auth,firestore --project demo-bookmunity \
  "node tools/maintenance/check.mjs"
```

## Limits

- Transactions hold at most 500 writes: a single comment with more than ~490
  replies would fail (re-running would not help). Not expected in practice.
- `sample-readers` only finds readers that still have an Auth user. Leftover
  data of an already-deleted sample account is not found by uid; its friend
  docs are cleaned by `friendships`.
- `likes` scans every post (one small query per post for its like
  reactions); reaction docs under posts that no longer exist are left alone.
