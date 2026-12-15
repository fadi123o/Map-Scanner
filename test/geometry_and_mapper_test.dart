import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:planmeter_offline/core/geometry/coordinate_mapper.dart';
import 'package:planmeter_offline/core/geometry/geometry_utils.dart';
import 'package:planmeter_offline/core/geometry/scale_and_perspective.dart';
import 'package:planmeter_offline/core/geometry/tilt_rectifier.dart';

void main() {
  group('ScaleCalculator, TiltRectifier & CoordinateMapper Tests', () {
    test('حساب المقياس من القياسات المرجعية اليدوية', () {
      const ref = ReferenceMeasurement(
        p1Px: Point2D(100, 200),
        p2Px: Point2D(1100, 200),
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

      Point2D projectTilted(double x, double y) {
        const a = 10.0 * math.pi / 180.0;
        const b = -6.0 * math.pi / 180.0;
        final ca = math.cos(a), sa = math.sin(a);
        final cb = math.cos(b), sb = math.sin(b);

        final nx = (x - cx) / f;
        final ny = (y - cy) / f;

        final rx = cb * nx + sb * sa * ny + sb * ca;
        final ry = ca * ny - sa;
        final rz = -sb * nx + cb * sa * ny + cb * ca;

        return Point2D(f * (rx / rz) + cx, f * (ry / rz) + cy);
      }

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

    test('تحويل هلمرت بالمربعات الصغرى مع إحداثيات UTM كبيرة وبقايا كل نقطة', () {
      const pts = [
        ControlPointPair(
          imagePx: Point2D(100, 600),
          worldMeters: Point2D(500000.0, 3500000.0),
        ),
        ControlPointPair(
          imagePx: Point2D(1100, 600),
          worldMeters: Point2D(500020.0, 3500000.0),
        ),
        ControlPointPair(
          imagePx: Point2D(100, 100),
          worldMeters: Point2D(500000.0, 3500010.0),
        ),
      ];

      final transform = CoordinateMapper.fitTransform(pts, preferHelmert: true);
      expect(transform.modelType, TransformModelType.helmert2D);
      expect(transform.yInverted, isTrue);
      expect(transform.rmsErrorCm, lessThan(0.1));
      expect(transform.pointResidualsCm.length, 3);

      // التحقق من التحويل العكسي (من UTM إلى البكسل) لرسم DXF
      final backPx = transform.mapWorldToPixel(const Point2D(500010.0, 3500005.0));
      expect(backPx.x, closeTo(600.0, 1e-3));
      expect(backPx.y, closeTo(350.0, 1e-3));
    });

    test('كشف تحذير نقاط التحكم المتقاربة أو على استقامة واحدة', () {
      const collinearPts = [
        ControlPointPair(imagePx: Point2D(100, 100), worldMeters: Point2D(0, 0)),
        ControlPointPair(imagePx: Point2D(200, 200), worldMeters: Point2D(10, 10)),
        ControlPointPair(imagePx: Point2D(300, 300), worldMeters: Point2D(20, 20)),
      ];

      final transform = CoordinateMapper.fitTransform(collinearPts, preferHelmert: true);
      expect(transform.warnings, isNotEmpty);
    });

    test('Homography RANSAC يقاوم نقطة شاذة من بين 5 نقاط', () {
      const pts = [
        ControlPointPair(imagePx: Point2D(0, 1000), worldMeters: Point2D(0, 0)),
        ControlPointPair(imagePx: Point2D(1000, 1000), worldMeters: Point2D(100, 0)),
        ControlPointPair(imagePx: Point2D(1000, 0), worldMeters: Point2D(100, 100)),
        ControlPointPair(imagePx: Point2D(0, 0), worldMeters: Point2D(0, 100)),
        // نقطة خامسة بها ضوضاء شاذة
        ControlPointPair(imagePx: Point2D(500, 500), worldMeters: Point2D(58, 42)),
      ];

      final transform = CoordinateMapper.fitTransform(
        pts,
        preferHelmert: false,
        useHomographyRansac: true,
        invertY: true,
      );
      expect(transform.modelType, TransformModelType.homographyRansac);
      final center = transform.mapPixelToWorld(const Point2D(500, 500));
      expect(center.x, closeTo(50.0, 1.5));
      expect(center.y, closeTo(50.0, 1.5));
    });

    test('تصحيح ميلان الورقة المشترك من نقاط التحكم الإحداثية دون خطوط مرجعية', () {
      const int w = 2000;
      const int h = 1500;
      const double f = 2400.0;
      const double cx = 1000.0;
      const double cy = 750.0;

      Point2D projectTilted(double x, double y) {
        const a = 8.0 * math.pi / 180.0;
        const b = -5.0 * math.pi / 180.0;
        final ca = math.cos(a), sa = math.sin(a);
        final cb = math.cos(b), sb = math.sin(b);
        final nx = (x - cx) / f;
        final ny = (y - cy) / f;
        final rx = cb * nx + sb * sa * ny + sb * ca;
        final ry = ca * ny - sa;
        final rz = -sb * nx + cb * sa * ny + cb * ca;
        return Point2D(f * (rx / rz) + cx, f * (ry / rz) + cy);
      }

      final cps = [
        ControlPointPair(imagePx: projectTilted(500, 500), worldMeters: const Point2D(0, 10)),
        ControlPointPair(imagePx: projectTilted(1500, 500), worldMeters: const Point2D(20, 10)),
        ControlPointPair(imagePx: projectTilted(1500, 1000), worldMeters: const Point2D(20, 0)),
        ControlPointPair(imagePx: projectTilted(500, 1000), worldMeters: const Point2D(0, 0)),
      ];

      final rectified = TiltRectifier.solveFromCombinedData(
        controlPoints: cps,
        imageWidth: w,
        imageHeight: h,
      );

      expect(rectified.rmsErrorAfterCm, lessThan(1.0));
      expect(rectified.rmsErrorAfterCm, lessThan(rectified.rmsErrorBeforeCm));
    });

    test('أدوات CAD المتقدمة: الإزاحة الموازية والتقسيم وتقسيم المضلع', () {
      final off = GeometryUtils.offsetSegment(const Point2D(0, 0), const Point2D(100, 0), 20);
      expect(off.$1.y, closeTo(20.0, 1e-6));
      expect(off.$2.y, closeTo(20.0, 1e-6));

      final divs = GeometryUtils.divideSegment(const Point2D(0, 0), const Point2D(100, 0), 4);
      expect(divs.length, 3);
      expect(divs[1].x, closeTo(50.0, 1e-6));

      final square = [
        const Point2D(0, 0),
        const Point2D(10, 0),
        const Point2D(10, 10),
        const Point2D(0, 10),
      ];
      final split = GeometryUtils.splitPolygonByLine(
        square,
        const Point2D(5, -5),
        const Point2D(5, 15),
      );
      expect(split, isNotNull);
      expect(GeometryUtils.polygonArea(split!.$1), closeTo(50.0, 1e-6));
      expect(GeometryUtils.polygonArea(split.$2), closeTo(50.0, 1e-6));
    });

    test('فحص انكماش المحورين وتشخيص الأخطاء', () {
      final refs = [
        const ReferenceMeasurement(
          p1Px: Point2D(0, 0),
          p2Px: Point2D(1000, 0),
          realLengthMeters: 10.0,
        ),
        const ReferenceMeasurement(
          p1Px: Point2D(0, 0),
          p2Px: Point2D(0, 1050),
          realLengthMeters: 10.0,
        ),
      ];
      final aniso = TiltRectifier.checkAnisotropicScale(refs, imageWidth: 2000, imageHeight: 2000);
      expect(aniso, isNotNull);
      expect(aniso!.diffPercent, greaterThan(4.0));
    });
  });
}
