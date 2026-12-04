# Decisions

## Metadata refresh

EPUB metadata is extracted from the package manifest and spine rather than
assuming common folder names. Refresh updates only title, author, cover, and
the derived book identity key; reading state, shelves, highlights, and notes
remain untouched.

## Reader theme scope

Reader theme controls are intentionally scoped to the reader. The library,
settings, statistics, friends, and account surfaces keep the light
neo-brutalist application theme.

## Cloud sync

The local Drift database stays the working store so the app is instant and
works offline; a sync service mirrors it to Firestore in both directions.
Merges use the edit time (`updatedAt`, newest wins per document) rather than
server time, so an offline edit keeps its real place in history; rules stop
a stale device from moving it backwards. Each account gets its own database
file instead of a `uid` column, so no query can ever leak another account's
rows. Book files are not uploaded: they can be large and may be
copyrighted, so a restored book shows "Not on this device" with a
"Download again" (Discover books) or "Import file" action. Details in
`docs/cloud-data.md`.


## Bookmunity Plus

Plus is an optional subscription sold through Google Play and the App
Store and managed with RevenueCat (`lib/features/plus/`). Both plans unlock
one RevenueCat entitlement, `plus`; the app only asks whether the reader
has it. Purchases are tied to the Firebase uid, so Plus follows the account
to another phone.

Plus is off unless the build carries a RevenueCat key:

```sh
flutter build appbundle --dart-define=REVENUECAT_GOOGLE_KEY=goog_xxx
```

Without a key there is no paywall and nothing is locked, so builds made
before the store products exist behave like the free app. In debug builds,
`--dart-define=PLUS_PREVIEW=true` runs Plus against a fake store.

Nothing that was free becomes paid. Plus adds unlimited PDF imports (free
readers get 3 a month, counted in the synced settings), four more page
colours (which fall back to Light only once Plus is known to have lapsed,
never while it is still being checked), and a supporter badge. The badge is
the `plus` field on the public profile; only the server writes it, and the
rules stop the app from setting or changing it.

## Discover sources

Project Gutenberg's catalogue ships with the app
(`assets/gutenberg/catalog.json.gz`, about 3 MB) and is searched on the
phone. Gutendex, the free API used before, was often slow or down.
Summaries and files still come from gutenberg.org, falling back to its
official mirror, gutenberg.pglaf.org. Rebuild the catalogue before a
release to pick up new books (`tools/gutenberg_index/build_index.py`).

Modern books come from Open Library's full catalogue. They are under
copyright, so the app never offers a file: readers shelve, rate and review
them, import a copy they own, or follow links to Google Play Books, Amazon
and Open Library's lending library.

Books keep a web cover (`books.coverUrl`) so friends see real covers in
posts and on shelves: the library's cover for Discover downloads, and an
Open Library match (same title and author surname) for imported books.
Covers are never uploaded from the phone.

## Notifications

The daily reading reminder is local (flutter_local_notifications): planned
a week ahead, it skips days the reader already read.

Friend alerts (requests, accepted requests, comments, replies and
reactions) are push messages sent by Cloud Functions in `functions/`
through Firebase Cloud Messaging, so they arrive with the app closed. Each
install registers its token in `users/{uid}/devices/{installId}` while
Friend activity is on and the phone allows notifications, and removes it
when the switch goes off or the reader signs out. The server checks the
switch and blocks again before sending, and drops tokens that stopped
working. Deploying needs the Blaze plan and, for iOS, an APNs key
(`functions/README.md`).

Until push messages arrive (functions not deployed, or a phone without
Google services), the app shows the same alerts itself while it runs in
the background. Both use the same notification id (`alertId`, FNV-1a of
the subject, computed the same way in Dart and TypeScript), so the
first push on a device switches the local alerts off and an alert never
shows twice.
