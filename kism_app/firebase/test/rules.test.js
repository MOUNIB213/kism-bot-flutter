// 3AM3 — Firestore rules tests (ecosystem-v4-rules).
//
// Runs against the Firebase Emulator Suite ONLY. These tests are
// UNVERIFIED in this worktree's VM (no Java, so the Firestore
// emulator cannot start here) — see README.md for the exact
// commands and the honest status.
//
// Runner: node:test (built-in, no jest/mocha needed).
//   FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 \
//     node --test test/rules.test.js
// Start the emulator first:
//   firebase emulators:start --only firestore
//
// The rules file under test is ../firestore.rules (loaded from disk
// by initializeTestEnvironment, so edits to the rules are picked
// up by re-running the tests — no rebuild step).

'use strict';

const { test, before, after } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const {
  initializeTestEnvironment,
  assertSucceeds,
  assertFails,
} = require('@firebase/rules-unit-testing');

const PROJECT_ID = 'demo-kism-rules';
const RULES_PATH =
  process.env.KISM_RULES_PATH ||
  path.join(__dirname, '..', 'firestore.rules');

let testEnv;

// --- Seed data ---------------------------------------------------------
// Seeded with rules DISABLED (admin context), so the seed itself
// never depends on the rules being tested.
async function seed() {
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();

    // Users: an admin, a teacher, two students.
    await db.doc('users/admin1').set({
      uid: 'admin1',
      email: 'admin@example.com',
      realName: 'الأدمن',
      role: 'admin',
      stream: '',
      subject: '',
      status: 'ok',
      provider: 'email',
      telegramId: null,
    });
    await db.doc('users/teacher1').set({
      uid: 'teacher1',
      email: 'teacher@example.com',
      realName: 'الأستاذ',
      role: 'teacher',
      stream: 'علوم تجريبية',
      subject: 'رياضيات',
      status: 'ok',
      provider: 'email',
      telegramId: null,
    });
    await db.doc('users/student1').set({
      uid: 'student1',
      email: 's1@example.com',
      realName: 'تلميذ 1',
      role: 'student',
      stream: 'علوم تجريبية',
      subject: '',
      status: 'ok',
      provider: 'email',
      telegramId: null,
    });
    await db.doc('users/student2').set({
      uid: 'student2',
      email: 's2@example.com',
      realName: 'تلميذ 2',
      role: 'student',
      stream: 'آداب وفلسفة',
      subject: '',
      status: 'ok',
      provider: 'email',
      telegramId: null,
    });

    // One grade per student, posted by teacher1.
    await db.doc('grades/grade1').set({
      studentUid: 'student1',
      studentName: 'تلميذ 1',
      subject: 'رياضيات',
      stream: 'علوم تجريبية',
      examTitle: 'فرض 1',
      score: 15,
      teacherUid: 'teacher1',
      teacherName: 'الأستاذ',
      correctionBotFileId: null,
      correctionFileName: null,
    });
    await db.doc('grades/grade2').set({
      studentUid: 'student2',
      studentName: 'تلميذ 2',
      subject: 'رياضيات',
      stream: 'آداب وفلسفة',
      examTitle: 'فرض 1',
      score: 12,
      teacherUid: 'teacher1',
      teacherName: 'الأستاذ',
      correctionBotFileId: null,
      correctionFileName: null,
    });

    // Announcements: one public, one for student1's stream only.
    await db.doc('announcements/annAll').set({
      title: 'عام',
      body: 'للجميع',
      authorUid: 'teacher1',
      authorName: 'الأستاذ',
      target: 'all',
      stream: null,
    });
    await db.doc('announcements/annSci').set({
      title: 'علوم فقط',
      body: 'لشعبة العلوم',
      authorUid: 'teacher1',
      authorName: 'الأستاذ',
      target: 'علوم تجريبية',
      stream: 'علوم تجريبية',
    });

    // A chat between student1 and teacher1, with one message.
    await db.doc('chats/chat_student1_teacher1').set({
      participantUids: ['student1', 'teacher1'],
      participantKeys: ['student1', 'teacher1'],
      participantNames: { student1: 'تلميذ 1', teacher1: 'الأستاذ' },
      lastMessage: 'مرحبا',
      lastMessageAt: new Date(),
      updatedAt: new Date(),
    });
    await db.doc('chats/chat_student1_teacher1/messages/m1').set({
      senderUid: 'student1',
      senderName: 'تلميذ 1',
      text: 'مرحبا',
      createdAt: new Date(),
      readBy: ['student1'],
    });

    // Config + one file notification from student1.
    await db.doc('config/channels').set({
      publicTitle: 'القناة العامة',
      publicInvite: 'https://t.me/example',
      teachersTitle: 'قناة الأساتذة',
      teachersInvite: 'https://t.me/example2',
    });
    await db.doc('fileNotifications/notif1').set({
      fileId: 'file1',
      fileTitle: 'ملخص الدرس',
      fromUid: 'student1',
      fromName: 'تلميذ 1',
      type: 'request',
      message: 'أحتاج هذا الملف',
      createdAt: new Date(),
      read: false,
    });
  });
}

before(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: PROJECT_ID,
    firestore: { rules: fs.readFileSync(RULES_PATH, 'utf8') },
  });
  await seed();
});

after(async () => {
  if (testEnv) await testEnv.cleanup();
});

function authed(uid) {
  return testEnv.authenticatedContext(uid).firestore();
}
function unauthed() {
  return testEnv.unauthenticatedContext().firestore();
}

// --- 1. Unauthenticated: nothing at all --------------------------------
test('unauthenticated read of users is denied', async () => {
  await assertFails(unauthed().doc('users/student1').get());
});

test('unauthenticated read of grades is denied', async () => {
  await assertFails(unauthed().doc('grades/grade1').get());
});

test('unauthenticated read of config is denied', async () => {
  await assertFails(unauthed().doc('config/channels').get());
});

test('unauthenticated write of an announcement is denied', async () => {
  await assertFails(
    unauthed()
      .collection('announcements')
      .add({
        title: 'x',
        body: 'y',
        authorUid: 'nobody',
        authorName: 'nobody',
        target: 'all',
        stream: null,
      }),
  );
});

// --- 2. users: no self-admin, no role/status escalation ----------------
test('student cannot set own role to admin', async () => {
  const db = authed('student1');
  await assertFails(db.doc('users/student1').update({ role: 'admin' }));
});

test('student cannot change own status', async () => {
  const db = authed('student1');
  await assertFails(db.doc('users/student1').update({ status: 'banned' }));
});

test('student cannot create own profile with role admin', async () => {
  const db = authed('student1');
  await assertFails(
    db.doc('users/student1').set({
      uid: 'student1',
      email: 's1@example.com',
      realName: 'تلميذ 1',
      role: 'admin',
      stream: 'علوم تجريبية',
      subject: '',
      status: 'pending',
      provider: 'email',
      telegramId: null,
    }),
  );
});

test('student cannot create own profile with status ok (no self-approval)', async () => {
  const db = authed('student1');
  await assertFails(
    db.doc('users/student1').set({
      uid: 'student1',
      email: 's1@example.com',
      realName: 'تلميذ 1',
      role: 'student',
      stream: 'علوم تجريبية',
      subject: '',
      status: 'ok',
      provider: 'email',
      telegramId: null,
    }),
  );
});

test('student cannot read another user profile', async () => {
  const db = authed('student1');
  await assertFails(db.doc('users/student2').get());
});

test('student can read own profile', async () => {
  const db = authed('student1');
  await assertSucceeds(db.doc('users/student1').get());
});

test('student can update own realName only', async () => {
  const db = authed('student1');
  await assertSucceeds(
    db.doc('users/student1').update({ realName: 'تلميذ واحد' }),
  );
});

// --- 3. grades: server-only writes, own reads only --------------------
test('student cannot write/edit a grade', async () => {
  const db = authed('student1');
  await assertFails(db.doc('grades/grade1').update({ score: 20 }));
  await assertFails(
    db.collection('grades').add({
      studentUid: 'student1',
      studentName: 'تلميذ 1',
      subject: 'رياضيات',
      stream: 'علوم تجريبية',
      examTitle: 'فرض 2',
      score: 20,
      teacherUid: 'student1',
      teacherName: 'تلميذ 1',
    }),
  );
});

test('teacher cannot write grades (server-only)', async () => {
  const db = authed('teacher1');
  await assertFails(
    db.collection('grades').add({
      studentUid: 'student1',
      studentName: 'تلميذ 1',
      subject: 'رياضيات',
      stream: 'علوم تجريبية',
      examTitle: 'فرض 2',
      score: 18,
      teacherUid: 'teacher1',
      teacherName: 'الأستاذ',
    }),
  );
  await assertFails(db.doc('grades/grade1').delete());
});

test('student cannot read another student grades', async () => {
  const db = authed('student1');
  await assertFails(db.doc('grades/grade2').get());
});

test('student can read own grades', async () => {
  const db = authed('student1');
  await assertSucceeds(db.doc('grades/grade1').get());
});

test('teacher can read grades they posted', async () => {
  const db = authed('teacher1');
  await assertSucceeds(db.doc('grades/grade1').get());
});

// --- 4. chats/messages: participants only ------------------------------
test('non-participant cannot read a chat', async () => {
  const db = authed('student2');
  await assertFails(db.doc('chats/chat_student1_teacher1').get());
});

test('non-participant cannot read chat messages', async () => {
  const db = authed('student2');
  await assertFails(
    db.doc('chats/chat_student1_teacher1/messages/m1').get(),
  );
});

test('non-participant cannot send a message to the chat', async () => {
  const db = authed('student2');
  await assertFails(
    db.collection('chats/chat_student1_teacher1/messages').add({
      senderUid: 'student2',
      senderName: 'تلميذ 2',
      text: 'اقتحام',
      createdAt: new Date(),
      readBy: ['student2'],
    }),
  );
});

test('participant can send a message', async () => {
  const db = authed('student1');
  await assertSucceeds(
    db.collection('chats/chat_student1_teacher1/messages').add({
      senderUid: 'student1',
      senderName: 'تلميذ 1',
      text: 'رسالة شرعية',
      createdAt: new Date(),
      readBy: ['student1'],
    }),
  );
});

// --- 5. announcements / config: client writes denied -------------------
test('unauthenticated cannot write announcements', async () => {
  await assertFails(
    unauthed()
      .collection('announcements')
      .add({
        title: 'x',
        body: 'y',
        authorUid: 'nobody',
        authorName: 'nobody',
        target: 'all',
        stream: null,
      }),
  );
});

test('teacher cannot write announcements (server-only)', async () => {
  const db = authed('teacher1');
  await assertFails(
    db.collection('announcements').add({
      title: 'x',
      body: 'y',
      authorUid: 'teacher1',
      authorName: 'الأستاذ',
      target: 'all',
      stream: null,
    }),
  );
});

test('student can read a public announcement', async () => {
  const db = authed('student1');
  await assertSucceeds(db.doc('announcements/annAll').get());
});

test('student in another stream cannot read a stream-scoped announcement', async () => {
  const db = authed('student2'); // stream: آداب وفلسفة
  await assertFails(db.doc('announcements/annSci').get());
});

test('config write denied for clients (even admin via client)', async () => {
  const db = authed('admin1');
  await assertFails(
    db.doc('config/channels').set({
      publicTitle: 'مخترق',
      publicInvite: 'https://t.me/evil',
      teachersTitle: 'x',
      teachersInvite: 'https://t.me/evil',
    }),
  );
});

test('config read allowed for authenticated users', async () => {
  const db = authed('student1');
  await assertSucceeds(db.doc('config/channels').get());
});

// --- 6. fileNotifications ------------------------------------------------
test('sender can create a notification for the admin', async () => {
  const db = authed('student2');
  await assertSucceeds(
    db.collection('fileNotifications').add({
      fileId: 'file9',
      fileTitle: 'ملف ما',
      fromUid: 'student2',
      fromName: 'تلميذ 2',
      type: 'report',
      message: 'رابط معطل',
      createdAt: new Date(),
      read: false,
    }),
  );
});

test('sender cannot create a notification pretending to be someone else', async () => {
  const db = authed('student2');
  await assertFails(
    db.collection('fileNotifications').add({
      fileId: 'file9',
      fileTitle: 'ملف ما',
      fromUid: 'student1',
      fromName: 'تلميذ 1',
      type: 'report',
      message: 'انتحال',
      createdAt: new Date(),
      read: false,
    }),
  );
});

test('student cannot read another student notification', async () => {
  const db = authed('student2');
  await assertFails(db.doc('fileNotifications/notif1').get());
});

test('notification delete is denied for everyone', async () => {
  const db = authed('admin1');
  await assertFails(db.doc('fileNotifications/notif1').delete());
});
