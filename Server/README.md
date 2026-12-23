# MOATH Save Companion Server

سيرفر Backend مستقل وخفيف (FastAPI) قابل للنشر عبر GitHub على مزود استضافة حقيقي مثل **Render** أو **Railway** أو **Fly.io**، ومصمّم للربط الاختياري مع تطبيق iOS (`MOATH Save Editor`) دون تعطيل التحرير المحلي أو استبدال الملفات الأصلية تلقائيًا.

> **تنبيه مهم حول التراخيص:** إذا قررت لاحقًا دمج أي ملفات من مشروع **Save Garage** الأصلي (`https://github.com/NotHGM/save-garage`) داخل محوّل `SaveEngineAdapter`، يجب الالتزام برخصة **GPLv3** وشروط القسم 7 الإضافية (الاحتفاظ بملف `NOTICE`، وذكر الإسناد الكامل، وتوضيح أنها نسخة معدّلة غير رسمية، واستخدام اسم وشعار مختلفين، وعدم تضمين أصول ألعاب محمية). راجع ملف `NOTICE`.

## التشغيل المحلي (Local Run)

```bash
cd Server
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env
uvicorn app.main:app --reload --port 8000
```

ثم افتح:
- Health Check: `http://127.0.0.1:8000/health`
- Interactive Docs (Swagger): `http://127.0.0.1:8000/docs`

## تشغيل الاختبارات الآلية

```bash
python3 -m unittest discover -s Tests -v
```

## التشغيل عبر Docker

```bash
cd Server
cp .env.example .env
docker compose up --build
```

## النشر من GitHub (مثال: Render)

> GitHub Pages و GitHub Actions **ليستا** سيرفر Backend دائمًا؛ يُستخدم GitHub لحفظ الكود وتشغيل الاختبارات (CI)، ويتم تشغيل الـ Container فعليًا على مزود استضافة.

1. ادفع هذه الملفات إلى فرع جديد مثل `feat/save-garage-server` (دون المساس بفرع `ios-port/save-garage-integration` المستقر).
2. اربط المستودع في لوحة **Render** واختر Blueprint باستخدام `Server/render.yaml`.
3. اضبط المتغير السري `SAVE_SERVER_API_KEY` داخل لوحة الاستضافة (لا تضع أي مفتاح أو كلمة مرور في GitHub).
4. تحقّق من صحة الخدمة عبر `GET https://<your-app>.onrender.com/health`.

## Xbox Connected Storage

لا يمنح تشغيل السيرفر أي صلاحية تلقائية للوصول إلى **Xbox Connected Storage**. وفق وثائق Xbox الرسمية (`docs.xbox.com`)، أدوات مثل `XblConnectedStorage.exe` مخصصة لمطوري الألعاب المعتمدين الذين يملكون صلاحية `Tools Access` في Microsoft Partner Center ومعرّف `SCID` الخاص باللعبة فقط. لذلك يعمل السيرفر بنظام **استيراد/تصدير آمن للملفات** يرفع فيها المستخدم نسخة من الملف بموافقته، دون أي انتحال هوية أو إعادة استخدام Tokens.

## التكامل الاختياري مع تطبيق iOS

أضف `App/Integration/SaveServerClient.swift` إلى هدف التطبيق عند الحاجة:
- ميزة السيرفر **معطّلة افتراضيًا**.
- ترفع نسخة من الملف فقط عند تمرير `userApprovedUpload: true`.
- لا تستبدل الملف الأصلي تلقائيًا، بل ترجع نسخة معدّلة جديدة مع `SHA-256`.
- عند توقف السيرفر أو غياب الإنترنت، يظل التحرير المحلي يعمل دون انقطاع.
