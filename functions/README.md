# Cloud Functions: push notifications

Sends friend alerts as push notifications through Firebase Cloud Messaging,
so readers get them even when the app is closed. The wording and the
notification ids match the app's local alerts
(`lib/features/notifications/friend_alerts.dart`), so a push and a local alert
about the same thing replace each other instead of stacking.

TypeScript in `src/`, compiled to `lib/` (git-ignored). Node 22,
`firebase-functions` 2nd gen Firestore triggers, `firebase-admin` 13.

## What each function does

| Function | Trigger | Who gets it | Notification |
|---|---|---|---|
| `onFriendRequestCreated` | `friendRequests/{id}` created | `toUid` | **New friend request**: "Ada wants to be friends." |
| `onFriendRequestDeleted` | `friendRequests/{id}` deleted, and `users/{fromUid}/friends/{toUid}` exists (it was accepted, not declined or cancelled) | `fromUid` | **Friend request accepted**: "Bob accepted your friend request." |
| `onCommentCreated` | `posts/{postId}/comments/{id}` created | The post author, unless they wrote it | **New comment**: "Ada commented on your post about “Dune”: “…”" |
| | same, when `parentId` is set (a reply) | The parent comment's author, unless they wrote the reply or already got the post author's alert | **New reply**: "Ada replied to your comment: “…”" |
| `onReactionCreated` | `posts/{postId}/reactions/{reactorUid}` created (changing a reaction is an update and sends nothing) | The post author, unless they reacted themselves | **New reaction**: "Ada reacted to your post about “Dune”." |

For every recipient:

- Nothing is sent if `users/{uid}/private/settings` has `values.friend_alerts == false`
  (a missing doc or key means on), or if the recipient blocked the reader who
  caused the alert (`users/{uid}/blocked/{actorUid}` exists).
- The message goes to every token in `users/{uid}/devices/{deviceId}`
  (`{ token, platform, updatedAt }`, written by the app). Device docs whose
  token FCM rejects as unregistered or invalid are deleted.
- Names: display name, else `@username`, else "A reader". Comment text is cut
  to 80 characters with "…". Posts without a title (badges) drop the
  ` about “…”` part.

### Message format

- Notification id: `alertId(kind, subject) = 1000 + fnv1a32(kind + ':' + subject) % 1000000000`
  (32-bit FNV-1a over UTF-8). Kinds and subjects: `request`/fromUid,
  `friend`/toUid, `comments`/postId, `replies`/`postId:parentId`,
  `reactions`/postId.
- Android: channel `friends`, tag `bm-<id>`, icon `ic_notification`, high priority.
- iOS: `apns-collapse-id: <id>`, sound `default`, `thread-id: <kind>`.
- Data: `kind`, `subject`, `alertId`, `route: 'community'`, plus `postId` for
  comments, replies and reactions.

Code layout: `src/core.ts` holds the pure logic (wording, ids, message, who
gets notified) and has no Firebase calls; `src/push.ts` reads settings, block
list and devices and sends; `src/index.ts` has the triggers.

## Region

`REGION` in `src/index.ts` (default `us-central1`) applies to every function.
2nd gen Firestore triggers must run in the same location as the Firestore
database: check the `(default)` database location in the Firebase console
(Firestore → Databases) and change `REGION` before the first deploy if it
differs (for example `nam5` → `us-central1`, `eur3` → `europe-west1`).

## Develop and test

```bash
cd functions
npm install
npm run build        # type-check and compile to lib/
npm test             # unit tests (node --test) for src/core.ts
```

End-to-end check in the emulators (needs Java 21+ and the Firebase CLI). In
the functions emulator, and whenever `PUSH_DRY_RUN=1`, the functions do not
call FCM: they write each built message to a `_pushLog` collection, which the
check script reads.

```bash
npm --prefix functions run build
firebase emulators:exec --only auth,firestore,functions --project demo-bookmunity \
  "node functions/test/emulator-check.mjs"
```

It seeds readers, devices, a block, a reader with friend alerts off and two
posts with the Admin SDK, then sends, accepts and declines friend requests,
comments, replies and reacts, and checks every `_pushLog` entry (and that
nothing is sent for blocked readers, alerts off, declined requests, your own
comments and reactions, or reaction changes).

## Deploy (project owner)

1. The project must be on the **Blaze** (pay as you go) plan; Cloud Functions
   do not deploy on Spark.
2. For iOS, upload an **APNs auth key** (.p8) in the Firebase console →
   Project settings → Cloud Messaging → Apple app configuration. Without it
   iOS devices get no pushes (Android works without it).
3. Check `REGION` (see above).
4. Deploy:

   ```bash
   firebase deploy --only functions --project bookmunity
   ```

   The predeploy step in `firebase.json` runs `npm run build` first. The first
   deploy of 2nd gen Firestore triggers can ask to enable APIs (Cloud
   Functions, Cloud Build, Artifact Registry, Eventarc, Cloud Run) and may
   need a retry while Eventarc permissions propagate.
