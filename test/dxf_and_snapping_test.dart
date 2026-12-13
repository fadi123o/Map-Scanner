import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:planmeter_offline/core/export/dxf_service.dart';
import 'package:planmeter_offline/core/vision/blueprint_processor.dart';

void main() {
  group('DXF Parser & Synthetic Sub-Pixel Snapping Tests', () {
    test('تحليل كيانات DXF الموسعة (LINE, LWPOLYLINE, CIRCLE, TEXT)', () {
      const sampleDxf = '''
0
SECTION
2
ENTITIES
0
LINE
8
WALLS
10
0.0
20
0.0
11
10.0
21
0.0
0
LWPOLYLINE
8
PLOT
70
1
10
0.0
20
0.0
10
5.0
20
0.0
10
5.0
20
5.0
0
CIRCLE
8
COLS
10
2.5
20
2.5
40
1.0
0
TEXT
8
LABELS
10
1.0
20
1.0
1
PLOT_A
0
ENDSEC
0
EOF
''';

      final parsed = DxfService.parseDxfContent(sampleDxf);
      expect(parsed.lines.length, greaterThanOrEqualTo(1 + 3 + 24));
      expect(parsed.texts.length, 1);
      expect(parsed.texts.first.text, 'PLOT_A');
    });

    test('الالتقاط دون البكسل وكشف العقد على مصفوفة خام اصطناعية', () {
      const w = 20;
      const h = 20;
      final gray = Uint8List(w * h)..fillRange(0, w * h, 255);
      final skel = Uint8List(w * h);

      // رسم خط أفقي في الصف y=10 (بسماكة غير متماثلة في الرمادي لاختبار دون البكسل)
      for (int x = 3; x <= 16; x++) {
        skel[10 * w + x] = 255;
        gray[10 * w + x] = 20;
        gray[11 * w + x] = 100; // حبر إضافي نحو y=11
      }

      final snapped = BlueprintProcessor.snapToSubPixelFromRaw(
        rawSkeletonBytes: skel,
        rawGrayBytes: gray,
        width: w,
        height: h,
        tapX: 8.2,
        tapY: 9.0,
      );

      expect(snapped.snapped, isTrue);
      expect(snapped.y, greaterThan(10.0));
      expect(snapped.y, lessThan(10.6));

      final graph = BlueprintProcessor.detectNodesAndSegmentsFromRaw(
        rawSkeletonBytes: skel,
        width: w,
        height: h,
      );
      expect(graph.nodes.length, 2);
      expect(graph.segments.length, 1);
    });
  });
}
