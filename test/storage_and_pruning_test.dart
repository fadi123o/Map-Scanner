import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:planmeter_offline/core/geometry/scale_and_perspective.dart';
import 'package:planmeter_offline/core/vision/blueprint_processor.dart';

void main() {
  test('تشذيب الفروع القصيرة (Spur Pruning) يزيل نتوءات الحبر الوهمية', () {
    const w = 30;
    const h = 30;
    final skel = Uint8List(w * h);

    // خط رئيسي أفقي بطول 20 بكسل عند y=15
    for (int x = 5; x <= 24; x++) {
      skel[15 * w + x] = 255;
    }
    // زائدة حبر قصيرة (Spur) بطول 3 بكسلات عند x=15 متجهة لأعلى
    skel[14 * w + 15] = 255;
    skel[13 * w + 15] = 255;
    skel[12 * w + 15] = 255;

    final graph = BlueprintProcessor.detectNodesAndSegmentsFromRaw(
      rawSkeletonBytes: skel,
      width: w,
      height: h,
      minSpurLengthPx: 8,
    );

    // بعد التشذيب يجب أن يبقى الخط الرئيسي فقط بعقدتي نهاية وخط واحد
    expect(graph.nodes.length, 2);
    expect(graph.segments.length, 1);
  });

  test('تبسيط Douglas-Peucker يختصر الخطوط المستقيمة ويحافظ على الزوايا', () {
    final straight = [
      const Point2D(0, 0),
      const Point2D(5, 0.2),
      const Point2D(10, -0.1),
      const Point2D(15, 0.15),
      const Point2D(20, 0),
    ];
    final simplifiedStraight = BlueprintProcessor.simplifyDouglasPeucker(straight, 1.0);
    expect(simplifiedStraight.length, 2);
    expect(simplifiedStraight.first.x, 0);
    expect(simplifiedStraight.last.x, 20);

    final lShape = [
      const Point2D(0, 0),
      const Point2D(10, 0),
      const Point2D(20, 0),
      const Point2D(20, 10),
      const Point2D(20, 20),
    ];
    final simplifiedL = BlueprintProcessor.simplifyDouglasPeucker(lShape, 1.5);
    expect(simplifiedL.length, 3);
    expect(simplifiedL[1].x, 20);
    expect(simplifiedL[1].y, 0);
  });

  test('تتبع المسارات يحافظ على انحناء أو زاوية الهيكل في polylines', () {
    const w = 30;
    const h = 30;
    final skel = Uint8List(w * h);

    // مسار على شكل حرف L: أفقي من (4,5) إلى (20,5) ثم عمودي إلى (20,22)
    for (int x = 4; x <= 20; x++) {
      skel[5 * w + x] = 255;
    }
    for (int y = 5; y <= 22; y++) {
      skel[y * w + 20] = 255;
    }

    final graph = BlueprintProcessor.detectNodesAndSegmentsFromRaw(
      rawSkeletonBytes: skel,
      width: w,
      height: h,
      minSpurLengthPx: 5,
      douglasPeuckerEpsilon: 1.5,
    );

    expect(graph.nodes.length, 2);
    expect(graph.polylines.length, 1);
    expect(graph.polylines.first.length, greaterThanOrEqualTo(3));
  });
}
