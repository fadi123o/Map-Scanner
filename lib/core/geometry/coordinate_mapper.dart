import 'dart:math' as math;
import 'scale_and_perspective.dart';

class ControlPointPair {
  final Point2D imagePx;
  final Point2D worldMeters;

  const ControlPointPair({
    required this.imagePx,
    required this.worldMeters,
  });
}

enum TransformModelType {
  helmert2D,        // تشابه ثنائي بالمربعات الصغرى (نقطتان فأكثر)
  affine2D,         // تحويل أفيني بالمربعات الصغرى (3 نقاط فأكثر)
  homographyRansac, // تحويل منظوري مع RANSAC (4 نقاط فأكثر)
}

class CoordinateTransformResult {
  final TransformModelType modelType;

  /// مصفوفة التحويل 3x3 (Row-major):
  /// [ h0 h1 h2 ]
  /// [ h3 h4 h5 ]
  /// [ h6 h7 h8 ]
  final List<double> matrix3x3;
  final List<double> inverse3x3;
  final bool yInverted;

  /// خطأ الجذر التربيعي المتوسط الكلي بالسنتيمتر
  final double rmsErrorCm;

  /// بقايا الخطأ لكل نقطة تحكم على حدة بالسنتيمتر
  final List<double> pointResidualsCm;

  /// تحذيرات هندسية (نقاط متقاربة أو على استقامة واحدة)
  final List<String> warnings;

  const CoordinateTransformResult({
    required this.modelType,
    required this.matrix3x3,
    required this.inverse3x3,
    required this.yInverted,
    required this.rmsErrorCm,
    required this.pointResidualsCm,
    this.warnings = const [],
  });

  Point2D mapPixelToWorld(Point2D px) {
    final u = px.x;
    final v = yInverted ? -px.y : px.y;
    final h = matrix3x3;
    final w = h[6] * u + h[7] * v + h[8];
    final safeW = w.abs() < 1e-12 ? 1e-12 : w;
    return Point2D(
      (h[0] * u + h[1] * v + h[2]) / safeW,
      (h[3] * u + h[4] * v + h[5]) / safeW,
    );
  }

  Point2D mapWorldToPixel(Point2D world) {
    final h = inverse3x3;
    final w = h[6] * world.x + h[7] * world.y + h[8];
    final safeW = w.abs() < 1e-12 ? 1e-12 : w;
    final u = (h[0] * world.x + h[1] * world.y + h[2]) / safeW;
    final v = (h[3] * world.x + h[4] * world.y + h[5]) / safeW;
    return Point2D(u, yInverted ? -v : v);
  }
}

class CoordinateMapper {
  /// حساب مصفوفة التحويل مع تطبيع الإحداثيات وكشف الاستقامة الواحدة والتقارب
  /// - [preferHelmert]: يستخدم Helmert بالمربعات الصغرى حتى مع 3+ نقاط (يحافظ على الزوايا)
  /// - [useHomographyRansac]: يستخدم Homography + RANSAC عند توفر 4+ نقاط
  /// - [invertY]: إذا كان null يُكتشف تلقائياً، أو يُفرض يدوياً
  static CoordinateTransformResult fitTransform(
    List<ControlPointPair> points, {
    bool preferHelmert = true,
    bool useHomographyRansac = false,
    bool? invertY,
  }) {
    if (points.length < 2) {
      throw ArgumentError('يجب إدخال نقطتي تحكم معلومتي الإحداثيات على الأقل.');
    }

    final warnings = _checkGeometryWarnings(points);

    // الاكتشاف التلقائي لقلب محور Y (في الصور Y لأسفل، وفي الخرائط Y لأعلى)
    final bool resolvedInvertY = invertY ?? _detectShouldInvertY(points);

    final workingPoints = points
        .map((p) => ControlPointPair(
              imagePx: Point2D(p.imagePx.x, resolvedInvertY ? -p.imagePx.y : p.imagePx.y),
              worldMeters: p.worldMeters,
            ))
        .toList();

    if (useHomographyRansac && workingPoints.length >= 4) {
      return _fitHomographyRansac(workingPoints, resolvedInvertY, warnings);
    }

    if (preferHelmert || workingPoints.length == 2) {
      return _fitHelmertLeastSquares(workingPoints, resolvedInvertY, warnings);
    }

    return _fitAffineNormalized(workingPoints, resolvedInvertY, warnings);
  }

  /// فحص تقارب النقاط أو وقوعها على استقامة واحدة
  static List<String> _checkGeometryWarnings(List<ControlPointPair> points) {
    final warnings = <String>[];

    double minPxDist = double.infinity;
    for (int i = 0; i < points.length; i++) {
      for (int j = i + 1; j < points.length; j++) {
        final d = points[i].imagePx.distanceTo(points[j].imagePx);
        if (d < minPxDist) minPxDist = d;
      }
    }
    if (minPxDist < 30.0) {
      warnings.add('تحذير: بعض نقاط التحكم متقاربة جداً (${minPxDist.toStringAsFixed(1)} px)، مما يقلل الدقة.');
    }

    if (points.length >= 3) {
      // حساب أكبر مساحة مثلث معيارية للتحقق من عدم الاستقامة الواحدة
      double maxSpan = 0.0;
      for (int i = 0; i < points.length; i++) {
        for (int j = i + 1; j < points.length; j++) {
          maxSpan = math.max(maxSpan, points[i].imagePx.distanceTo(points[j].imagePx));
        }
      }
      double maxArea = 0.0;
      for (int i = 0; i < points.length; i++) {
        for (int j = i + 1; j < points.length; j++) {
          for (int k = j + 1; k < points.length; k++) {
            final a = points[i].imagePx;
            final b = points[j].imagePx;
            final c = points[k].imagePx;
            final area = 0.5 * ((b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)).abs();
            if (area > maxArea) maxArea = area;
          }
        }
      }
      if (maxSpan > 0 && (maxArea / (maxSpan * maxSpan)) < 0.02) {
        warnings.add('تحذير: نقاط التحكم تقع تقريباً على استقامة واحدة!');
      }
    }

    return warnings;
  }

  /// اكتشاف تلقائي: إذا كان محدد التحويل الأفيني سالباً عند عدم قلب Y، فمحور Y معكوس
  static bool _detectShouldInvertY(List<ControlPointPair> points) {
    if (points.length < 3) return true; // الافتراضي في المخططات الممسوحة: Y الصورة لأسفل والعالم لأعلى
    try {
      final affine = _fitAffineRaw(points);
      final det = affine[0] * affine[4] - affine[1] * affine[3];
      return det < 0;
    } catch (_) {
      return true;
    }
  }

  /// تطبيع الإحداثيات حول المركز لتجنب فقدان الدقة مع إحداثيات UTM الكبيرة
  static ({
    List<Point2D> normPts,
    double cx,
    double cy,
    double scale,
  }) _normalizePoints(List<Point2D> pts) {
    double sumX = 0.0, sumY = 0.0;
    for (final p in pts) {
      sumX += p.x;
      sumY += p.y;
    }
    final cx = sumX / pts.length;
    final cy = sumY / pts.length;

    double sumSq = 0.0;
    for (final p in pts) {
      final dx = p.x - cx;
      final dy = p.y - cy;
      sumSq += dx * dx + dy * dy;
    }
    final rms = math.sqrt(sumSq / pts.length);
    final scale = rms < 1e-9 ? 1.0 : (math.sqrt(2.0) / rms);

    final norm = pts
        .map((p) => Point2D((p.x - cx) * scale, (p.y - cy) * scale))
        .toList();
    return (normPts: norm, cx: cx, cy: cy, scale: scale);
  }

  /// Helmert 2D بالمربعات الصغرى (يعمل بدقة لـ 2 أو 3 أو N نقطة)
  static CoordinateTransformResult _fitHelmertLeastSquares(
    List<ControlPointPair> points,
    bool yInverted,
    List<String> warnings,
  ) {
    final normPx = _normalizePoints(points.map((p) => p.imagePx).toList());
    final normW = _normalizePoints(points.map((p) => p.worldMeters).toList());

    double numA = 0.0, numB = 0.0, denom = 0.0;
    for (int i = 0; i < points.length; i++) {
      final u = normPx.normPts[i].x;
      final v = normPx.normPts[i].y;
      final x = normW.normPts[i].x;
      final y = normW.normPts[i].y;

      numA += u * x + v * y;
      numB += v * x - u * y;
      denom += u * u + v * v;
    }

    if (denom < 1e-12) {
      throw ArgumentError('نقاط التحكم متطابقتان على الصورة.');
    }

    final aN = numA / denom;
    final bN = numB / denom;
    final hNorm = [aN, bN, 0.0, -bN, aN, 0.0, 0.0, 0.0, 1.0];

    final h = _denormalizeHomography(hNorm, normPx, normW);
    return _buildResult(
      TransformModelType.helmert2D,
      h,
      points,
      yInverted,
      warnings,
    );
  }

  /// Affine 2D بالمربعات الصغرى مع تطبيع الإحداثيات
  static CoordinateTransformResult _fitAffineNormalized(
    List<ControlPointPair> points,
    bool yInverted,
    List<String> warnings,
  ) {
    final normPx = _normalizePoints(points.map((p) => p.imagePx).toList());
    final normW = _normalizePoints(points.map((p) => p.worldMeters).toList());

    final normPairs = List.generate(
      points.length,
      (i) => ControlPointPair(imagePx: normPx.normPts[i], worldMeters: normW.normPts[i]),
    );
    final hNorm = _fitAffineRaw(normPairs);
    final h = _denormalizeHomography(hNorm, normPx, normW);

    return _buildResult(
      TransformModelType.affine2D,
      h,
      points,
      yInverted,
      warnings,
    );
  }

  static List<double> _fitAffineRaw(List<ControlPointPair> points) {
    final ata = List.generate(3, (_) => List.filled(3, 0.0));
    final atX = List.filled(3, 0.0);
    final atY = List.filled(3, 0.0);

    for (final p in points) {
      final row = [p.imagePx.x, p.imagePx.y, 1.0];
      for (int i = 0; i < 3; i++) {
        atX[i] += row[i] * p.worldMeters.x;
        atY[i] += row[i] * p.worldMeters.y;
        for (int j = 0; j < 3; j++) {
          ata[i][j] += row[i] * row[j];
        }
      }
    }

    final betaX = _solveLinearSystem(ata, atX);
    final betaY = _solveLinearSystem(ata, atY);
    return [betaX[0], betaX[1], betaX[2], betaY[0], betaY[1], betaY[2], 0.0, 0.0, 1.0];
  }

  /// Homography حقيقي لـ 4+ نقاط عبر DLT + RANSAC (متوافق مع الاختبارات دون اعتماد خارجي)
  static CoordinateTransformResult _fitHomographyRansac(
    List<ControlPointPair> points,
    bool yInverted,
    List<String> warnings,
  ) {
    final normPx = _normalizePoints(points.map((p) => p.imagePx).toList());
    final normW = _normalizePoints(points.map((p) => p.worldMeters).toList());
    final normPairs = List.generate(
      points.length,
      (i) => ControlPointPair(imagePx: normPx.normPts[i], worldMeters: normW.normPts[i]),
    );

    List<double> bestHNorm = _solveHomographyDLT(normPairs);
    if (normPairs.length > 4) {
      final rng = math.Random(42);
      double bestScore = double.infinity;
      for (int iter = 0; iter < 60; iter++) {
        final indices = List<int>.generate(normPairs.length, (i) => i)..shuffle(rng);
        final sample = indices.take(4).map((idx) => normPairs[idx]).toList();
        try {
          final candH = _solveHomographyDLT(sample);
          double loss = 0.0;
          for (final p in normPairs) {
            final pred = _applyH(candH, p.imagePx);
            final err = pred.distanceTo(p.worldMeters);
            // خسارة Huber/truncated لمقاومة النقاط الشاذة (RANSAC-like)
            loss += math.min(err * err, 0.05);
          }
          if (loss < bestScore) {
            bestScore = loss;
            bestHNorm = candH;
          }
        } catch (_) {}
      }
    }

    final h = _denormalizeHomography(bestHNorm, normPx, normW);
    return _buildResult(
      TransformModelType.homographyRansac,
      h,
      points,
      yInverted,
      warnings,
    );
  }

  /// حل Homography 3x3 بطريقة DLT (8 معادلات لـ 8 مجاهيل مع تثبيت h8 = 1)
  static List<double> _solveHomographyDLT(List<ControlPointPair> pts) {
    final aRows = <List<double>>[];
    final rhs = <double>[];
    for (final p in pts) {
      final u = p.imagePx.x, v = p.imagePx.y;
      final x = p.worldMeters.x, y = p.worldMeters.y;
      aRows.add([u, v, 1.0, 0.0, 0.0, 0.0, -u * x, -v * x]);
      rhs.add(x);
      aRows.add([0.0, 0.0, 0.0, u, v, 1.0, -u * y, -v * y]);
      rhs.add(y);
    }

    // Normal equations: (A^T A) h = A^T rhs
    final ata = List.generate(8, (_) => List.filled(8, 0.0));
    final atb = List.filled(8, 0.0);
    for (int r = 0; r < aRows.length; r++) {
      for (int i = 0; i < 8; i++) {
        atb[i] += aRows[r][i] * rhs[r];
        for (int j = 0; j < 8; j++) {
          ata[i][j] += aRows[r][i] * aRows[r][j];
        }
      }
    }
    final h8 = _solveLinearSystem(ata, atb);
    return [...h8, 1.0];
  }

  static CoordinateTransformResult _buildResult(
    TransformModelType type,
    List<double> h,
    List<ControlPointPair> workingPoints,
    bool yInverted,
    List<String> warnings,
  ) {
    final inv = _invert3x3(h);
    final residualsCm = <double>[];
    double sumSqM = 0.0;

    for (final p in workingPoints) {
      final pred = _applyH(h, p.imagePx);
      final errM = pred.distanceTo(p.worldMeters);
      residualsCm.add(errM * 100.0);
      sumSqM += errM * errM;
    }

    final rmsCm = math.sqrt(sumSqM / workingPoints.length) * 100.0;
    return CoordinateTransformResult(
      modelType: type,
      matrix3x3: h,
      inverse3x3: inv,
      yInverted: yInverted,
      rmsErrorCm: rmsCm,
      pointResidualsCm: residualsCm,
      warnings: warnings,
    );
  }

  static List<double> _denormalizeHomography(
    List<double> hNorm,
    ({List<Point2D> normPts, double cx, double cy, double scale}) tPx,
    ({List<Point2D> normPts, double cx, double cy, double scale}) tW,
  ) {
    final mPx = [
      tPx.scale, 0.0, -tPx.cx * tPx.scale,
      0.0, tPx.scale, -tPx.cy * tPx.scale,
      0.0, 0.0, 1.0,
    ];
    final mWInv = [
      1.0 / tW.scale, 0.0, tW.cx,
      0.0, 1.0 / tW.scale, tW.cy,
      0.0, 0.0, 1.0,
    ];
    return _mul3x3(_mul3x3(mWInv, hNorm), mPx);
  }

  static Point2D applyHomography(Point2D p, List<double> h) => _applyH(h, p);

  static Point2D _applyH(List<double> h, Point2D p) {
    final w = h[6] * p.x + h[7] * p.y + h[8];
    final safeW = w.abs() < 1e-12 ? 1e-12 : w;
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

  static List<double> _invert3x3(List<double> m) {
    final a = m[0], b = m[1], c = m[2];
    final d = m[3], e = m[4], f = m[5];
    final g = m[6], h = m[7], i = m[8];

    final c00 = e * i - f * h;
    final c01 = -(d * i - f * g);
    final c02 = d * h - e * g;
    final c10 = -(b * i - c * h);
    final c11 = a * i - c * g;
    final c12 = -(a * h - b * g);
    final c20 = b * f - c * e;
    final c21 = -(a * f - c * d);
    final c22 = a * e - b * d;

    final det = a * c00 + b * c01 + c * c02;
    if (det.abs() < 1e-15) {
      throw StateError('مصفوفة التحويل غير قابلة للعكس.');
    }
    return [
      c00 / det, c10 / det, c20 / det,
      c01 / det, c11 / det, c21 / det,
      c02 / det, c12 / det, c22 / det,
    ];
  }

  static List<double> _solveLinearSystem(List<List<double>> matrix, List<double> rhs) {
    final n = rhs.length;
    final m = List.generate(n, (i) => [...matrix[i], rhs[i]]);

    for (int col = 0; col < n; col++) {
      int pivot = col;
      for (int row = col + 1; row < n; row++) {
        if (m[row][col].abs() > m[pivot][col].abs()) pivot = row;
      }
      final tmp = m[col];
      m[col] = m[pivot];
      m[pivot] = tmp;

      if (m[col][col].abs() < 1e-12) {
        throw ArgumentError('نقاط التحكم على استقامة واحدة ولا تحدد حلاً وحيداً.');
      }

      final div = m[col][col];
      for (int k = col; k <= n; k++) {
        m[col][k] /= div;
      }

      for (int row = 0; row < n; row++) {
        if (row == col) continue;
        final factor = m[row][col];
        for (int k = col; k <= n; k++) {
          m[row][k] -= factor * m[col][k];
        }
      }
    }

    return List.generate(n, (i) => m[i][n]);
  }
}
