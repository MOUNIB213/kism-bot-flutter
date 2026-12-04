# 3AM3 — نظام التصميم (Redesign v2.0)

المصدر: مكتبة **UI/UX Pro Max** v2.15.0 (`/tmp/ui-ux-pro-max-skill`)
— أمر البحث: `education class management app Arabic RTL modern --design-system`
— الملف الرئيسي المولّد: `design-system/3am3/MASTER.md` + `design-system/3am3/tokens.json`

## 1. الستايل المختار: Claymorphism

- **السجل:** `styles.csv` الصف 9 — Style ID: `claymorphism` — الحالة: `active`
- **الوصف:** Soft 3D, chunky, playful, toy-like, bubbly — حدود سميكة (3-4px)،
  ظلال مزدوجة (داخلي + خارجي)، زوايا مستديرة 16-24px، ضغطة ناعمة 200ms ease-out،
  ارتداد ناعم `cubic-bezier(0.34, 1.56)`.
- **مناسب لـ:** تطبيقات تعليمية (Educational apps) — وهذا بالضبط نوع 3AM3.
- **RTL:** `rtl_level: full` — آمن تماماً للعربية RTL دون إعادة عمل اتجاهية.
- **ملاحظة:** بحث الستايل `--domain style --rtl=full` عن "education dashboard" /
  "dashboard" أعاد 0 نتائج (أُعيدت المحاولة مرة واحدة كما تنص المهارة)؛
  الاعتماد هنا على سجل Claymorphism نفسه الذي يصرّح بـ `rtl_level: full`.

## 2. لوحة الألوان: "Educational App"

- **السجل:** `colors.csv` الصف 9 — "Playful indigo + energetic orange".

| الدور | فاتح | داكن (مشتق من نفس الدرجات) |
|---|---|---|
| Primary | `#4F46E5` | `#818CF8` |
| Secondary | `#818CF8` | `#818CF8` |
| Accent / CTA | `#EA580C` | `#FB923C` |
| Background | `#EEF2FF` | `#12102B` |
| Foreground | `#1E1B4B` | `#EEF2FF` |
| Card | `#FFFFFF` | `#221E4E` |
| Muted | `#EBEEF8` | `#262154` |
| Muted Foreground | `#475569` | `#A5B4FC` |
| Border | `#C7D2FE` | `#3730A3` |
| Destructive | `#DC2626` | `#F87171` |
| Success | `#10B981` | `#34D399` |
| Warning | `#F59E0B` | `#FBBF24` |

- **انحراف موثّق:** المهارة تدرج "Dark modes" ضمن الـ Anti-Patterns لهذا
  الستايل، لكن التطبيق يحتفظ بالوضعين الفاتح/الداكن بطلب صريح من المالك،
  لذلك اشتُق الوضع الداكن من نفس الدرجات بدل إلغائه.

## 3. الخطوط (استبدال موثّق)

- **ما أعادته المهارة:** Baloo 2 (عناوين) + Comic Neue (نصوص) — وهما خطان
  لاتينيان **بلا حروف عربية إطلاقاً**، فلا يصلحان لتطبيق عربي.
- **الاستبدال من نفس كتالوج المهارة (`google-fonts.csv`):**
  - **العناوين: Baloo Bhaijaan 2** — النسخة العربية من Baloo 2 (نفس المصمم،
    `arabic | latin`، أوزان 400-800) — تحافظ على روح الستايل المرح.
  - **النصوص: Cairo** — Sans عربي حديث نظيف (`arabic | latin`، أوزان 200-1000،
    شعبية 59 في الكتالوج) — مقروء وواضح للواجهة.
- التطبيق يستخدم `google_fonts` (موجود أصلاً في pubspec) — لا خطوط مضمّنة.

## 4. رموز المكونات (Tokens)

- **نصف القطر:** بطاقة 24، زر 20، حقل 16، شريحة 999 (حبة)، ورقة سفلية 28.
- **الظلال:** ظل خارجي ملوّن (primary بشفافية 0.12، blur 20، إزاحة 0/8)
  + إبراز علوي أبيض — في الداكن: أسود 0.45 + أبيض 0.06.
- **التدرجات:** زر أساسي `#6366F1 ← #4F46E5`، زر برتقالي `#FB923C ← #EA580C`،
  بطاقة الترحيب `#4F46E5 ← #7C3AED ← #EA580C`.
- **الحركة:** ضغطة 200ms ease-out / easeOutBack، دخول متدرج 55ms بين العناصر،
  انتقال صفحات Fade + Slide (0.04) بـ 450ms — واحترام `disableAnimations`
  (تقليل الحركة) في مكوّن `Entrance`.
- **قواعد UX المطبقة (من أولويات المهارة):** حد أدنى للمس 44px، تباين 4.5:1،
  حالات تركيز مرئية، لا إيموجي كأيقونات (أيقونات Material Rounded فقط)،
  رسائل الخطأ قرب الحقل، تنقّل سفلي ≤ 5 وجهات.

## 5. ما تغيّر وما لم يتغيّر

**تغيّر كلياً:** `lib/main.dart`، `lib/theme/app_theme.dart` (جديد)،
`lib/widgets/clay_widgets.dart` (جديد)، `lib/screens/splash_screen.dart` (جديد)،
`lib/screens/login_screen.dart`، `lib/screens/dashboard_screens.dart`،
الاسم الظاهر (3AM3)، اللوغو، الـ applicationId، التوقيع، `pubspec.yaml`
(الإصدار 2.0.0+2 + الأصول)، ملف workflow.

**لم يتغيّر إطلاقاً (مجمّد):** `lib/services/api_service.dart` و
`lib/config/api_config.dart` — نفس الـ baseUrl
(`https://kism-bot-flutter.onrender.com`)، نفس الـ endpoints والتواقيع
والـ headers والـ timeout — وملفات البوت (`kism.bot`، `requirements.txt`،
`render.yaml`). تحقّق عبر `git diff` فارغ عليهما.

**السلوك المحفوظ:** دخول تلغرام (طلب + polling كل ثانيتين + رمز 6 أرقام)،
إدخال الاسم الحقيقي، النقاط والتصحيح، الملفات، الأساتذة، التلاميذ،
الإعلانات، الإدارة، تبديل فاتح/داكن، كل رسائل الخطأ العربية.
