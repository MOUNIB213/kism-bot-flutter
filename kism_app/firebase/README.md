# Firestore — القواعد والفهارس والاختبارات (3AM3 v4)

## نموذج الثقة

- **الرفض الافتراضي.** لا وصول إطلاقاً للمستخدمين غير المصادق عليهم،
  وكل ما هو غير مذكور في `firestore.rules` مرفوض.
- **العملاء يقرأون الإسقاط فقط.** كل الكتابات الحسّاسة تتم من
  **الخادم فقط** عبر Firebase Admin SDK (service account) الذي
  يتجاوز هذه القواعد — لذلك تظهر في القواعد كـ `allow ...: if false`.
- **الكتابات الوحيدة المسموحة من العميل** هي المحتوى الذي ينتجه
  المستخدم نفسه: حقول ملفه الشخصي المحدودة، ربط هويته في تلغرام،
  محادثاته ورسائله، وإشعار يرسله للأدمن عن ملف.
- **لا حذف لبيانات جوهرية من العميل إطلاقاً**، ولا تصعيد أدوار:
  حقل `role` لا يمكن للعميل كتابته أبداً.

## ما هو خادمٌ فقط (server-only) ولماذا

| المجموعة | الكتابة من العميل | السبب |
|---|---|---|
| `users` — `role` / `status` | ممنوعة | منع التصعيد الذاتي للأدمن والقبول الذاتي؛ القبول/الرفض/الحظر وتغيير الدور تتم عبر نقاط نهاية الخادم |
| `grades` | ممنوعة كلها | النقاط بيانات حسّاسة؛ حتى الأساتذة ينشرونها عبر الخادم |
| `announcements` | ممنوعة كلها | النشر عبر الخادم |
| `teachers` | ممنوعة كلها | بما فيها مزامنة الأستاذ لذاته (`syncSelfTeacher`) — تتم عبر الخادم |
| `streams` | ممنوعة كلها | إدارة الشعب والمواد عبر الخادم |
| `classFiles` | ممنوعة كلها | إنشاء مستندات الملفات يتم عبر البوت/الخادم |
| `config` | ممنوعة كلها | إعدادات القنوات لا يكتبها أي عميل إطلاقاً |

## ما يُسمح به من العميل

- `users`: إنشاء ملفه بدور `student` وحالة `pending` ثابتين
  (مع تحقق من الأنواع)، وتحديث `realName` / `stream` / `subject` فقط.
- `identities`: إنشاء/تحديث ربط تلغرام عندما يكون `firebaseUid`
  هو معرّف المتصل. **القراءة** مسموحة لأي مستخدم مصادق عليه:
  بدء محادثة مع أستاذ يتطلب قراءة `identities/tg_<id>` لمعرفة
  `firebaseUid` الخاص به، والمستند لا يحمل بيانات حسّاسة
  (telegramId + firebaseUid + الاسم الظاهر فقط).
- `chats` / `messages`: المشاركون فقط؛ إنشاء محادثة ثنائية فقط،
  وإرسال رسائل باسم المرسل نفسه، وتحديث `readBy` فقط.
- `fileNotifications`: الإنشاء من المُرسل نفسه (`fromUid == uid`،
  `type` من `request`/`report`، `read == false`)؛ القراءة للأدمن
  أو المُرسل؛ تحديث `read` للأدمن فقط.
- القراءة: `users` للمالك فقط (شاشات الأدمن وقوائم التلاميذ تمر
  عبر نقاط نهاية الخادم)؛ `grades` لصاحبها أو الأستاذ الذي رفعها
  أو الأدمن؛ `announcements` ضمن نطاق القارئ (عام `all` أو شعبته
  أو كاتبه أو أدمن)؛ `streams` / `teachers` / `classFiles` /
  `config` لأي مستخدم مصادق عليه.

## الفهارس (`firestore.indexes.json`)

لا توجد فهارس مركّبة — عمداً. التطبيق يستخدم استعلامات
حقل-واحد فقط (`where` على حقل واحد، بلا `orderBy`) ويرتّب
في الذاكرة (انظر خدمات `lib/services/`):

- `users` حيث `status == 'pending'` و `email == ...`
- `chats` حيث `participantUids arrayContains uid`
- `grades` حيث `studentUid ==` / `teacherUid ==`
- `teachers` حيث `firebaseUid ==` / `telegramId ==`
- `fileNotifications` حيث `read == false`
- `streams` حيث `name ==`

الفهارس أحادية الحقل تُنشأ تلقائياً من Firestore.
TODO: إذا أضاف الخادم (backend) استعلامات بـ `orderBy` أو
استعلامات مركّبة، تُضاف فهارسها هنا أو من وحدة تحكم Firebase.

## تشغيل اختبارات القواعد

المتطلبات: Node.js، و Java 21+ (المحاكي يحتاجها)، و
`firebase-tools` + `@firebase/rules-unit-testing`.

```bash
# من جذر المشروع (أو أي مجلد عمل):
npm install -g firebase-tools            # أو npx firebase-tools
cd kism_app/firebase
npm install --no-save @firebase/rules-unit-testing

# نافذة 1 — شغّل محاكي Firestore (يحمّل firestore.rules تلقائياً):
firebase emulators:start --only firestore --project demo-kism-rules

# نافذة 2 — شغّل الاختبارات (30 اختباراً):
FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 node --test test/rules.test.js
```

تغطي الاختبارات (`test/rules.test.js`): رفض غير المصادق عليه
كلياً، منع التلميذ من تعيين دوره أدمن أو تغيير حالته أو إنشاء
ملف بدور أدمن/حالة `ok`، منع قراءة ملفات ونقاط تلميذ آخر،
قراءة التلميذ لنقاطه، منع الأستاذ من كتابة النقاط، منع غير
المشارك من قراءة محادثة ورسائلها وإرسال رسالة إليها، منع كتابة
الإعلانات من العميل (حتى الأستاذ)، نطاق الإعلانات حسب الشعبة،
منع كتابة `config` حتى من أدمن العميل، وإشعارات الملفات
(الإنشاء من المُرسل، منع الانتحال، منع الحذف).

## حالة التحقق في هذا الجهاز (VM) — اقرأ قبل الاعتماد على الاختبارات

**اختبارات المحاكي لم تُشغَّل هنا — وهي غير موثّقة (UNVERIFIED).**
ما حدث بالضبط:

1. لا Java على PATH ولا `firebase-tools` مثبّت. ثُبّت
   `firebase-tools` + `@firebase/rules-unit-testing` في
   `~/kism-rules-test` (وليس في `/tmp/kism-rules-test` كما خُطط
   أولاً، لأن `/tmp` tmpfs بحجم 512M امتلأ أثناء التثبيت).
2. نُزّل Temurin JRE 21 (المحاكي يرفض Java 17: «requires Java 21+»).
3. المحاكي بدأ بنجاح (`All emulators ready!`، المنفذ 8080) وحمّل
   `firestore.rules`، **لكن مستوى البيانات فيه معطّل في هذه البيئة**:
   كل طلب فعلي يرجع `503 {"error":{"code":503,"message":"Network
   closed for unknown reason","status":"UNAVAILABLE"}}` — جرّبناه
   على `GET` لمستند، و `PUT :securityRules` (حتى بقواعد بدائية)،
   وعلى Admin SDK عبر gRPC (تعليق ثم `Connection reset` في سجل
   المحاكي). الجذر `/` يرجع 200 فقط. لذلك:
   - `initializeTestEnvironment` في `@firebase/rules-unit-testing`
     يفشل في `before` (يفشل تحميل القواعد عبر `:securityRules`)،
     وكل الاختبارات الـ 30 تفشل في الخطاف نفسه — لا علاقة لهذا
     بمحتوى القواعد.
   - بديل REST + JWT المصنوعة يدوياً فشل بالسبب نفسه (503).

**ما تم التحقق منه فعلاً بدلاً من المحاكي:**

- **مترجم قواعد Firestore الحقيقي** (من jar المحاكي نفسه،
  `FirebaseRulesProtoCompiler.createStandalone().compile`) على
  `firestore.rules`: ‏`issues: 0`، ‏`hasCompilationError: false`،
  ‏`COMPILATION SUCCEEDED`. والتحكم السلبي يعمل: ملف قواعد
  مكسور الأقواس يرجع خطأي ERROR و `hasCompilationError: true`،
  واستدعاء دالة غير معرّفة يرجع تحذير `Invalid function name`.
  بهذا اكتُشف وأُصلح خطأ حقيقي: لغة القواعد تمنع المعامل الثلاثي
  `?:` (كان في `callerStream()`، أُعيدت كتابته بلا ثلاثي).
  سكربت التشغيل: `~/kism-rules-test/compile/CompileRules.java`
  (يحتاج JDK 21 و jar المحاكي في `~/.cache/firebase/emulators/`).
- **فحص بنيوي** (`~/kism-rules-test/validate-rules.js`): توازن
  الأقواس، `rules_version = '2'`، 32 جملة `allow` كلها بشروط،
  لا `allow ...: if true` ولا `allow` عارٍ ولا `read,write`
  شامل، كل الدوال المستدعاة معرّفة، وكل المجموعات الـ 11 لها
  `match` — كلها PASS.
- **`flutter analyze --no-fatal-infos`** في `kism_app`: ‏0 أخطاء
  و 0 تحذيرات (29 معلومة `info` فقط عن `deprecated_member_use`
  موجودة مسبقاً في الاختبارات).
- **مطابقة يدوية** لكل استعلام/كتابة في
  `firestore_data_service.dart` و `firestore_content_service.dart`
  و `file_notifications_service.dart` و `firebase_auth_service.dart`
  مقابل القواعد (انظر جدول «ما يُسمح به» أعلاه).

**هذا ليس بديلاً عن اختبارات المحاكي.** التحقق البنيوي
والمترجم يثبتان أن القواعد سليمة نحوياً ودلالياً، لكنهما لا
يثبتان سلوك القبول/الرفض لكل سيناريو. يجب تشغيل
`test/rules.test.js` ضد المحاكي على جهاز يعمل فيه المحاكي
(أو في CI) قبل نشر هذه القواعد.
