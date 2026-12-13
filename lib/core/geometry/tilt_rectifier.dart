import 'dart:math' as math;
import '../vision/blueprint_processor.dart';
import 'scale_and_perspective.dart';

/// نتيجة تصحيح ميلان الطاولة/الورقة (المرحلة 3 المتقدمة)
class TiltRectificationResult {
  /// زاوية الميلان المكتشفة حول المحور الأفقي (درجة)
  final double pitchCorrectionDeg;

  /// زاوية الميلان المكتشفة حول المحور الجانبي (درجة)
  final double rollCorrectionDeg;

  /// مصفوفة التحويل المنظوري 3x3 لتعديل الصورة (Row-major)
  final List<double> homography3x3;

  /// المقياس الموحد الدقيق بعد إزالة الميلان (متر/بكسل)
  final double metersPerPixel;

  /// متوسط الخطأ قبل تصحيح الميلان (سم)
  final double rmsErrorBeforeCm;

  /// متوسط الخطأ بعد تصحيح الميلان (سم)
  final double rmsErrorAfterCm;

  const TiltRectificationResult({
    required this.pitchCorrectionDeg,
    required this.rollCorrectionDeg,
    required this.homography3x3,
    required this.metersPerPixel,
    required this.rmsErrorBeforeCm,
    required this.rmsErrorAfterCm,
  });
}

/// مصحح ميلان الطاولة والورقة بالاعتماد على القياسات المرجعية الصحيحة:
/// يحسب مصفوفة المنظور H(alpha, beta) = K * Ry(beta) * Rx(alpha) * K^-1
/// التي تجعل أطوال الخطوط على الصورة تطابق قياساتها الحقيقية بأقل خطأ ممكن.
class TiltRectifier {
  /// تصحيح الميلان تلقائياً من 3 قياسات خطية أو أكثر (مثلاً: ضلع علوي + سفلي + جانبي + قطر)
  static TiltRectificationResult solveFromLineMeasurements({
    required List<ReferenceMeasurement> measurements,
    required int imageWidth,
    required int imageHeight,
    CameraCalibrationData? calibration,
    double maxTiltDeg = 20.0,
  }) {
    if (measurements.length < 3) {
      throw ArgumentError(
        'لتصحيح ميلان الورقة من أطوال الخطوط، يلزم إدخال 3 قياسات مرجعية على الأقل '
        '(يفضل 4 قياسات موزعة على أطراف المخطط).',
      );
    }

    final double fx = calibration != null
        ? calibration.cameraMatrix3x3[0]
        : 1.2 * math.max(imageWidth, imageHeight);
    final double fy = calibration != null
        ? calibration.cameraMatrix3x3[4]
        : fx;
    final double cx = calibration != null
        ? calibration.cameraMatrix3x3[2]
        : imageWidth / 2.0;
    final double cy = calibration != null
        ? calibration.cameraMatrix3x3[5]
        : imageHeight / 2.0;

    // حساب الخطأ المبدئي بدون تصحيح ميلان (alpha=0, beta=0)
    final baselineEval = _evaluateTilt(
      measurements: measurements,
      alphaRad: 0.0,
      betaRad: 0.0,
      fx: fx,
      fy: fy,
      cx: cx,
      cy: cy,
    );

    // 1. بحث شبكي خشن (Coarse Grid Search) لإيجاد أفضل نقطة بداية وتجنب الحلول المحلية
    double bestAlphaDeg = 0.0;
    double bestBetaDeg = 0.0;
    double bestLoss = baselineEval.loss;

    for (double a = -maxTiltDeg; a <= maxTiltDeg; a += 2.0) {
      for (double b = -maxTiltDeg; b <= maxTiltDeg; b += 2.0) {
        final eval = _evaluateTilt(
          measurements: measurements,
          alphaRad: a * math.pi / 180.0,
          betaRad: b * math.pi / 180.0,
          fx: fx,
          fy: fy,
          cx: cx,
          cy: cy,
        );
        if (eval.loss < bestLoss) {
          bestLoss = eval.loss;
          bestAlphaDeg = a;
          bestBetaDeg = b;
        }
      }
    }

    // 2. تنعيم دقيق متدرج (Coordinate Pattern Search) حتى دقة 0.01 درجة
    double stepDeg = 1.0;
    while (stepDeg >= 0.01) {
      bool improved = true;
      while (improved) {
        improved = false;
        for (final da in [-stepDeg, 0.0, stepDeg]) {
          for (final db in [-stepDeg, 0.0, stepDeg]) {
            if (da == 0.0 && db == 0.0) continue;
            final candA = (bestAlphaDeg + da).clamp(-maxTiltDeg, maxTiltDeg);
            final candB = (bestBetaDeg + db).clamp(-maxTiltDeg, maxTiltDeg);
            final eval = _evaluateTilt(
              measurements: measurements,
              alphaRad: candA * math.pi / 180.0,
              betaRad: candB * math.pi / 180.0,
              fx: fx,
              fy: fy,
              cx: cx,
              cy: cy,
            );
            if (eval.loss < bestLoss - 1e-12) {
              bestLoss = eval.loss;
              bestAlphaDeg = candA;
              bestBetaDeg = candB;
              improved = true;
            }
          }
        }
      }
      stepDeg *= 0.5;
    }

    final alphaRad = bestAlphaDeg * math.pi / 180.0;
    final betaRad = bestBetaDeg * math.pi / 180.0;
    final finalEval = _evaluateTilt(
      measurements: measurements,
      alphaRad: alphaRad,
      betaRad: betaRad,
      fx: fx,
      fy: fy,
      cx: cx,
      cy: cy,
    );

    // بناء مصفوفة التحويل النهائية مع إزاحة لإبقاء الصورة داخل الإطار الموجب
    final rawH = _buildTiltHomography(alphaRad, betaRad, fx, fy, cx, cy);
    final shiftedH = _normalizeHomographyToPositiveBounds(
      rawH,
      imageWidth,
      imageHeight,
    );

    return TiltRectificationResult(
      pitchCorrectionDeg: bestAlphaDeg,
      rollCorrectionDeg: bestBetaDeg,
      homography3x3: shiftedH,
      metersPerPixel: finalEval.scale,
      rmsErrorBeforeCm: math.sqrt(baselineEval.loss / measurements.length) * 100.0,
      rmsErrorAfterCm: math.sqrt(finalEval.loss / measurements.length) * 100.0,
    );
  }

  static ({double loss, double scale}) _evaluateTilt({
    required List<ReferenceMeasurement> measurements,
    required double alphaRad,
    required double betaRad,
    required double fx,
    required double fy,
    required double cx,
    required double cy,
  }) {
    final h = _buildTiltHomography(alphaRad, betaRad, fx, fy, cx, cy);

    final distsPx = <double>[];
    double sumLD = 0.0;
    double sumDD = 0.0;

    for (final m in measurements) {
      final p1 = _applyHomography(h, m.p1Px);
      final p2 = _applyHomography(h, m.p2Px);
      final d = p1.distanceTo(p2);
      distsPx.add(d);
      sumLD += m.realLengthMeters * d;
      sumDD += d * d;
    }

    if (sumDD < 1e-12) {
      return (loss: double.infinity, scale: 1.0);
    }

    final s = sumLD / sumDD;
    double loss = 0.0;
    for (int i = 0; i < measurements.length; i++) {
      final err = s * distsPx[i] - measurements[i].realLengthMeters;
      loss += err * err;
    }
    return (loss: loss, scale: s);
  }

  /// H = K * Ry(beta) * Rx(alpha) * K^-1
  static List<double> _buildTiltHomography(
    double alpha,
    double beta,
    double fx,
    double fy,
    double cx,
    double cy,
  ) {
    final ca = math.cos(alpha), sa = math.sin(alpha);
    final cb = math.cos(beta), sb = math.sin(beta);

    // R = Ry(beta) * Rx(alpha)
    final r00 = cb;
    final r01 = sb * sa;
    final r02 = sb * ca;
    final r10 = 0.0;
    final r11 = ca;
    final r12 = -sa;
    final r20 = -sb;
    final r21 = cb * sa;
    final r22 = cb * ca;

    // K * R * K^-1
    final k = [fx, 0.0, cx, 0.0, fy, cy, 0.0, 0.0, 1.0];
    final r = [r00, r01, r02, r10, r11, r12, r20, r21, r22];
    final kInv = [1.0 / fx, 0.0, -cx / fx, 0.0, 1.0 / fy, -cy / fy, 0.0, 0.0, 1.0];

    return _mul3x3(_mul3x3(k, r), kInv);
  }

  /// إزاحة المصفوفة بحيث تبقى زوايا الصورة داخل الربع الموجب عند القص
  static List<double> _normalizeHomographyToPositiveBounds(
    List<double> h,
    int w,
    int hPx,
  ) {
    final corners = [
      _applyHomography(h, const Point2D(0, 0)),
      _applyHomography(h, Point2D(w.toDouble(), 0)),
      _applyHomography(h, Point2D(w.toDouble(), hPx.toDouble())),
      _applyHomography(h, Point2D(0, hPx.toDouble())),
    ];
    final minX = corners.map((c) => c.x).reduce(math.min);
    final minY = corners.map((c) => c.y).reduce(math.min);

    final translate = [1.0, 0.0, -minX, 0.0, 1.0, -minY, 0.0, 0.0, 1.0];
    return _mul3x3(translate, h);
  }

  static Point2D _applyHomography(List<double> h, Point2D p) {
    final w = h[6] * p.x + h[7] * p.y + h[8];
    final safeW = w.abs() < 1e-9 ? 1e-9 : w;
    return Point2D(
      (h[0] * p.x + h[1] * p.y + h[2]) / safeW,
      (h[3] * p.x + h[4] * p.y + h[5]) / safeW,
    );
  }

  static List<double> _mul3x3(List<double> a, List<double> b) {
    final out = List.filled(9, 0.0);
    for (int r = 0; r < 3; r++) {
      for (int c = 0; c < 3; c++) {
        out[r * 3 + c] =
            a[r * 3 + 0] * b[0 * 3 + c] +
            a[r * 3 + 1] * b[1 * 3 + c] +
            a[r * 3 + 2] * b[2 * 3 + c];
      }
    }
    return out;
  }
}
