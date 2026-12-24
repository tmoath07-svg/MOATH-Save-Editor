# دليل تركيب محرك Save Garage الأصلي (Mounting Guide)

يوضّح هذا الدليل الملفات الناقصة المطلوبة لربط محرك **Save Garage** الأصلي داخل **MOATH Save Companion Server** دون كسر السيرفر أو تطبيق iOS.

## 1. الملفات الناقصة المطلوبة قبل الاختبار الحقيقي

1. **مجلد مصدر المحرك الأصلي** من الإصدار الرسمي `https://github.com/NotHGM/save-garage/releases`:
   - `SaveGarage/engine/` (بالأخص الوحدات المحمولة: `platforms.py`, `xboxsave.py`, `vehicleshare.py`, `outfitshare.py`).
   - `SaveGarage/NOTICE` و`SaveGarage/LICENSE` (إلزامي للامتثال لرخصة **GPLv3 Section 7**).
   - `SaveGarage/requirements.txt` (تم توثيقه مسبقًا في `Server/requirements-save-garage.txt`).
2. **ملف Save تجريبي حقيقي ومتوافق** (مفكوك التشفير، مثل `SARC0004` أو Xbox slot تملكه ولا يحتوي بيانات حساسة) لتنفيذ اختبار القراءة ← التعديل ← التصدير ← إعادة التحقق.
3. **نقطة التكامل داخل مشروع iOS** (`MOATH-Save-Editor`) لإضافة `App/Integration/SaveServerClient.swift` وإعداد مفتاح تشغيل/إيقاف وضع السيرفر داخل الواجهة دون استبدال المحرك المحلي.

## 2. أجزاء يجب عدم نقلها إلى السيرفر السحابي

- خادم نقل بيانات PS5 المحلي (يستخدم المنافذ `1004–1006` على نفس الشبكة المنزلية).
- جسر تطبيق Xbox على Windows (`engine/xbox_cloud/native_bridge.py`).
- أي بيانات دخول أو Tokens خاصة بـ Xbox Connected Storage أو GarlicSaves.

## 3. خطوات التركيب والتشغيل

```bash
# 1) ضع نسخة المصدر الرسمية داخل SaveGarage/ (أو في أي مسار وحدد SAVE_GARAGE_ENGINE_DIR)
export SAVE_GARAGE_ENGINE_DIR=/path/to/save-garage
export SAVE_GARAGE_FIXTURE_PATH=/path/to/real-save-fixture

# 2) ثبّت اعتماديات المحرك الأصلية الموثّقة
pip install -r Server/requirements.txt -r Server/requirements-save-garage.txt

# 3) افحص حالة المحرك عبر السيرفر (أو عبر Test/Probe)
curl -H "X-API-Key: $SAVE_SERVER_API_KEY" http://127.0.0.1:8000/api/v1/engine/status

# 4) شغّل اختبار التكامل الحقيقي
python3 -m unittest Tests/test_save_garage_integration.py -v
```

بعد ظهور الدوال الفعلية في حقل `discovered_callables` من `/api/v1/engine/status`، يتم ربط دوال القراءة والتعديل داخل محوّل `SaveEngineAdapter` في `Server/app/engine_adapter.py` دون أي تخمين لأسماء الدوال.

## 4. التشغيل عبر Docker مع اعتماديات المحرك

```bash
docker build --build-arg INSTALL_UPSTREAM_DEPS=true -t moath-save-server:with-engine ./Server
docker run -p 8000:8000 \
  -e SAVE_SERVER_API_KEY="$SAVE_SERVER_API_KEY" \
  -e SAVE_GARAGE_ENGINE_DIR=/opt/save-garage \
  -v /path/to/save-garage:/opt/save-garage:ro \
  moath-save-server:with-engine
```
