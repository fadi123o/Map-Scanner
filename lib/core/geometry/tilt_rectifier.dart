import 'dart:math' as math;
import '../vision/blueprint_processor.dart';
import 'coordinate_mapper.dart';
import 'scale_and_perspective.dart';

class TiltRectificationResult {
  final double pitchCorrectionDeg;
  final double rollCorrectionDeg;
  final List<double> homography3x3;
  final int outputWidth;
  final int outputHeight;
  final double metersPerPixel;
  final double rmsErrorBeforeCm;
  final double rmsErrorAfterCm;

  const TiltRectificationResult({
    required this.pitchCorrectionDeg,
    required this.rollCorrectionDeg,
    required this.homography3x3,
    required this.outputWidth,
    required this.outputHeight,
    required this.metersPerPixel,
    required this.rmsErrorBeforeCm,
    required this.rmsErrorAfterCm,
  });
}

class TiltRectifier {
  /// تصحيح ميلان الطاولة والورقة بالاعتماد على القياسات المرجعية
  /// مع استخدام زوايا الميزان وقت الالتقاط (initialPitchDeg, initialRollDeg) كنقطة بداية

  /// تصحيح ميلان الورقة بدمج القياسات المرجعية وإحداثيات نقاط التحكم معاً
  /// يكفي توفر 3 قياسات مرجعية أو 3 نقاط تحكم (تنتج 3 أبعاد) أو مزيج منهما يولّد 3+ قيود
  static TiltRectificationResult solveFromCombinedData({
    List<ReferenceMeasurement> measurements = const [],
    List<ControlPointPair> controlPoints = const [],
    required int imageWidth,
    required int imageHeight,
    CameraCalibrationData? calibration,
    double initialPitchDeg = 0.0,
    double initialRollDeg = 0.0,
    double maxTiltDeg = 12.0,
  }) {
    final combined = <ReferenceMeasurement>[...measurements];
    for (int i = 0; i < controlPoints.length; i++) {
      for (int j = i + 1; j < controlPoints.length; j++) {
        final a = controlPoints[i];
        final b = controlPoints[j];
        final pxDist = a.imagePx.distanceTo(b.imagePx);
        final worldDist = a.worldMeters.distanceTo(b.worldMeters);
        if (pxDist > 1.0 && worldDist > 1e-6) {
          combined.add(ReferenceMeasurement(
            p1Px: a.imagePx,
            p2Px: b.imagePx,
            realLengthMeters: worldDist,
          ));
        }
      }
    }
    if (combined.length < 3) {
      throw ArgumentError(
        'لتصحيح ميلان الورقة، يلزم 3 قياسات مرجعية أو 3 نقاط تحكم على الأقل (أو مزيج يكافئ 3 أبعاد).',
      );
    }
    return solveFromLineMeasurements(
      measurements: combined,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      calibration: calibration,
      initialPitchDeg: initialPitchDeg,
      initialRollDeg: initialRollDeg,
      maxTiltDeg: maxTiltDeg,
    );
  }

  static TiltRectificationResult solveFromLineMeasurements({
    required List<ReferenceMeasurement> measurements,
    required int imageWidth,
    required int imageHeight,
    CameraCalibrationData? calibration,
    double initialPitchDeg = 0.0,
    double initialRollDeg = 0.0,
    double maxTiltDeg = 12.0,
  }) {
    if (measurements.length < 3) {
      throw ArgumentError(
        'لتصحيح ميلان الورقة من أطوال الخطوط، يلزم إدخال 3 قياسات مرجعية على الأقل.',
      );
    }

    final double fx = calibration != null
        ? calibration.cameraMatrix3x3[0]
        : 1.2 * math.max(imageWidth, imageHeight);
    final double fy = calibration != null ? calibration.cameraMatrix3x3[4] : fx;
    final double cx = calibration != null ? calibration.cameraMatrix3x3[2] : imageWidth / 2.0;
    final double cy = calibration != null ? calibration.cameraMatrix3x3[5] : imageHeight / 2.0;

    final startA = initialPitchDeg.clamp(-maxTiltDeg, maxTiltDeg);
    final startB = initialRollDeg.clamp(-maxTiltDeg, maxTiltDeg);

    final baselineEval = _evaluateTilt(
      measurements: measurements,
      alphaRad: startA * math.pi / 180.0,
      betaRad: startB * math.pi / 180.0,
      fx: fx,
      fy: fy,
      cx: cx,
      cy: cy,
    );

    const double regLambda = 1e-6;

    double bestAlphaDeg = startA;
    double bestBetaDeg = startB;
    double bestObj = baselineEval.loss + regLambda * ((startA * startA) + (startB * startB));

    for (double a = -maxTiltDeg; a <= maxTiltDeg; a += 1.5) {
      for (double b = -maxTiltDeg; b <= maxTiltDeg; b += 1.5) {
        final eval = _evaluateTilt(
          measurements: measurements,
          alphaRad: a * math.pi / 180.0,
          betaRad: b * math.pi / 180.0,
          fx: fx,
          fy: fy,
          cx: cx,
          cy: cy,
        );
        final da = a - startA;
        final db = b - startB;
        final obj = eval.loss + regLambda * (da * da + db * db);
        if (obj < bestObj) {
          bestObj = obj;
          bestAlphaDeg = a;
          bestBetaDeg = b;
        }
      }
    }

    double stepDeg = 0.75;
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
            final obj = eval.loss +
                regLambda * ((candA - startA) * (candA - startA) + (candB - startB) * (candB - startB));
            if (obj < bestObj - 1e-12) {
              bestObj = obj;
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

    final rawH = _buildTiltHomography(alphaRad, betaRad, fx, fy, cx, cy);
    final bounds = _fitHomographyToBounds(rawH, imageWidth, imageHeight);

    return TiltRectificationResult(
      pitchCorrectionDeg: bestAlphaDeg,
      rollCorrectionDeg: bestBetaDeg,
      homography3x3: bounds.homography,
      outputWidth: bounds.outW,
      outputHeight: bounds.outH,
      metersPerPixel: finalEval.scale,
      rmsErrorBeforeCm: math.sqrt(baselineEval.loss / measurements.length) * 100.0,
      rmsErrorAfterCm: math.sqrt(finalEval.loss / measurements.length) * 100.0,
    );
  }

  /// تحويل أي نقطة من الصورة قبل التصحيح إلى موضعها الصحيح بعد تطبيق مصفوفة H
  static Point2D transformPoint(List<double> homography3x3, Point2D p) {
    return _applyHomography(homography3x3, p);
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

    final r00 = cb;
    final r01 = sb * sa;
    final r02 = sb * ca;
    const r10 = 0.0;
    final r11 = ca;
    final r12 = -sa;
    final r20 = -sb;
    final r21 = cb * sa;
    final r22 = cb * ca;

    final k = [fx, 0.0, cx, 0.0, fy, cy, 0.0, 0.0, 1.0];
    final r = [r00, r01, r02, r10, r11, r12, r20, r21, r22];
    final kInv = [1.0 / fx, 0.0, -cx / fx, 0.0, 1.0 / fy, -cy / fy, 0.0, 0.0, 1.0];

    return _mul3x3(_mul3x3(k, r), kInv);
  }

  static ({List<double> homography, int outW, int outH}) _fitHomographyToBounds(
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
    final maxX = corners.map((c) => c.x).reduce(math.max);
    final minY = corners.map((c) => c.y).reduce(math.min);
    final maxY = corners.map((c) => c.y).reduce(math.max);

    final translate = [1.0, 0.0, -minX, 0.0, 1.0, -minY, 0.0, 0.0, 1.0];
    return (
      homography: _mul3x3(translate, h),
      outW: (maxX - minX).ceil().clamp(w ~/ 2, w * 2),
      outH: (maxY - minY).ceil().clamp(hPx ~/ 2, hPx * 2),
    );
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

  /// فحص اختلاف المقياس بين المحور الأفقي والرأسي (انكماش الورق/الطباعة)
  static ({double scaleX, double scaleY, double diffPercent, List<double> homography3x3})?
      checkAnisotropicScale(
    List<ReferenceMeasurement> measurements, {
    required int imageWidth,
    required int imageHeight,
  }) {
    final horiz = <double>[];
    final vert = <double>[];
    for (final m in measurements) {
      final dx = (m.p2Px.x - m.p1Px.x).abs();
      final dy = (m.p2Px.y - m.p1Px.y).abs();
      final px = m.pixelLength;
      if (px < 10 || m.realLengthMeters <= 0) continue;
      final mpp = m.realLengthMeters / px;
      if (dx > dy * 2.0) {
        horiz.add(mpp);
      } else if (dy > dx * 2.0) {
        vert.add(mpp);
      }
    }
    if (horiz.isEmpty || vert.isEmpty) return null;
    final scaleX = horiz.reduce((a, b) => a + b) / horiz.length;
    final scaleY = vert.reduce((a, b) => a + b) / vert.length;
    final ratio = scaleY / scaleX;
    final diffPct = ((ratio - 1.0).abs()) * 100.0;
    final cx = imageWidth / 2.0;
    final cy = imageHeight / 2.0;
    // مصفوفة تعديل نسبة المحورين حول مركز الصورة
    final h = <double>[
      1.0, 0.0, 0.0,
      0.0, ratio, cy * (1.0 - ratio),
      0.0, 0.0, 1.0,
    ];
    return (
      scaleX: scaleX,
      scaleY: scaleY,
      diffPercent: diffPct,
      homography3x3: h,
    );
  }

  /// حساب خطأ كل نقطة تحكم وكل قياس مرجعي لتحديد النقاط الشاذة (Outliers)
  static ({
    List<({int index, double errorCm, bool isOutlier})> controlPointErrors,
    List<({int index, double errorCm, bool isOutlier})> referenceErrors,
  }) diagnoseErrors({
    required List<ControlPointPair> controlPoints,
    required List<ReferenceMeasurement> references,
    CoordinateTransformResult? transform,
    double? metersPerPixel,
  }) {
    final cpErrs = <({int index, double errorCm, bool isOutlier})>[];
    if (transform != null && controlPoints.isNotEmpty) {
      final raw = <double>[];
      for (final cp in controlPoints) {
        final proj = CoordinateMapper.imageToWorld(cp.imagePx, transform);
        raw.add(proj.distanceTo(cp.worldMeters) * 100.0);
      }
      final mean = raw.reduce((a, b) => a + b) / raw.length;
      final thresh = math.max(15.0, mean * 1.8);
      for (int i = 0; i < raw.length; i++) {
        cpErrs.add((index: i, errorCm: raw[i], isOutlier: raw[i] > thresh));
      }
    }

    final refErrs = <({int index, double errorCm, bool isOutlier})>[];
    if (references.isNotEmpty) {
      double? mpp = metersPerPixel;
      if (mpp == null && transform != null) {
        mpp = transform.metersPerPixel;
      }
      if (mpp == null) {
        mpp = ScaleCalculator.computeFromReferences(references).metersPerPixel;
      }
      final raw = <double>[];
      for (final r in references) {
        final estM = transform != null
            ? CoordinateMapper.imageToWorld(r.p1Px, transform)
                .distanceTo(CoordinateMapper.imageToWorld(r.p2Px, transform))
            : r.pixelLength * mpp;
        raw.add((estM - r.realLengthMeters).abs() * 100.0);
      }
      final mean = raw.reduce((a, b) => a + b) / raw.length;
      final thresh = math.max(10.0, mean * 1.8);
      for (int i = 0; i < raw.length; i++) {
        refErrs.add((index: i, errorCm: raw[i], isOutlier: raw[i] > thresh));
      }
    }

    return (controlPointErrors: cpErrs, referenceErrors: refErrs);
  }
}
