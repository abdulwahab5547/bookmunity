# Cloud data layout (Firestore)

Everything about a reader lives in Firestore so it survives a reinstall.
Only EPUB files (and their cover images) stay on the device. A book whose
file is missing locally is still listed, marked "not on this device", and
can be downloaded again from `sourceUrl` or re-imported.

All documents carry `updatedAt`. Clients merge by "newest `updatedAt` wins"
per document. Deletions are soft (`deleted: true`) for synced collections,
so other devices learn about them. The synced personal collections use the
edit time for `updatedAt` plus a server-time `syncedAt`; see "Timestamps
and merging" below.

## Existing (do not change shape without updating every reader of it)

| Path | Read | Write | Notes |
|---|---|---|---|
| `profiles/{uid}` | signed in | owner | username, displayName, bio, hasPhoto, stats summary (booksFinished, currentStreak, longestStreak, badgeCount) |
| `usernames/{name}` | anyone (get) | owner (create; delete only with the profile, see "Deleting an account") | username → uid |
| `avatars/{uid}` | signed in | owner | base64 JPEG |
| `friendRequests/{from_to}` | the two users | sender / recipient | |
| `users/{uid}/friends/{otherUid}` | signed in (public friend list, counted on profiles) | either friend | |
| `users/{uid}/activity/{id}` | owner + friends | owner | legacy friends feed: no longer written or shown by the app (replaced by `posts`); kept readable for older app versions |
| `books/{bookKey}/reviews/{uid}` | signed in | owner | one review per reader per book |

## Personal library (sync feature owns writing these)

Written only by the sync service in `lib/core/sync/`. Rules: the
"personal library sync" block in `firestore.rules`.

| Path | Read | Write | Fields |
|---|---|---|---|
| `users/{uid}/library/{bookDocId}` | signed in (public bookshelf) | owner | bookKey, title, author, genre?, shelf (`wantToRead` / `currentlyReading` / `finished`), progress (0–100, same as `Books.progressPercent`), addedAt, finishedAt?, lastOpenedAt?, sourceUrl?, fileHash? (SHA-256 of the EPUB), coverUrl? (https cover shown to friends: the Discover library's cover, or an Open Library match for imported books), deleted (bool), updatedAt, syncedAt |
| `users/{uid}/readingState/{bookDocId}` | owner | owner | bookKey, lastCfi?, totalLocations?, updatedAt, syncedAt |
| `users/{uid}/highlights/{remoteId}` | owner | owner | bookKey, cfiRange, selectedText (≤ 10000), color, note? (≤ 10000), chapterTitle?, createdAt, updatedAt, deleted, syncedAt |
| `users/{uid}/bookmarks/{remoteId}` | owner | owner | bookKey, cfi, label?, percent, createdAt, updatedAt, deleted, syncedAt |
| `users/{uid}/sessions/{remoteId}` | owner | owner | bookKey, startedAt, endedAt, durationSeconds, startPercent, endPercent, updatedAt, syncedAt |
| `users/{uid}/badges/{badgeId}` | signed in | owner | badgeId, unlockedAt, updatedAt, syncedAt |
| `users/{uid}/private/settings` | owner | owner | values (map), stamps (map key → timestamp), updatedAt, syncedAt |

Readers of `library` (profiles, bookshelf) must skip `deleted == true`.

### Ids

- `bookDocId` is the `bookKey` with `/` replaced by `_` (and prefixed with
  `k_` in the rare case it is empty, `.`, `..` or `__x__`). See
  `bookDocId()` in `lib/core/sync/remote_store.dart`. Books that never had
  a key get `file-<first 16 hex of the file hash>` during the v6 migration.
- `remoteId` (highlights, bookmarks, sessions) is a random 128-bit hex
  string generated on the device and stored in the local `remoteId`
  column. Existing rows got one in the v6 migration.

### Timestamps and merging

- `updatedAt` is the time of the **edit**, from the editing device's clock
  (the local `changedAt` column, in ms). It is the merge clock: per
  document, the newer `updatedAt` wins; an equal one is an echo and is
  ignored. Rules reject an update that moves `updatedAt` backwards (so a
  stale device cannot overwrite a newer edit) and any value more than one
  hour ahead of server time.
- `syncedAt` is `FieldValue.serverTimestamp()` on every write. Clients
  listen with `where('syncedAt', '>=', lastSeen)` per collection, so a
  restart only downloads what changed. The watermark is kept in the local
  `sync_meta` table.
- A book row has two clocks: `changedAt` for library fields and
  `stateChangedAt` for the reading position, matching the two documents.
- Sessions are immutable and badges permanent: they are unioned, and a
  badge keeps its earliest `unlockedAt` on every device.
- Settings merge **per key** using `stamps`; writes use `merge: true`, so
  features can add keys without knowing about each other.
- `locationsJson` (epub.js locations) is a regenerable cache and stays on
  the device.

### Deletes

Soft tombstones: the document is rewritten with `deleted: true` (library
entries keep their other fields). Locally the row is hidden at once, pushed,
then purged. Deleting a book tombstones its highlights and bookmarks too;
its sessions and badges stay. When a metadata refresh changes a book's key,
the old library document is tombstoned (a merge write of `bookKey`,
`deleted`, `updatedAt`) and the book's highlights, bookmarks and sessions
are re-pushed under the new key.

### Push and pull

- Local Drift is the working store; the app never waits for the network.
  Each synced row has `dirty` (not yet handed to Firestore).
- Pushes are batched (up to 400 writes per batch). If a batch is rejected,
  its writes are retried one by one so one bad document does not block the
  rest; failures stay dirty and retry with backoff (30 s up to 15 min).
- Reading-position saves only dirty the book row and are pushed at most
  every 20 s. Other changes go out after 2 s. Everything pending is flushed
  when the app goes to the background and before sign-out.
- A commit still pending after 10 s is treated as queued by Firestore's
  offline persistence; the rows are marked clean and marked dirty again if
  the server later rejects it.
- Nothing is pushed until every collection has answered from the server
  once (or 15 s have passed), so a fresh device merges the cloud first.
- Highlights, bookmarks and reading state that arrive before their library
  entry wait in memory and are applied when it arrives.

### Files and "Not on this device"

Only EPUBs and covers stay local, stored by hash (`books/<hash>.epub`,
`covers/<hash>.jpg`). A restored book has `filePath == null` and shows
"Not on this device" on its library tile and book screen:

- `sourceUrl` set: "Download again" fetches it and attaches it.
- Otherwise: "Import file" re-attaches the reader's own EPUB.

Importing a book whose row exists without a file (same hash, else same
`bookKey`) attaches the file to that row instead of adding a duplicate, so
progress, highlights and notes are kept. On every database open, paths are
healed: a file already on disk with the row's `fileHash` (another account
on the same device, an iOS container move) is attached, and a path whose
file is gone is cleared.

### Accounts

Each account has its own database file, `bookmunity_<uid>.sqlite`
(IndexedDB `bookmunity_<uid>` on web), and its own settings cache
(`cloud_settings.<uid>` in SharedPreferences), so nothing leaks between
accounts. Signed-out/offline use (no Firebase) keeps `bookmunity.sqlite`
with no sync. Book files are shared by hash; library rows never are.

### Upgrading existing installs

- Schema v6 marks every existing row dirty, so the first signed-in launch
  uploads the whole local library, its highlights, sessions and badges.
- The first account to sign in on this version adopts the old shared
  `bookmunity.sqlite` (renamed to that account's file). Other accounts
  start from their cloud copy.
- The old SharedPreferences settings (`reader_*`, `app_theme_mode`,
  `share_activity`, `library_grid`) are imported once per device with the
  oldest possible stamp, so any value already in the cloud wins.

## Community (social feature owns these)

Rules: the `COMMUNITY` block at the end of `firestore.rules`. Code:
`lib/features/social/data/community_*.dart`. The feature reads
`users/{uid}/library` and `users/{uid}/badges` for profiles (skipping
`deleted` entries) but never writes them; only the seed script does, for
sample readers. Ratings live with reviews (`books/{bookKey}/reviews/{uid}`),
not in the library doc.

| Path | Read | Write | Fields |
|---|---|---|---|
| `posts/{postId}` | signed in: `public` posts; `friends` posts by the author and their friends | author creates/edits/deletes; anyone may change counters only together with their own reaction or a comment | authorUid, authorUsername, authorDisplayName (== profile), type, visibility, bookKey, title, author, coverUrl, rating, text, quote, chapter, progress, badgeId, badgeTitle, reactions {like, love, haha, wow, sad}, commentCount, commentOpId, createdAt, updatedAt |
| `posts/{postId}/reactions/{uid}` | whoever can read the post | that reader | uid, type, username, displayName, updatedAt |
| `posts/{postId}/comments/{id}` | whoever can read the post | create: any reader of the post; delete: comment author, post author, or (replies) the thread's author | authorUid, authorUsername, authorDisplayName, text (1–1000), parentId ('' or a top-level comment id), createdAt |

### Post types

| type | Made when | Content |
|---|---|---|
| `started` | shelf → Currently reading, or a book is first opened | book |
| `finished` | the reader reaches the end, or shelf → Read | book |
| `shelved` | shelf → Want to read | book |
| `progress` | reading passes 50% | book, progress = 50 |
| `review` / `rating` | a review is saved (`rating` when there is no text); re-saving updates the same post, deleting the review deletes it | book, rating 1–5, text |
| `quote` | "Share as quote" on a highlight (reader sheet or highlights list) | book, quote (≤ 1000), text = note, chapter, visibility chosen by the reader |
| `badge` | a badge unlocks (at most 3 at once) | badgeId, badgeTitle |

Ids start with the author's uid (the rules enforce it): `{uid}_review_{book}`,
`{uid}_{started|finished|shelved|progress}_{book}`, `{uid}_badge_{badgeId}`
are deterministic, so each exists once and saving again never duplicates
them; quotes use `{uid}_{autoId}`. `{book}` is the bookKey with `/` → `-`
(`reviewDocKey`), the same key used by `books/{bookKey}`.

Automatic posts (all but quotes) respect the `share_activity` setting; an
existing review post is still kept in sync when it is off, but no new one is
made. Quotes are an explicit action and always post.

### Visibility and feeds

- `visibility` is `public` (Everyone) or `friends`. Automatic posts are
  public; quotes let the reader pick.
- Everyone: `where visibility == 'public' orderBy createdAt desc`.
- Friends: `where authorUid in [me + friends] orderBy createdAt desc`, one
  query per 10 friends (the reader's own posts go with the first), merged
  newest first client-side (`MergedPager`). The rules evaluate each `in`
  value, so friends-only posts are allowed only when every listed author is
  the reader or a friend. Each friend costs the rules two lookups
  (friendship, block) and Firestore allows 20 per query, so 11 friends in
  one query are refused; `tools/seed/check-feed-limit.mjs` checks this. A
  group the rules still refuse falls back to its public posts.
- A profile lists `authorUid == X` (plus `visibility == 'public'` unless X
  is the reader or a friend). Book pages list public quotes by `bookKey`.
- Pagination is cursor based (`startAfterDocument`), 15 posts per page.

### Counters

`reactions` and `commentCount` are counters on the post so feeds don't need
extra reads, and they cannot be forged:

- Every change goes in one atomic write with the reaction/comment it counts,
  using `FieldValue.increment` (concurrent writers don't lose updates).
- The post rule only lets non-authors touch the counters, and only when the
  reader's reaction doc changed in that same write (`exists` vs
  `existsAfter`), with each reaction type moving by exactly that change; or
  when `commentCount` moves by one and the comment named in `commentOpId` is
  created/deleted in that write.
- The reaction/comment rules require the matching counter change on the post
  (`get` vs `getAfter`). Together neither side can change alone.
- Reactions run in a transaction so the "before" reaction is always current.

Aggregate `count()` / `average()` queries are used where the number belongs
to someone else's data: a book's rating (`books/{key}/reviews`), a reader's
ratings (collection group `reviews` where `uid`), and friend counts.

### Deleting

Comments can't be edited. Deleting a top-level comment deletes its replies
first (one counted write each). Deleting a post deletes the post, then its
comments and reactions; the rules let anyone delete children of a post that
no longer exists, so an interrupted clean-up can be finished later.

## Deleting an account

Settings → Danger zone → Delete account. The user confirms on a screen that
lists what goes, ticks "I understand", and proves it is them again
(password, or the Google account picker) right before anything is deleted.
Code: `lib/features/account/`. Rules: the `ACCOUNT DELETION` block at the end
of `firestore.rules`. Rules check: `tools/seed/check-account-deletion.mjs`.

Order (`AccountDeletionService.deleteCloudData`, then the flow):

1. Stop the sync engine and settings sync (waiting for a push in flight), so
   nothing is uploaded again.
2. Posts by the user (`posts` where `authorUid`), each with its comments and
   reactions (`CommunityRepository.deletePost`).
3. Their comments elsewhere (collection group `comments` where
   `authorUid`), through the counted `deleteComment`; a top-level comment
   takes its replies with it.
4. Their reactions (collection group `reactions` where `uid`), through
   `setReaction(postId, null)` so counters stay right.
5. Reviews (collection group `reviews` where `uid`).
6. Friend requests in both directions, then both sides of each friendship
   (`users/{uid}/friends/{other}` and `users/{other}/friends/{uid}`).
   Friendships go after steps 3–4 so friends-only posts are still readable.
7. `users/{uid}/{library, readingState, highlights, bookmarks, sessions,
   badges, private, activity, blocked}`.
8. `avatars/{uid}`, then `usernames/{name}` and `profiles/{uid}` in one
   write (the rules only allow them together).
9. The Firebase Auth user.
10. On the device: `bookmunity_<uid>.sqlite` (with `-wal`/`-shm`/`-journal`),
    the `cloud_settings.<uid>` cache, and book/cover files that no other
    database on the device lists (files are shared by hash between
    accounts; if another database can't be read, all files are kept). Web
    keeps the account's IndexedDB database.

Every step looks up what is still there, so running it again after a
failure (network, app closed) finishes the job; writes are batched, at most
400 per batch. Reads use the server, so it fails fast when offline instead
of queueing. Comments and reactions on a post that no longer exists are
deleted directly; on a friends-only post the user can no longer read (they
were unfriended), the rules still let them remove their own comment or
reaction with its counter. Other people's replies on such a post can't be
listed and stay. Other readers' block lists (`users/{other}/blocked/{uid}`)
keep the deleted account's entry, since only their owner may change them,
and `reports` keep the reporter's uid as a moderation record.

Rules added for this: owner-only collection-group reads of `comments`
(`authorUid == auth.uid`) and `reactions` (`uid == auth.uid`); a post update
that only removes the user's own reaction or comment with its counter;
`profiles/{uid}` delete by the owner and `usernames/{name}` delete by its
owner, each only when the other goes in the same write. Indexes: single-field
`COLLECTION_GROUP` overrides for `comments.authorUid` and `reactions.uid`
(`firestore.indexes.json`).

## Reports and blocking

Required by Google Play's user-generated content policy: readers can report
content and block other readers. Rules: the `REPORTS AND BLOCKING` block at
the end of `firestore.rules`, plus `isBlockedBy()` conditions inside the
Community and friend request rules. Code:
`lib/features/social/data/moderation_*.dart`, `SocialRepository.report` /
`block` / `unblock`, and `presentation/moderation_widgets.dart`.

| Path | Read | Write | Fields |
|---|---|---|---|
| `users/{uid}/blocked/{otherUid}` | owner | owner | uid (== id, != owner), username (≤ 20), displayName (≤ 50), createdAt (server time) |
| `reports/{autoId}` | nobody (console only) | create only, signed in, `reporterUid == auth.uid` | reporterUid, targetType (`post` / `comment` / `review` / `profile`), targetUid (the reported reader, never the reporter), postId (post and comment reports only), commentId (comment reports only), bookKey (review reports only: the `books/{bookKey}` id), reason (`spam`, `harassment`, `hate`, `sexualOrViolent`, `spoilers`, `other`), details (≤ 500), snapshot (≤ 1000: a copy of the reported text, so it can be reviewed after the original is deleted), createdAt (server time) |

### Where readers find it

- **Report**: a post's `…` menu ("Report post"), a comment's long-press or
  `…` button ("Report comment"), a review's `…` menu on book pages, reader
  profiles and the reviews under a book ("Report review"), and a reader's
  profile menu ("Report reader"). Never offered on the reader's own
  content. The sheet asks for a reason (Spam or scam; Harassment or
  bullying; Hate speech; Sexual or violent content; Spoilers without
  warning; Something else) and optional details, then thanks the reader,
  hides the item for them at once and offers "Also block <name>".
- **Block**: a post's `…` menu, a comment's menu and a reader's profile
  menu, after a confirmation. Settings → Friends and privacy → **Blocked
  readers** lists everyone blocked, with Unblock. A blocked reader's
  profile shows "You've blocked this reader" with Unblock.

### What blocking does

In one batch, `SocialRepository.block` writes `users/{me}/blocked/{them}`,
deletes the friendship on both sides and deletes pending friend requests in
both directions.

- **For the blocker (app)**: the blocked reader's posts, comments and
  replies (a hidden top-level comment takes its replies with it), reactions
  lists, reviews, profile, friend search results and incoming requests are
  hidden everywhere (`contentFilterProvider`). Feeds skip them while pages
  fill (`MergedPager.where`), so pages stay full; at most 150 hidden items
  are skipped per page, so a feed of only hidden posts cannot read a whole
  collection at once. Counts (reactions, comments, average ratings) still
  include them.
- **For the blocked reader (rules)**: `isBlockedBy(owner)` checks
  `users/{owner}/blocked/{auth.uid}`. They cannot react to or comment on the
  blocker's posts, reply to the blocker's comments, send the blocker a
  friend request, or read the blocker's friends-only posts (even if a
  friendship document somehow survived). Removing their own existing
  reaction and deleting their own old comments still work, so counters
  never get stuck. The counter pairing described in "Counters" is
  unchanged: when the reaction/comment rule refuses the write, the paired
  counter change on the post fails with it. They are not told they were
  blocked.
- Reported items are remembered per account in cloud settings
  (`hidden_reported`: the newest 300 keys such as `post:{id}`,
  `comment:{postId}/{id}`, `review:{bookKey}/{uid}`, `profile:{uid}`), so
  they stay hidden on every device. A reported profile can be shown again
  with "View profile anyway".

### Reviewing reports (owner)

1. Firebase console → **Firestore Database** → `reports`. Filter by
   `reason`, `targetType` or `targetUid` (a reader reported many times is
   worth a closer look). `snapshot` shows what was reported even if it was
   deleted since.
2. Open the reported content:
   - post: `posts/{postId}`; comment: `posts/{postId}/comments/{commentId}`;
   - review: `books/{bookKey}/reviews/{targetUid}` (its feed post is
     `posts/{targetUid}_review_{bookKey}`);
   - profile: `profiles/{targetUid}` (photo in `avatars/{targetUid}`).
3. To remove content, delete the document in the console:
   - a comment: also lower the post's `commentCount` by one (edit the
     number field) so the count stays right;
   - a post: its `comments` and `reactions` subcollections are no longer
     shown anywhere; delete them too to keep things tidy;
   - a review: also delete its feed post (above);
   - a profile: rather than deleting it (the username stays claimed and the
     app would ask for a new one), edit `displayName` / `bio` and delete
     `avatars/{targetUid}` (set `hasPhoto` to false).
4. For repeated or serious abuse, disable the account in **Authentication**
   → Users (search by the uid from `targetUid`). Disabled accounts cannot
   sign in; their existing content stays until you remove it.
5. Delete the report document when it is handled. Clients can never read
   reports, so nothing else needs to change.

The console (and the Admin SDK) bypass security rules, so moderation needs
no app changes. Deploy rules and indexes with
`firebase deploy --only firestore`.

### Checking the rules

`tools/seed/check-moderation.mjs` runs about 50 allow/deny checks against
the emulator (blocked readers reacting, commenting, replying, sending
requests, reading friends-only posts or the block list; every report
validation) and checks that counters still match after blocking. It needs
Java 21+ for the emulator:

```bash
cd tools/seed && npm install && cd ../..
firebase emulators:exec --only auth,firestore --project demo-bookmunity \
  "node tools/seed/check-moderation.mjs --emulator"
```
