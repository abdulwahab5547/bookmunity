// Unit tests for the pure notification logic (src/core.ts, compiled to lib/).
// Run with `npm test` (builds first).
import assert from 'node:assert/strict';
import { describe, test } from 'node:test';

import {
  alertId,
  buildMessage,
  commentAlert,
  commentRecipients,
  excerpt,
  fnv1a32,
  friendAlertsEnabled,
  friendRequestAlert,
  isDeadTokenError,
  reactionAlert,
  readerName,
  replyAlert,
  requestAcceptedAlert,
  shouldNotify,
} from '../lib/core.js';

describe('fnv1a32', () => {
  test('matches the published FNV-1a 32-bit vectors', () => {
    assert.equal(fnv1a32(''), 0x811c9dc5);
    assert.equal(fnv1a32('a'), 0xe40c292c);
    assert.equal(fnv1a32('foobar'), 0xbf9cf968);
  });

  test('hashes UTF-8 bytes and stays unsigned', () => {
    assert.equal(fnv1a32('friend:uid-ü'), 171970831);
    assert.equal(fnv1a32('reactions:post1'), 4209042860); // above 2^31
  });
});

describe('alertId', () => {
  // Shared with the Dart side: the app must compute the same numbers.
  const vectors = [
    ['request', 'abc', 249507856],
    ['comments', 'post1', 34437376],
    ['friend', 'uid-ü', 171971831],
    ['replies', 'post1:c1', 214709082],
    ['reactions', 'post1', 209043860],
  ];
  for (const [kind, subject, id] of vectors) {
    test(`${kind}:${subject} -> ${id}`, () => {
      assert.equal(alertId(kind, subject), id);
    });
  }

  test('stays in 1000..1000000999', () => {
    for (let i = 0; i < 2000; i++) {
      const id = alertId('comments', `post-${i}`);
      assert.ok(id >= 1000 && id < 1000 + 1000000000, String(id));
    }
  });
});

describe('readerName', () => {
  test('prefers the trimmed display name', () => {
    assert.equal(readerName('  Ada Lovelace ', 'ada'), 'Ada Lovelace');
  });
  test('falls back to @username', () => {
    assert.equal(readerName('   ', 'ada'), '@ada');
    assert.equal(readerName(undefined, 'ada'), '@ada');
  });
  test('falls back to "A reader"', () => {
    assert.equal(readerName('', ''), 'A reader');
    assert.equal(readerName(null, undefined), 'A reader');
  });
});

describe('excerpt', () => {
  test('keeps short text and flattens whitespace', () => {
    assert.equal(excerpt('  Loved\n\nthis   one  '), 'Loved this one');
  });
  test('cuts long text to 80 characters with an ellipsis', () => {
    const cut = excerpt('word '.repeat(40));
    assert.ok(cut.endsWith('…'));
    assert.ok(Array.from(cut).length <= 80);
  });
  test('never splits an emoji', () => {
    const cut = excerpt('😀'.repeat(100));
    assert.equal(cut, `${'😀'.repeat(79)}…`);
  });
  test('text of exactly 80 characters is not cut', () => {
    const text = 'x'.repeat(80);
    assert.equal(excerpt(text), text);
  });
});

describe('alert wording', () => {
  test('friend request', () => {
    assert.deepEqual(friendRequestAlert('u1', 'Ada'), {
      kind: 'request',
      subject: 'u1',
      title: 'New friend request',
      body: 'Ada wants to be friends.',
    });
  });
  test('request accepted', () => {
    assert.deepEqual(requestAcceptedAlert('u2', '@bob'), {
      kind: 'friend',
      subject: 'u2',
      title: 'Friend request accepted',
      body: '@bob accepted your friend request.',
    });
  });
  test('comment with and without a post title', () => {
    const withTitle = commentAlert('p1', 'Dune', 'Ada', 'So good');
    assert.equal(withTitle.title, 'New comment');
    assert.equal(withTitle.body, 'Ada commented on your post about “Dune”: “So good”');
    assert.equal(withTitle.subject, 'p1');
    assert.equal(withTitle.postId, 'p1');
    assert.equal(
      commentAlert('p1', '', 'Ada', 'So good').body,
      'Ada commented on your post: “So good”',
    );
  });
  test('reply', () => {
    const alert = replyAlert('p1', 'c1', 'Ada', 'Agreed');
    assert.equal(alert.kind, 'replies');
    assert.equal(alert.subject, 'p1:c1');
    assert.equal(alert.title, 'New reply');
    assert.equal(alert.body, 'Ada replied to your comment: “Agreed”');
  });
  test('reaction with and without a post title', () => {
    assert.equal(reactionAlert('p1', 'Dune', 'Ada').body, 'Ada reacted to your post about “Dune”.');
    assert.equal(reactionAlert('p1', '', 'Ada').body, 'Ada reacted to your post.');
    assert.equal(reactionAlert('p1', 'Dune', 'Ada').title, 'New reaction');
  });
});

describe('buildMessage', () => {
  test('builds the Android, APNs and data payloads', () => {
    const message = buildMessage(commentAlert('post1', 'Dune', 'Ada', 'Hi'), ['t1', 't2']);
    const id = 34437376;
    assert.deepEqual(message, {
      tokens: ['t1', 't2'],
      notification: {
        title: 'New comment',
        body: 'Ada commented on your post about “Dune”: “Hi”',
      },
      android: {
        priority: 'high',
        notification: { channelId: 'friends', tag: `bm-${id}`, icon: 'ic_notification' },
      },
      apns: {
        headers: { 'apns-collapse-id': String(id) },
        payload: { aps: { sound: 'default', 'thread-id': 'comments' } },
      },
      data: {
        kind: 'comments',
        subject: 'post1',
        alertId: String(id),
        route: 'community',
        postId: 'post1',
      },
    });
  });
  test('leaves postId out when the alert is not about a post', () => {
    const message = buildMessage(friendRequestAlert('abc', 'Ada'), ['t1']);
    assert.deepEqual(message.data, {
      kind: 'request',
      subject: 'abc',
      alertId: '249507856',
      route: 'community',
    });
  });
});

describe('isDeadTokenError', () => {
  test('dead token codes', () => {
    assert.ok(isDeadTokenError({ code: 'messaging/registration-token-not-registered' }));
    assert.ok(isDeadTokenError({ code: 'messaging/invalid-registration-token' }));
    assert.ok(
      isDeadTokenError({
        code: 'messaging/invalid-argument',
        message: 'The registration token is not a valid FCM registration token',
      }),
    );
  });
  test('other failures keep the token', () => {
    assert.ok(!isDeadTokenError(undefined));
    assert.ok(!isDeadTokenError({ code: 'messaging/invalid-argument', message: 'bad payload' }));
    assert.ok(!isDeadTokenError({ code: 'messaging/internal-error' }));
    assert.ok(!isDeadTokenError({ code: 'messaging/quota-exceeded' }));
  });
});

describe('recipient decisions', () => {
  test('friend alerts default to on', () => {
    assert.ok(friendAlertsEnabled(undefined));
    assert.ok(friendAlertsEnabled({}));
    assert.ok(friendAlertsEnabled({ values: {} }));
    assert.ok(friendAlertsEnabled({ values: { friend_alerts: true } }));
    assert.ok(!friendAlertsEnabled({ values: { friend_alerts: false } }));
  });
  test('blocked actor or alerts off means no push', () => {
    assert.ok(shouldNotify({ settings: undefined, blockedActor: false }));
    assert.ok(!shouldNotify({ settings: undefined, blockedActor: true }));
    assert.ok(
      !shouldNotify({ settings: { values: { friend_alerts: false } }, blockedActor: false }),
    );
  });

  const base = {
    postId: 'p1',
    postAuthorUid: 'author',
    postTitle: 'Dune',
    commenterUid: 'ada',
    commenterName: 'Ada',
    text: 'Hi',
    parentId: '',
    parentAuthorUid: undefined,
  };
  const who = (input) => commentRecipients(input).map((r) => `${r.uid}:${r.alert.kind}`);

  test('top-level comment notifies the post author', () => {
    assert.deepEqual(who(base), ['author:comments']);
  });
  test('own comment on own post notifies nobody', () => {
    assert.deepEqual(who({ ...base, commenterUid: 'author' }), []);
  });
  test('reply notifies post author and parent author', () => {
    assert.deepEqual(who({ ...base, parentId: 'c1', parentAuthorUid: 'bob' }), [
      'author:comments',
      'bob:replies',
    ]);
  });
  test('reply to own comment notifies only the post author', () => {
    assert.deepEqual(who({ ...base, parentId: 'c1', parentAuthorUid: 'ada' }), ['author:comments']);
  });
  test('reply to the post author notifies them once', () => {
    assert.deepEqual(who({ ...base, parentId: 'c1', parentAuthorUid: 'author' }), [
      'author:comments',
    ]);
  });
  test('post author replying to someone notifies only that reader', () => {
    assert.deepEqual(
      who({ ...base, commenterUid: 'author', parentId: 'c1', parentAuthorUid: 'bob' }),
      ['bob:replies'],
    );
  });
  test('missing post author still notifies the parent author', () => {
    assert.deepEqual(
      who({ ...base, postAuthorUid: undefined, parentId: 'c1', parentAuthorUid: 'bob' }),
      ['bob:replies'],
    );
  });
});
