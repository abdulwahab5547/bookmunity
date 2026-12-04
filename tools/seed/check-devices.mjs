#!/usr/bin/env node
// Checks the push-registration rules (users/{uid}/devices, see
// lib/features/notifications/push_messages.dart) against the emulator:
//
//   firebase emulators:exec --only auth,firestore --project demo-bookmunity \
//     "node tools/seed/check-devices.mjs --emulator"
//
// Exits non-zero if any check fails.

import { initializeApp } from 'firebase/app';
import {
  connectAuthEmulator,
  createUserWithEmailAndPassword,
  getAuth,
  signOut,
} from 'firebase/auth';
import {
  Timestamp,
  connectFirestoreEmulator,
  deleteDoc,
  doc,
  getDoc,
  getFirestore,
  serverTimestamp,
  setDoc,
} from 'firebase/firestore';

if (!process.argv.includes('--emulator')) {
  console.error('Only runs against the emulator: node check-devices.mjs --emulator');
  process.exit(1);
}

const app = initializeApp({ apiKey: 'demo', projectId: 'demo-bookmunity' });
const auth = getAuth(app);
const db = getFirestore(app);
connectAuthEmulator(auth, 'http://127.0.0.1:9099', { disableWarnings: true });
connectFirestoreEmulator(db, '127.0.0.1', 8080);

const results = [];
async function expect(allow, label, action) {
  try {
    await action();
    results.push([allow, label]);
  } catch (error) {
    results.push([!allow, `${label} (${error.code ?? error.message})`]);
  }
}

async function account(name) {
  await signOut(auth);
  const email = `${name}-${Date.now()}@check.bookmunity.app`;
  return (await createUserWithEmailAndPassword(auth, email, 'check-devices')).user.uid;
}

const deviceId = 'a'.repeat(32);
const good = () => ({ token: 'fcm-token', platform: 'android', updatedAt: serverTimestamp() });

const other = await account('other');
const me = await account('me');
const mine = doc(db, 'users', me, 'devices', deviceId);

await expect(true, 'owner registers a device', () => setDoc(mine, good()));
await expect(true, 'owner reads it', () => getDoc(mine));
await expect(true, 'owner refreshes it', () => setDoc(mine, { ...good(), token: 'new' }));
await expect(false, 'unknown platform', () => setDoc(mine, { ...good(), platform: 'web' }));
await expect(false, 'extra field', () => setDoc(mine, { ...good(), uid: me }));
await expect(false, 'empty token', () => setDoc(mine, { ...good(), token: '' }));
await expect(false, 'client time', () =>
  setDoc(mine, { ...good(), updatedAt: Timestamp.fromMillis(0) }));
await expect(false, 'bad device id', () =>
  setDoc(doc(db, 'users', me, 'devices', 'not-an-install-id'), good()));
await expect(false, "someone else's devices", () =>
  setDoc(doc(db, 'users', other, 'devices', deviceId), good()));
await expect(false, "reading someone else's device", () =>
  getDoc(doc(db, 'users', other, 'devices', deviceId)));
await expect(true, 'owner removes it', () => deleteDoc(mine));

let failed = 0;
for (const [ok, label] of results) {
  if (!ok) failed++;
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${label}`);
}
console.log(failed ? `${failed} check(s) failed` : `All ${results.length} checks passed`);
process.exit(failed ? 1 : 0);
