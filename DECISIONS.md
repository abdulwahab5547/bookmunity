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
