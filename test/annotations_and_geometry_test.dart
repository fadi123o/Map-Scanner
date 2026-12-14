import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:planmeter_offline/core/geometry/geometry_utils.dart';
import 'package:planmeter_offline/core/geometry/scale_and_perspective.dart';
import 'package:planmeter_offline/core/models/annotations.dart';
import 'package:planmeter_offline/core/storage/file_saver_service.dart';

void main() {
  group('المساحة', () {
    test('مستطيل 10×5 = 50 والمحيط 30', () {
      final r = [const Point2D(0, 0), const Point2D(10, 0), const Point2D(10, 5), const Point2D(0, 5)];
      expect(GeometryUtils.polygonArea(r), closeTo(50, 1e-9));
      expect(GeometryUtils.polygonPerimeter(r), closeTo(30, 1e-9));
    });

    test('ترتيب الرؤوس لا يغيّر القيمة المطلقة', () {
      final cw = [const Point2D(0, 0), const Point2D(0, 4), const Point2D(3, 0)];
      expect(GeometryUtils.polygonArea(cw), closeTo(6, 1e-9));
    });

    test('نقطة كتابة المساحة داخل مضلع مقعّر (شكل L)', () {
      final l = [
        const Point2D(0, 0), const Point2D(10, 0), const Point2D(10, 2),
        const Point2D(2, 2), const Point2D(2, 10), const Point2D(0, 10),
      ];
      final p = GeometryUtils.polygonLabelPoint(l);
      expect(GeometryUtils.pointInPolygon(p, l), isTrue);
    });

    test('أقل من 3 نقاط = صفر', () {
      expect(GeometryUtils.polygonArea([const Point2D(0, 0), const Point2D(1, 1)]), 0);
    });
  });

  group('الزوايا والقيود', () {
    test('زاوية قائمة', () {
      expect(
        GeometryUtils.angleDegrees(const Point2D(1, 0), const Point2D(0, 0), const Point2D(0, 1)),
        closeTo(90, 1e-9),
      );
    });

    test('Ortho يسقط على المحور الأقرب', () {
      final p = GeometryUtils.orthoConstrain(const Point2D(5, 5), const Point2D(20, 6));
      expect(p.x, 20);
      expect(p.y, 5);
      final q = GeometryUtils.orthoConstrain(const Point2D(5, 5), const Point2D(6, -9));
      expect(q.x, 5);
      expect(q.y, -9);
    });

    test('التوازي: الإسقاط على اتجاه الخط المرجعي', () {
      final p = GeometryUtils.projectOnDirection(const Point2D(0, 0), const Point2D(10, 3), 1, 1);
      expect(p.x, closeTo(6.5, 1e-9));
      expect(p.y, closeTo(6.5, 1e-9));
    });

    test('العمودي: ناتج الضرب القياسي مع المرجع = 0', () {
      const refDx = 4.0, refDy = 1.0;
      final p = GeometryUtils.projectOnDirection(const Point2D(0, 0), const Point2D(7, 7), -refDy, refDx);
      expect(p.x * refDx + p.y * refDy, closeTo(0, 1e-9));
    });

    test('زاوية النص مقروءة دائماً', () {
      for (double a = -math.pi; a <= math.pi; a += 0.1) {
        final r = GeometryUtils.readableAngle(a);
        expect(r > -math.pi / 2 - 1e-6 && r <= math.pi / 2 + 1e-6, isTrue);
      }
    });
  });

  group('المنحنيات', () {
    test('Catmull-Rom يمر بالنقاط المعطاة', () {
      final pts = [const Point2D(0, 0), const Point2D(5, 5), const Point2D(10, 0), const Point2D(15, 5)];
      final c = GeometryUtils.catmullRom(pts, samplesPerSegment: 8);
      for (final p in pts) {
        expect(c.any((q) => q.distanceTo(p) < 1e-9), isTrue);
      }
    });

    test('المسافة إلى القطعة', () {
      expect(
        GeometryUtils.distanceToSegment(const Point2D(5, 3), const Point2D(0, 0), const Point2D(10, 0)),
        closeTo(3, 1e-9),
      );
    });
  });

  group('النماذج والحفظ', () {
    test('AnnotationSet يُسلسل ويُسترجع كاملاً', () {
      final set = AnnotationSet(
        coordLabels: [CoordLabel(anchor: const Point2D(1, 2), offset: const Point2D(3, -4))],
        areas: [AreaShape([const Point2D(0, 0), const Point2D(1, 0), const Point2D(1, 1)])],
        shapes: [DrawShape(kind: DrawKind.spline, points: [const Point2D(0, 0), const Point2D(2, 2)], closed: true)],
        angles: [AngleMeasure(a: const Point2D(1, 0), vertex: const Point2D(0, 0), b: const Point2D(0, 1))],
      );
      final back = AnnotationSet.fromJson(set.toJson());
      expect(back.coordLabels.single.offset.y, -4);
      expect(back.areas.single.points.length, 3);
      expect(back.shapes.single.kind, DrawKind.spline);
      expect(back.shapes.single.closed, isTrue);
      expect(back.angles.single.vertex.x, 0);
    });

    test('clone مستقل عن الأصل (للتراجع)', () {
      final a = AnnotationSet(areas: [AreaShape([const Point2D(0, 0)])]);
      final b = a.clone();
      b.areas.first.points.add(const Point2D(1, 1));
      expect(a.areas.first.points.length, 1);
    });

    test('fromJson(null) يعطي مجموعة فارغة', () {
      expect(AnnotationSet.fromJson(null).isEmpty, isTrue);
    });

    test('تنظيف اسم الملف', () {
      expect(FileSaverService.sanitizeFileName('a/b:c*d'), 'a_b_c_d');
      expect(FileSaverService.sanitizeFileName('   '), 'Scanner_Map');
      expect(FileSaverService.mimeForExtension('DXF'), 'application/dxf');
    });
  });
}
