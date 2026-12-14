import 'dart:math' as math;

class Point2D {
  final double x;
  final double y;

  const Point2D(this.x, this.y);

  double distanceTo(Point2D other) {
    final dx = x - other.x;
    final dy = y - other.y;
    return math.sqrt(dx * dx + dy * dy);
  }
}

/// قياس مرجعي يدوي على المخطط (المرحلة 3)
class ReferenceMeasurement {
  final Point2D p1Px;
  final Point2D p2Px;
  final double realLengthMeters;

  const ReferenceMeasurement({
    required this.p1Px,
    required this.p2Px,
    required this.realLengthMeters,
  });

  double get pixelLength => p1Px.distanceTo(p2Px);

  double get metersPerPixel => realLengthMeters / pixelLength;
}

/// تقرير الجاهزية البصرية لتحقيق دقة 2-5 سم عند مقاييس 1:2000 إلى 1:5000
class OpticalFeasibilityReport {
  final double cmPerPixel;
  final double subPixelResolutionCm; // عند دقة 0.15 بكسل
  final bool meetsTarget2to5Cm;
  final double recommendedMaxPaperSpanCm;

  const OpticalFeasibilityReport({
    required this.cmPerPixel,
    required this.subPixelResolutionCm,
    required this.meetsTarget2to5Cm,
    required this.recommendedMaxPaperSpanCm,
  });
}

/// حاسبة المقياس الحقيقي وتقييم الجدوى البصرية (المرحلة 3)
class ScaleCalculator {
  static double estimateMetersPerPixelFromDistance({
    required double cameraDistanceMeters,
    required double focalLengthPixels,
    required double blueprintScaleDenominator,
  }) {
    if (focalLengthPixels <= 0) {
      throw ArgumentError('البعد البؤري بالبكسل يجب أن يكون موجباً');
    }
    return (cameraDistanceMeters / focalLengthPixels) * blueprintScaleDenominator;
  }

  static ({
    double metersPerPixel,
    double scaleAnisotropyPercent,
  }) computeFromReferences(List<ReferenceMeasurement> references) {
    if (references.isEmpty) {
      throw ArgumentError('يجب إدخال قياس مرجعي واحد على الأقل');
    }

    final scales = references.map((r) => r.metersPerPixel).toList();
    final avgScale = scales.reduce((a, b) => a + b) / scales.length;

    double maxDiff = 0.0;
    for (final s in scales) {
      final diffPct = ((s - avgScale).abs() / avgScale) * 100.0;
      if (diffPct > maxDiff) maxDiff = diffPct;
    }

    return (
      metersPerPixel: avgScale,
      scaleAnisotropyPercent: maxDiff,
    );
  }

  static double measureDistanceMeters({
    required Point2D a,
    required Point2D b,
    required double metersPerPixel,
  }) {
    return a.distanceTo(b) * metersPerPixel;
  }

  /// تقييم ما إذا كان التصوير الحالي قريباً بما يكفي لتحقيق دقة 2-5 سم
  /// عند مقاييس الرسم الكبيرة مثل 1:2000 أو 1:5000
  static OpticalFeasibilityReport evaluateAccuracyFeasibility({
    required double metersPerPixel,
    required int imageWidthPx,
    required double blueprintScaleDenominator,
    double subPixelPrecision = 0.15,
    double targetMaxErrorCm = 5.0,
  }) {
    final cmPerPx = metersPerPixel * 100.0;
    final subPxCm = cmPerPx * subPixelPrecision;

    // أقصى عرض ورقة بالسنتيمتر يحقق <= targetMaxErrorCm عند دقة 0.15 بكسل
    final maxCmPerPx = targetMaxErrorCm / subPixelPrecision;
    final maxMmOnPaperPerPx = (maxCmPerPx * 10.0) / blueprintScaleDenominator;
    final recommendedSpanCm = (maxMmOnPaperPerPx * imageWidthPx) / 10.0;

    return OpticalFeasibilityReport(
      cmPerPixel: cmPerPx,
      subPixelResolutionCm: subPxCm,
      meetsTarget2to5Cm: subPxCm <= targetMaxErrorCm,
      recommendedMaxPaperSpanCm: recommendedSpanCm,
    );
  }
}
