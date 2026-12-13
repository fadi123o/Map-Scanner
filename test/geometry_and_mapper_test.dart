import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:planmeter_offline/core/geometry/coordinate_mapper.dart';
import 'package:planmeter_offline/core/geometry/scale_and_perspective.dart';
import 'package:planmeter_offline/core/geometry/tilt_rectifier.dart';

void main() {
  group('ScaleCalculator, TiltRectifier & CoordinateMapper Tests', () {
    test('حساب المقياس من القياسات المرجعية اليدوية', () {
      const ref = ReferenceMeasurement(
        p1Px: const Point2D(100, 200),
        p2Px: const Point2D(1100, 200),
        realLengthMeters: 20.0,
      );
      final res = ScaleCalculator.computeFromReferences([ref]);
      expect(res.metersPerPixel, closeTo(0.02, 1e-6));
    });

    test('تصحيح ميلان الورقة تلقائياً من 4 قياسات مرجعية (محاكاة ميلان 10 درجات)', () {
      const int w = 2000;
      const int h = 1500;
      const double f = 2400.0;
      const double cx = 1000.0;
      const double cy = 750.0;

      // محاكاة ورقة مائلة بمقدار 10° Pitch و -6° Roll
      Point2D projectTilted(double x, double y) {
        const a = 10.0 * math.pi / 180.0;
        const b = -6.0 * math.pi / 180.0;
        final ca = math.cos(a), sa = math.sin(a);
        final cb = math.cos(b), sb = math.sin(b);

        final nx = (x - cx) / f;
        final ny = (y - cy) / f;

        // تطبيق الدوران العكسي لمحاكاة التصوير المائل
        final rx = cb * nx + sb * sa * ny + sb * ca;
        final ry = ca * ny - sa;
        final rz = -sb * nx + cb * sa * ny + cb * ca;

        return Point2D(f * (rx / rz) + cx, f * (ry / rz) + cy);
      }

      // مستطيل حقيقي أبعاده 20م × 10م (0.02 م/بكسل)
      final tl = projectTilted(500, 500);
      final tr = projectTilted(1500, 500);
      final br = projectTilted(1500, 1000);
      final bl = projectTilted(500, 1000);

      final refs = [
        ReferenceMeasurement(p1Px: tl, p2Px: tr, realLengthMeters: 20.0),
        ReferenceMeasurement(p1Px: bl, p2Px: br, realLengthMeters: 20.0),
        ReferenceMeasurement(p1Px: tl, p2Px: bl, realLengthMeters: 10.0),
        ReferenceMeasurement(p1Px: tr, p2Px: br, realLengthMeters: 10.0),
      ];

      final rectified = TiltRectifier.solveFromLineMeasurements(
        measurements: refs,
        imageWidth: w,
        imageHeight: h,
      );

      expect(rectified.rmsErrorAfterCm, lessThan(1.0));
      expect(rectified.rmsErrorAfterCm, lessThan(rectified.rmsErrorBeforeCm));
    });

    test('تحويل هلمرت الثنائي لنقطتين (2-Point Helmert)', () {
      const p1 = ControlPointPair(
        imagePx: const Point2D(0, 0),
        worldMeters: const Point2D(1000, 2000),
      );
      const p2 = ControlPointPair(
        imagePx: const Point2D(1000, 0),
        worldMeters: const Point2D(1000, 2050),
      );

      final transform = CoordinateMapper.fitTransform([p1, p2]);
      expect(transform.modelType, TransformModelType.helmert2D);

      final testWorld = transform.mapPixelToWorld(const Point2D(0, 500));
      expect(testWorld.x, closeTo(975.0, 1e-4));
      expect(testWorld.y, closeTo(2000.0, 1e-4));
    });

    test('تحويل أفيني لـ 3 نقاط مع حساب خطأ RMS', () {
      final pts = [
        const ControlPointPair(
          imagePx: const Point2D(100, 100),
          worldMeters: const Point2D(500.0, 1000.0),
        ),
        const ControlPointPair(
          imagePx: const Point2D(1100, 100),
          worldMeters: const Point2D(520.0, 1000.0),
        ),
        const ControlPointPair(
          imagePx: const Point2D(100, 600),
          worldMeters: const Point2D(500.0, 1010.0),
        ),
      ];

      final transform = CoordinateMapper.fitTransform(pts);
      expect(transform.modelType, TransformModelType.affine2D);
      expect(transform.rmsErrorCm, lessThan(0.1));

      final extracted = transform.mapPixelToWorld(const Point2D(600, 350));
      expect(extracted.x, closeTo(510.0, 1e-4));
      expect(extracted.y, closeTo(1005.0, 1e-4));
    });
  });
}
