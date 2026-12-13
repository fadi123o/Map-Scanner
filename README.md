# PlanMeter Offline (مقياس المخططات الهندسية أوف لاين)

[![Flutter CI](https://github.com/YOUR_USERNAME/planmeter-offline/actions/workflows/ci.yml/badge.svg)](https://github.com/YOUR_USERNAME/planmeter-offline/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

تطبيق مفتوح المصدر (**Open Source**) يعمل بالكامل دون اتصال بالإنترنت (**100% Offline-First**) لتصوير المخططات الهندسية والعقارية، تصحيح تشوه العدسة والمنظور، تنحيف الخطوط إلى محور بعرض 1 بكسل، حساب مقياس الرسم الحقيقي، واستخراج المسافات والإحداثيات بدقة مستهدفة بين **2 سم و 5 سم**.

---

## المزايا الأساسية (Core Features)

1. **ميزان توازن رقمي حي (Digital Spirit Level)**:
   - دمج قراءات مقياس التسارع (Accelerometer) والجيروسكوب (Gyroscope) باستخدام مرشح تكميلي (Complementary Filter).
   - حساب زاويتي الميلان (**Pitch** و **Roll**) مع إمكانية التصفير المرجعي وقفل زر الالتقاط تلقائياً حتى استقرار الهاتف ضمن نطاق `±0.5°`.
2. **معالجة الصور وتنحيف الخطوط محلياً (Offline OpenCV Pipeline)**:
   - معايرة الكاميرا وإزالة التشوه الشعاعي والمماسي (`undistort`) باستخدام ملف معايرة محلي.
   - عتبة تكيفية (`adaptiveThreshold`) لإزالة الظلال وتفاوت الإضاءة.
   - خوارزمية **Zhang-Suen Skeletonization** لاختزال سماكة الخطوط إلى خط مركزي بعرض `1px`، مع ميزة الالتقاط المغناطيسي (`Snap-to-Skeleton`) لأقرب محور خط عند لمس الشاشة.
3. **المقياس والقياسات المرجعية اليدوية (Scale & Perspective Calibration)**:
   - حساب مبدئي لمقياس الرسم من المسافة بين الكاميرا والمخطط ($D$) والبعد البؤري ($f$).
   - معايرة دقيقة عبر إدخال أطوال مرجعية حقيقية على المخطط أو تحديد 4 زوايا معلومة لتصحيح المنظور (`Homography`).
4. **ربط الإحداثيات واستخراج إحداثيات النقاط (Georeferencing)**:
   - **نقطتان معلومتان**: تحويل هلمرت الثنائي (2D Similarity / Helmert Transform) يحافظ على الزوايا والنسب.
   - **3 نقاط معلومة**: تحويل أفيني (2D Affine Transform) يعالج التمدد أو الانكماش غير المتساوي للورق.
   - **4+ نقاط معلومة**: تحويل منظوري (Homography) مع حساب خطأ الجذر التربيعي المتوسط (**RMS Error**).

---

## هيكلية المشروع (Project Structure)

```text
planmeter_offline/
├── .github/workflows/ci.yml         # بناء تلقائي واختبارات وحدة عبر GitHub Actions
├── lib/
│   ├── main.dart                    # نقطة الدخول والتنقل بين المراحل
│   ├── core/
│   │   ├── sensors/
│   │   │   └── level_sensor_service.dart   # دمج المستشعرات وميزان التوازن
│   │   ├── vision/
│   │   │   └── blueprint_processor.dart    # OpenCV: معايرة، عتبة تكيفية، Zhang-Suen
│   │   └── geometry/
│   │       ├── scale_and_perspective.dart  # مقياس الرسم وتصحيح المنظور
│   │       └── coordinate_mapper.dart      # Helmert (2pt) & Affine (3pt) & RMS
│   └── ui/
│       └── screens/
│           ├── capture_level_screen.dart          # شاشة الكاميرا وميزان الماء
│           └── measurement_workspace_screen.dart  # شاشة القياس واستخراج الإحداثيات
├── test/
│   └── geometry_and_mapper_test.dart # اختبارات دقة التحويلات الهندسية
├── pubspec.yaml
├── LICENSE
└── README.md
```

---

## التشغيل والبناء محلياً (Local Setup)

### المتطلبات
- Flutter SDK (`>= 3.22.0`)
- Dart SDK (`>= 3.4.0`)
- Android Studio / Xcode

### خطوات التشغيل
```bash
git clone https://github.com/YOUR_USERNAME/planmeter-offline.git
cd planmeter-offline
flutter pub get
flutter test
flutter build apk --release
```

> **ملاحظة الخصوصية والعمل أوف لاين**: لا يحتوي التطبيق على أي أذونات أو مكتبات تتطلب اتصالاً بالإنترنت (`INTERNET` permission غير مطلوب في النسخة الإنتاجية). تتم جميع العمليات الحسابية ومعالجة الصور محلياً على وحدة المعالجة الخاصة بالهاتف.
