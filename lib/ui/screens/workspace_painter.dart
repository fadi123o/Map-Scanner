import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/export/dxf_service.dart';
import '../../core/geometry/coordinate_mapper.dart';
import '../../core/geometry/geometry_utils.dart';
import '../../core/geometry/scale_and_perspective.dart';
import '../../core/models/annotations.dart';
import '../../core/theme/app_theme.dart';
import '../../core/vision/blueprint_processor.dart';

const Color kCoordColor = Color(0xFFB794F4);
const Color kAreaColor = Color(0xFFFBBF24);
const Color kDrawColor = Color(0xFFFF7A59);
const Color kAngleColor = Color(0xFF34D399);

/// الطبقة التي ترسم كل شيء فوق صورة المخطط.
class BlueprintOverlayPainter extends CustomPainter {
  final Size imageSize;
  final double zoomScale;
  final List<Point2D> activeTaps;
  final List<ReferenceMeasurement> references;
  final List<(Point2D, Point2D, double)> measuredSegments;
  final (Point2D, Point2D, double)? pendingMeasurement;
  final List<ControlPointPair> controlPoints;
  final DetectedVectorGraph? detectedGraph;
  final bool showNodes;
  final bool showMeasurementsLayer;
  final bool showDrawingsLayer;
  final bool showAreasLayer;
  final bool showDxfLayer;
  final DxfDrawingData? importedDxf;
  final CoordinateTransformResult? worldTransform;

  final AnnotationSet annotations;
  final List<Point2D> areaDraft;
  final List<Point2D> drawDraft;
  final DrawKind drawDraftKind;
  final (Point2D, Point2D)? constraintRef;

  /// طول بالأمتار بين نقطتين (أو null إن لم تُعاير).
  final double? Function(Point2D, Point2D) lengthMeters;
  /// مساحة بالمتر المربع (أو null).
  final double? Function(List<Point2D>) areaM2;
  /// نص الإحداثيات الحي لنقطة (أو null).
  final String? Function(Point2D) coordText;

  // معاينة التثبيت بالمهلة
  final Point2D? holdPoint;
  final double holdProgress;
  final String? holdText;
  final Point2D? grabbedPoint;

  const BlueprintOverlayPainter({
    required this.imageSize,
    required this.zoomScale,
    required this.activeTaps,
    required this.references,
    required this.measuredSegments,
    required this.pendingMeasurement,
    required this.controlPoints,
    required this.detectedGraph,
    required this.showNodes,
    this.showMeasurementsLayer = true,
    this.showDrawingsLayer = true,
    this.showAreasLayer = true,
    this.showDxfLayer = true,
    required this.importedDxf,
    required this.worldTransform,
    required this.annotations,
    required this.areaDraft,
    required this.drawDraft,
    required this.drawDraftKind,
    required this.constraintRef,
    required this.lengthMeters,
    required this.areaM2,
    required this.coordText,
    required this.holdPoint,
    required this.holdProgress,
    required this.holdText,
    required this.grabbedPoint,
  });

  Offset _toCanvas(Point2D pt, Size canvasSize) {
    final scale = math.min(canvasSize.width / imageSize.width, canvasSize.height / imageSize.height);
    final dx = (canvasSize.width - imageSize.width * scale) / 2.0;
    final dy = (canvasSize.height - imageSize.height * scale) / 2.0;
    return Offset(pt.x * scale + dx, pt.y * scale + dy);
  }

  void _crosshair(Canvas canvas, Offset c, Color color) {
    final r = 1.6 / zoomScale;
    final arm = 5.5 / zoomScale;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.1 / zoomScale
      ..style = PaintingStyle.stroke;
    canvas.drawLine(Offset(c.dx - arm, c.dy), Offset(c.dx + arm, c.dy), paint);
    canvas.drawLine(Offset(c.dx, c.dy - arm), Offset(c.dx, c.dy + arm), paint);
    canvas.drawCircle(c, r, Paint()..color = color);
  }

  TextPainter _tp(String text, double fontSize, Color color,
      {FontWeight weight = FontWeight.w600, TextAlign align = TextAlign.center}) {
    return TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: color, fontSize: fontSize / zoomScale, fontWeight: weight, height: 1.15),
      ),
      textAlign: align,
      textDirection: TextDirection.ltr,
    )..layout();
  }

  void _boxedText(Canvas canvas, TextPainter tp, Offset center, Color border) {
    final pad = 3.0 / zoomScale;
    final rect = Rect.fromCenter(
      center: center,
      width: tp.width + pad * 2,
      height: tp.height + pad * 2,
    );
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(4 / zoomScale));
    canvas.drawRRect(rrect, Paint()..color = const Color(0xCC0B111E));
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = border.withAlpha(200)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8 / zoomScale,
    );
    tp.paint(canvas, Offset(center.dx - tp.width / 2, center.dy - tp.height / 2));
  }

  /// نص المسافة فوق الخط ومائل بزاويته (أسلوب أوتوكاد) ومقروء دائماً.
  void _dimension(Canvas canvas, Offset a, Offset b, String text, Color color) {
    final mid = Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
    final ang = GeometryUtils.readableAngle(math.atan2(b.dy - a.dy, b.dx - a.dx));
    final tp = _tp(text, 11, color, weight: FontWeight.w700);
    final gap = 3.5 / zoomScale;
    canvas.save();
    canvas.translate(mid.dx, mid.dy);
    canvas.rotate(ang);
    final pad = 2.0 / zoomScale;
    final rect = Rect.fromLTWH(-tp.width / 2 - pad, -tp.height - gap - pad, tp.width + pad * 2, tp.height + pad * 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(3 / zoomScale)),
      Paint()..color = const Color(0xAA0B111E),
    );
    tp.paint(canvas, Offset(-tp.width / 2, -tp.height - gap));
    canvas.restore();
  }

  String _fmtLen(double m) => '${m.toStringAsFixed(3)} m';

  void _segmentWithDimension(Canvas canvas, Size size, Point2D a, Point2D b, Paint paint, Color textColor,
      {String? overrideText}) {
    final ca = _toCanvas(a, size);
    final cb = _toCanvas(b, size);
    canvas.drawLine(ca, cb, paint);
    final len = lengthMeters(a, b);
    final text = overrideText ?? (len != null ? _fmtLen(len) : null);
    if (text != null) _dimension(canvas, ca, cb, text, textColor);
  }

  Path _pathOf(List<Point2D> pts, Size size, {bool closed = false}) {
    final path = Path();
    for (int i = 0; i < pts.length; i++) {
      final c = _toCanvas(pts[i], size);
      if (i == 0) {
        path.moveTo(c.dx, c.dy);
      } else {
        path.lineTo(c.dx, c.dy);
      }
    }
    if (closed) path.close();
    return path;
  }

  void _dashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    final total = (b - a).distance;
    if (total < 1e-6) return;
    final dash = 6.0 / zoomScale;
    final dir = (b - a) / total;
    double d = 0;
    while (d < total) {
      final e = math.min(d + dash, total);
      canvas.drawLine(a + dir * d, a + dir * e, paint);
      d += dash * 2;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (imageSize.width <= 0 || imageSize.height <= 0) return;
    final stroke = 1.3 / zoomScale;

    // ── العقد والخطوط الملتقطة تلقائياً (قابلة للإخفاء) ──
    if (detectedGraph != null && showNodes) {
      final graphPaint = Paint()
        ..color = AppTheme.accentEmerald.withAlpha(170)
        ..strokeWidth = 1.0 / zoomScale
        ..style = PaintingStyle.stroke;
      if (detectedGraph!.polylines.isNotEmpty) {
        for (final poly in detectedGraph!.polylines) {
          if (poly.length < 2) continue;
          canvas.drawPath(_pathOf(poly, size), graphPaint);
        }
      } else {
        for (final seg in detectedGraph!.segments) {
          canvas.drawLine(
            _toCanvas(detectedGraph!.nodes[seg.$1], size),
            _toCanvas(detectedGraph!.nodes[seg.$2], size),
            graphPaint,
          );
        }
      }
      for (final node in detectedGraph!.nodes) {
        _crosshair(canvas, _toCanvas(node, size), AppTheme.accentEmerald);
      }
    }

    // ── ملف DXF المستورد ──
    if (showDxfLayer && importedDxf != null && worldTransform != null) {
      final dxfPaint = Paint()
        ..color = const Color(0xFFFF40FF)
        ..strokeWidth = 1.4 / zoomScale;
      for (final line in importedDxf!.lines) {
        canvas.drawLine(
          _toCanvas(worldTransform!.mapWorldToPixel(line.start), size),
          _toCanvas(worldTransform!.mapWorldToPixel(line.end), size),
          dxfPaint,
        );
      }
      for (final pt in importedDxf!.points) {
        _crosshair(canvas, _toCanvas(worldTransform!.mapWorldToPixel(pt), size), const Color(0xFFFF40FF));
      }
      for (final txt in importedDxf!.texts) {
        _tp(txt.text, 10, const Color(0xFFFF80FF), weight: FontWeight.bold)
            .paint(canvas, _toCanvas(worldTransform!.mapWorldToPixel(txt.position), size));
      }
    }

    // ── المساحات ──
    if (showAreasLayer) {
      for (final area in annotations.areas) {
      if (area.points.length < 3) continue;
      final path = _pathOf(area.points, size, closed: true);
      canvas.drawPath(path, Paint()..color = kAreaColor.withAlpha(38));
      canvas.drawPath(
        path,
        Paint()
          ..color = kAreaColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke * 1.2
          ..strokeJoin = StrokeJoin.round,
      );
      for (final p in area.points) {
        _crosshair(canvas, _toCanvas(p, size), kAreaColor);
      }
        _areaLabel(canvas, size, area.points);
      }
    }

    // ── مسودة المساحة الجارية ──
    if (areaDraft.isNotEmpty) {
      final paint = Paint()
        ..color = kAreaColor
        ..strokeWidth = stroke
        ..style = PaintingStyle.stroke;
      if (areaDraft.length >= 2) canvas.drawPath(_pathOf(areaDraft, size), paint);
      if (areaDraft.length >= 3) {
        _dashedLine(canvas, _toCanvas(areaDraft.last, size), _toCanvas(areaDraft.first, size), paint);
      }
      for (final p in areaDraft) {
        _crosshair(canvas, _toCanvas(p, size), kAreaColor);
      }
      if (areaDraft.length >= 3) _areaLabel(canvas, size, areaDraft);
    }

    // ── الرسومات (خطوط/منحنيات) ──
    final drawPaint = Paint()
      ..color = kDrawColor
      ..strokeWidth = stroke * 1.2
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    if (showDrawingsLayer) {
      for (final shape in annotations.shapes) {
        _drawShape(canvas, size, shape.points, shape.kind, shape.closed, drawPaint, false);
      }
    }
    if (drawDraft.isNotEmpty) {
      _drawShape(canvas, size, drawDraft, drawDraftKind, false, drawPaint, true);
    }

    // معاينة الخط المطاطي من آخر نقطة إلى مؤشر التثبيت
    if (holdPoint != null && drawDraft.isNotEmpty) {
      final last = drawDraft.last;
      _dashedLine(canvas, _toCanvas(last, size), _toCanvas(holdPoint!, size),
          Paint()..color = kDrawColor.withAlpha(200)..strokeWidth = stroke);
      final len = lengthMeters(last, holdPoint!);
      if (len != null) {
        _dimension(canvas, _toCanvas(last, size), _toCanvas(holdPoint!, size), _fmtLen(len), kDrawColor);
      }
    }

    if (constraintRef != null) {
      canvas.drawLine(
        _toCanvas(constraintRef!.$1, size),
        _toCanvas(constraintRef!.$2, size),
        Paint()
          ..color = AppTheme.accentCyan.withAlpha(150)
          ..strokeWidth = stroke * 3.2
          ..strokeCap = StrokeCap.round,
      );
    }

    // ── الزوايا ──
    for (final ang in annotations.angles) {
      _angle(canvas, size, ang.a, ang.vertex, ang.b);
    }

    // ── القياسات المرجعية والمسافات ──
    final refPaint = Paint()..color = AppTheme.accentAmber..strokeWidth = stroke;
    if (showMeasurementsLayer) {
      for (final r in references) {
        _segmentWithDimension(canvas, size, r.p1Px, r.p2Px, refPaint, AppTheme.accentAmber,
            overrideText: _fmtLen(r.realLengthMeters));
        _crosshair(canvas, _toCanvas(r.p1Px, size), AppTheme.accentAmber);
        _crosshair(canvas, _toCanvas(r.p2Px, size), AppTheme.accentAmber);
      }
    }

    final measPaint = Paint()..color = AppTheme.accentCyan..strokeWidth = stroke;
    if (showMeasurementsLayer) {
      for (final seg in measuredSegments) {
        _segmentWithDimension(canvas, size, seg.$1, seg.$2, measPaint, AppTheme.accentCyan,
            overrideText: _fmtLen(seg.$3));
        _crosshair(canvas, _toCanvas(seg.$1, size), AppTheme.accentCyan);
        _crosshair(canvas, _toCanvas(seg.$2, size), AppTheme.accentCyan);
      }
    }

    if (pendingMeasurement != null) {
      _segmentWithDimension(
        canvas, size, pendingMeasurement!.$1, pendingMeasurement!.$2,
        Paint()..color = Colors.white..strokeWidth = stroke * 1.2, Colors.white,
        overrideText: _fmtLen(pendingMeasurement!.$3),
      );
      _crosshair(canvas, _toCanvas(pendingMeasurement!.$1, size), Colors.white);
      _crosshair(canvas, _toCanvas(pendingMeasurement!.$2, size), Colors.white);
    }

    for (final cp in controlPoints) {
      _crosshair(canvas, _toCanvas(cp.imagePx, size), AppTheme.accentEmerald);
    }
    for (final t in activeTaps) {
      _crosshair(canvas, _toCanvas(t, size), AppTheme.accentCoral);
    }

    // ── نصوص الإحداثيات (قابلة للسحب) ──
    for (final label in annotations.coordLabels) {
      final anchor = _toCanvas(label.anchor, size);
      final textPos = _toCanvas(
        Point2D(label.anchor.x + label.offset.x, label.anchor.y + label.offset.y),
        size,
      );
      final text = coordText(label.anchor) ?? 'x=${label.anchor.x.toStringAsFixed(1)}\ny=${label.anchor.y.toStringAsFixed(1)}';
      canvas.drawLine(anchor, textPos, Paint()..color = kCoordColor.withAlpha(180)..strokeWidth = 0.9 / zoomScale);
      _crosshair(canvas, anchor, kCoordColor);
      canvas.drawCircle(
        anchor,
        4.5 / zoomScale,
        Paint()
          ..color = kCoordColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.9 / zoomScale,
      );
      _boxedText(canvas, _tp(text, 10.5, Colors.white), textPos, kCoordColor);
    }

    // ── نقطة قيد السحب ──
    if (grabbedPoint != null) {
      final c = _toCanvas(grabbedPoint!, size);
      canvas.drawCircle(c, 13 / zoomScale, Paint()..color = Colors.white.withAlpha(40));
      canvas.drawCircle(
        c,
        13 / zoomScale,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4 / zoomScale,
      );
    }

    // ── معاينة التثبيت: مؤشر + حلقة تقدّم + الإحداثيات ──
    if (holdPoint != null) {
      final c = _toCanvas(holdPoint!, size);
      final r = 17 / zoomScale;
      canvas.drawCircle(c, r, Paint()..color = Colors.white.withAlpha(30));
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: r),
        -math.pi / 2,
        math.pi * 2 * holdProgress.clamp(0.0, 1.0),
        false,
        Paint()
          ..color = AppTheme.accentCyan
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 3 / zoomScale,
      );
      _crosshair(canvas, c, Colors.white);
      if (holdText != null) {
        final tp = _tp(holdText!, 11, Colors.white, weight: FontWeight.w700);
        _boxedText(canvas, tp, Offset(c.dx, c.dy - r - tp.height / 2 - 8 / zoomScale), AppTheme.accentCyan);
      }
    }
  }

  void _areaLabel(Canvas canvas, Size size, List<Point2D> pts) {
    final area = areaM2(pts);
    if (area == null) return;
    final lp = _toCanvas(GeometryUtils.polygonLabelPoint(pts), size);
    final dunum = area / 1000.0;
    final text = '${area.toStringAsFixed(2)} m²\n${dunum.toStringAsFixed(3)} دونم';
    var tp = _tp(text, 13, Colors.white, weight: FontWeight.w800);

    // تصغير الخط ليتسع داخل المضلع قدر الإمكان
    double minX = double.infinity, maxX = -double.infinity;
    for (final p in pts) {
      final c = _toCanvas(p, size);
      minX = math.min(minX, c.dx);
      maxX = math.max(maxX, c.dx);
    }
    final avail = (maxX - minX) * 0.9;
    if (tp.width > avail && avail > 0) {
      final k = (avail / tp.width).clamp(0.55, 1.0);
      tp = _tp(text, 13 * k, Colors.white, weight: FontWeight.w800);
    }
    _boxedText(canvas, tp, lp, kAreaColor);
  }

  void _drawShape(Canvas canvas, Size size, List<Point2D> pts, DrawKind kind, bool closed, Paint paint,
      bool draft) {
    if (pts.isEmpty) return;
    if (pts.length >= 2) {
      if (kind == DrawKind.spline && pts.length >= 3) {
        final sampled = GeometryUtils.catmullRom(pts, closed: closed);
        canvas.drawPath(_pathOf(sampled, size), paint);
        final total = _polylineMeters(sampled);
        if (total != null && sampled.length >= 2) {
          final k = (sampled.length - 1) ~/ 2;
          _dimension(canvas, _toCanvas(sampled[k], size), _toCanvas(sampled[k + 1], size), _fmtLen(total), kDrawColor);
        }
      } else {
        final all = closed && pts.length > 2 ? [...pts, pts.first] : pts;
        for (int i = 0; i + 1 < all.length; i++) {
          _segmentWithDimension(canvas, size, all[i], all[i + 1], paint, kDrawColor);
        }
      }
    }
    for (final p in pts) {
      _crosshair(canvas, _toCanvas(p, size), draft ? Colors.white : kDrawColor);
    }
  }

  double? _polylineMeters(List<Point2D> pts) {
    double sum = 0;
    for (int i = 0; i + 1 < pts.length; i++) {
      final d = lengthMeters(pts[i], pts[i + 1]);
      if (d == null) return null;
      sum += d;
    }
    return sum;
  }

  void _angle(Canvas canvas, Size size, Point2D a, Point2D v, Point2D b) {
    final ca = _toCanvas(a, size), cv = _toCanvas(v, size), cb = _toCanvas(b, size);
    final paint = Paint()
      ..color = kAngleColor
      ..strokeWidth = 1.3 / zoomScale
      ..style = PaintingStyle.stroke;
    canvas.drawLine(cv, ca, paint);
    canvas.drawLine(cv, cb, paint);
    final a1 = math.atan2(ca.dy - cv.dy, ca.dx - cv.dx);
    final a2 = math.atan2(cb.dy - cv.dy, cb.dx - cv.dx);
    var sweep = a2 - a1;
    while (sweep > math.pi) {
      sweep -= 2 * math.pi;
    }
    while (sweep < -math.pi) {
      sweep += 2 * math.pi;
    }
    final r = 22 / zoomScale;
    canvas.drawArc(Rect.fromCircle(center: cv, radius: r), a1, sweep, false, paint);
    final mid = a1 + sweep / 2;
    final deg = GeometryUtils.angleDegrees(a, v, b);
    final tp = _tp('${deg.toStringAsFixed(2)}°', 11, kAngleColor, weight: FontWeight.w800);
    _boxedText(canvas, tp, cv + Offset(math.cos(mid), math.sin(mid)) * (r + 16 / zoomScale), kAngleColor);
    for (final c in [ca, cv, cb]) {
      _crosshair(canvas, c, kAngleColor);
    }
  }

  @override
  bool shouldRepaint(covariant BlueprintOverlayPainter oldDelegate) => true;
}
