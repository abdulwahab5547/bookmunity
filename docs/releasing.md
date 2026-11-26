# Releasing Bookmunity

## App identity

The app ID is **`com.bookmunity.app`** on Android (`applicationId`) and iOS
(bundle ID). It is permanent once the first build is uploaded to Google
Play or App Store Connect, so never change it.

Firebase must have an Android app and an iOS app registered with exactly
this ID. Their config files live at:

- `android/app/google-services.json`
- `ios/Runner/GoogleService-Info.plist`
- `lib/firebase_options.dart` (regenerate with
  `flutterfire configure --project bookmunity`)

An Android build fails with "No matching client found for package name"
until `google-services.json` contains a client for `com.bookmunity.app`.

## Google sign-in fingerprints

Google sign-in on Android only works for builds whose signing certificate
SHA-1 is registered on the Firebase Android app (Project settings → Your
apps → Android → Add fingerprint). Register all of these:

- Each developer's debug key: `keytool -list -v -alias androiddebugkey -keystore ~/.android/debug.keystore -storepass android`
- The upload key (below)
- The **Play App Signing** key: Play Console → Test and release → App
  integrity → App signing. Google re-signs every Play install with this
  key, so without it Google sign-in fails for everyone who installs from
  the store.

Download `google-services.json` again after adding fingerprints.

## Android release signing

Play builds are signed with the upload key. It is not in the repository:

- Keystore: `~/keys/bookmunity/upload-keystore.jks` on the release machine
  (alias `upload`).
- `android/key.properties` (git-ignored) points at it:

  ```properties
  storePassword=…
  keyPassword=…
  keyAlias=upload
  storeFile=/absolute/path/to/upload-keystore.jks
  ```

Back up the keystore and its password in a password manager. If the upload
key is lost, Play Console support can reset it (Play App Signing keeps the
real app signing key), but that takes days.

Without `key.properties`, release builds are signed with the debug key and
print a warning. Google Play rejects those.

## Building for Google Play

1. Raise `version:` in `pubspec.yaml`. The number after `+` is the Android
   `versionCode` and must go up with every upload (`1.0.0+1`, `1.0.1+2`, …).
2. `flutter build appbundle --release`
3. Upload `build/app/outputs/bundle/release/app-release.aab` in Play
   Console.

## Before each release

- `flutter analyze` and `flutter test` pass.
- `firebase deploy --only firestore --project bookmunity` if
  `firestore.rules` or `firestore.indexes.json` changed.
- The website's Privacy Policy and Terms still match what the app does.
