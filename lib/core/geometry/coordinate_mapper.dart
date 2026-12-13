import 'dart:math' as math;
import 'scale_and_perspective.dart';

/// نقطة تحكم تربط إحداثيات الصورة (بكسل) بالإحداثيات الحقيقية (متر / UTM / محلي)
class ControlPointPair {
  final Point2D imagePx;
  final Point2D worldMeters;

  const ControlPointPair({
    required this.imagePx,
    required this.worldMeters,
  });
}

enum TransformModelType {
  helmert2D, // نقطتان: إزاحة + دوران + مقياس موحد (4 معاملات)
  affine2D,  // 3 نقاط: إزاحة + دوران + مقياس X/Y + قص (6 معاملات)
}

/// مصفوفة التحويل المحلية (المرحلة 4) لتحويل أي نقطة من البكسل إلى الإحداثيات الحقيقية
/// [X]   [a  b  tx] [u]
/// [Y] = [c  d  ty] [v]
class CoordinateTransformResult {
  final TransformModelType modelType;
  final double a, b, tx;
  final double c, d, ty;

  /// متوسط الخطأ التربيعي الجذري على نقاط التحكم بالسنتيمتر
  final double rmsErrorCm;

  const CoordinateTransformResult({
    required this.modelType,
    required this.a,
    required this.b,
    required this.tx,
    required this.c,
    required this.d,
    required this.ty,
    required this.rmsErrorCm,
  });

  /// استخراج الإحداثيات الحقيقية لأي نقطة جديدة يحددها المستخدم على المخطط
  Point2D mapPixelToWorld(Point2D px) {
    final x = a * px.x + b * px.y + tx;
    final y = c * px.x + d * px.y + ty;
    return Point2D(x, y);
  }
}

/// محرك ربط الإحداثيات واستخراجها محلياً (المرحلة 4)
class CoordinateMapper {
  /// حساب مصفوفة التحويل تلقائياً حسب عدد النقاط المدخلة (2 أو 3 أو أكثر)
  static CoordinateTransformResult fitTransform(List<ControlPointPair> points) {
    if (points.length < 2) {
      throw ArgumentError('يجب إدخال نقطتي تحكم معلومتي الإحداثيات على الأقل.');
    }

    if (points.length == 2) {
      return _fitHelmert2D(points[0], points[1]);
    } else {
      return _fitAffineLeastSquares(points);
    }
  }

  /// تحويل هلمرت الثنائي (Helmert 2D Similarity) لنقطتين:
  /// يحافظ على الزوايا والنسب الهندسية بدقة عالية للمخططات المصححة
  static CoordinateTransformResult _fitHelmert2D(
    ControlPointPair p1,
    ControlPointPair p2,
  ) {
    final du = p2.imagePx.x - p1.imagePx.x;
    final dv = p2.imagePx.y - p1.imagePx.y;
    final denom = du * du + dv * dv;
    if (denom < 1e-9) {
      throw ArgumentError('نقطتا التحكم متطابقتان على الصورة.');
    }

    final dX = p2.worldMeters.x - p1.worldMeters.x;
    final dY = p2.worldMeters.y - p1.worldMeters.y;

    // a = s*cos(theta), b = -s*sin(theta) -> X = a*u + b*v + tx, Y = -b*u + a*v + ty
    final a = (du * dX + dv * dY) / denom;
    final b = (dv * dX - du * dY) / denom;
    final c = -b;
    final d = a;

    final tx = p1.worldMeters.x - (a * p1.imagePx.x + b * p1.imagePx.y);
    final ty = p1.worldMeters.y - (c * p1.imagePx.x + d * p1.imagePx.y);

    return CoordinateTransformResult(
      modelType: TransformModelType.helmert2D,
      a: a,
      b: b,
      tx: tx,
      c: c,
      d: d,
      ty: ty,
      rmsErrorCm: 0.0, // تطابق تام لنقطتين (4 معادلات لـ 4 مجاهيل)
    );
  }

  /// تحويل أفيني (Affine 2D) لـ 3 نقاط أو أكثر باستخدام المربعات الصغرى (Least Squares)
  static CoordinateTransformResult _fitAffineLeastSquares(
    List<ControlPointPair> points,
  ) {
    // نحل النظام الخطي A^T * A * beta = A^T * y لكل من X و Y
    // حيث beta = [a, b, tx] أو [c, d, ty]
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

    final betaX = _solve3x3(ata, atX);
    final betaY = _solve3x3(ata, atY);

    double sumSqErrMeters = 0.0;
    for (final p in points) {
      final predX = betaX[0] * p.imagePx.x + betaX[1] * p.imagePx.y + betaX[2];
      final predY = betaY[0] * p.imagePx.x + betaY[1] * p.imagePx.y + betaY[2];
      final dx = predX - p.worldMeters.x;
      final dy = predY - p.worldMeters.y;
      sumSqErrMeters += dx * dx + dy * dy;
    }

    final rmsMeters = math.sqrt(sumSqErrMeters / points.length);

    return CoordinateTransformResult(
      modelType: TransformModelType.affine2D,
      a: betaX[0],
      b: betaX[1],
      tx: betaX[2],
      c: betaY[0],
      d: betaY[1],
      ty: betaY[2],
      rmsErrorCm: rmsMeters * 100.0,
    );
  }

  /// حل نظام خطي 3×3 بطريقة الحذف الغاوسي مع المحور الجزئي
  static List<double> _solve3x3(List<List<double>> matrix, List<double> rhs) {
    final m = List.generate(3, (i) => [...matrix[i], rhs[i]]);

    for (int col = 0; col < 3; col++) {
      int pivot = col;
      for (int row = col + 1; row < 3; row++) {
        if (m[row][col].abs() > m[pivot][col].abs()) pivot = row;
      }
      final tmp = m[col];
      m[col] = m[pivot];
      m[pivot] = tmp;

      if (m[col][col].abs() < 1e-12) {
        throw ArgumentError('نقاط التحكم على استقامة واحدة ولا تحدد مستوىً.');
      }

      final div = m[col][col];
      for (int k = col; k < 4; k++) {
        m[col][k] /= div;
      }

      for (int row = 0; row < 3; row++) {
        if (row == col) continue;
        final factor = m[row][col];
        for (int k = col; k < 4; k++) {
          m[row][k] -= factor * m[col][k];
        }
      }
    }

    return [m[0][3], m[1][3], m[2][3]];
  }
}
