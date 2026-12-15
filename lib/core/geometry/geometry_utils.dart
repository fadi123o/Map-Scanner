import 'dart:math' as math;
import 'scale_and_perspective.dart';

/// دوال هندسية خالصة (بدون واجهة) للمساحة والزوايا والتعامد والمنحنيات.
class GeometryUtils {
  /// المساحة الموقّعة بمعادلة Shoelace (موجبة عكس عقارب الساعة).
  static double polygonAreaSigned(List<Point2D> pts) {
    if (pts.length < 3) return 0.0;
    double sum = 0.0;
    for (int i = 0; i < pts.length; i++) {
      final a = pts[i];
      final b = pts[(i + 1) % pts.length];
      sum += a.x * b.y - b.x * a.y;
    }
    return sum / 2.0;
  }

  static double polygonArea(List<Point2D> pts) => polygonAreaSigned(pts).abs();

  static double polylineLength(List<Point2D> pts, {bool closed = false}) {
    if (pts.length < 2) return 0.0;
    double sum = 0.0;
    for (int i = 0; i + 1 < pts.length; i++) {
      sum += pts[i].distanceTo(pts[i + 1]);
    }
    if (closed && pts.length > 2) sum += pts.last.distanceTo(pts.first);
    return sum;
  }

  static double polygonPerimeter(List<Point2D> pts) => polylineLength(pts, closed: true);

  static bool pointInPolygon(Point2D p, List<Point2D> poly) {
    bool inside = false;
    for (int i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final a = poly[i];
      final b = poly[j];
      final crosses = (a.y > p.y) != (b.y > p.y) &&
          p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x;
      if (crosses) inside = !inside;
    }
    return inside;
  }

  static Point2D polygonCentroid(List<Point2D> pts) {
    final a = polygonAreaSigned(pts);
    if (pts.length < 3 || a.abs() < 1e-12) {
      double sx = 0, sy = 0;
      for (final p in pts) {
        sx += p.x;
        sy += p.y;
      }
      final n = math.max(1, pts.length);
      return Point2D(sx / n, sy / n);
    }
    double cx = 0, cy = 0;
    for (int i = 0; i < pts.length; i++) {
      final p = pts[i];
      final q = pts[(i + 1) % pts.length];
      final cross = p.x * q.y - q.x * p.y;
      cx += (p.x + q.x) * cross;
      cy += (p.y + q.y) * cross;
    }
    return Point2D(cx / (6 * a), cy / (6 * a));
  }

  /// نقطة داخل المضلع مناسبة لكتابة المساحة (حتى للأشكال المقعّرة).
  static Point2D polygonLabelPoint(List<Point2D> poly) {
    final c = polygonCentroid(poly);
    if (pointInPolygon(c, poly)) return c;

    double minY = double.infinity, maxY = -double.infinity;
    for (final p in poly) {
      minY = math.min(minY, p.y);
      maxY = math.max(maxY, p.y);
    }
    Point2D best = poly.first;
    double bestWidth = -1;
    for (int s = 1; s <= 9; s++) {
      final y = minY + (maxY - minY) * s / 10.0;
      final xs = <double>[];
      for (int i = 0, j = poly.length - 1; i < poly.length; j = i++) {
        final a = poly[i];
        final b = poly[j];
        if ((a.y > y) != (b.y > y)) {
          xs.add(a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y));
        }
      }
      xs.sort();
      for (int k = 0; k + 1 < xs.length; k += 2) {
        final w = xs[k + 1] - xs[k];
        if (w > bestWidth) {
          bestWidth = w;
          best = Point2D((xs[k] + xs[k + 1]) / 2.0, y);
        }
      }
    }
    return best;
  }

  /// يجعل زاوية النص مقروءة دائماً من اليسار لليمين: ضمن (-90°, 90°].
  static double readableAngle(double angle) {
    var a = angle;
    while (a > math.pi / 2 + 1e-9) {
      a -= math.pi;
    }
    while (a <= -math.pi / 2 + 1e-9) {
      a += math.pi;
    }
    return a;
  }

  /// تعامد (Ortho): إسقاط النقطة على أقرب محور أفقي/رأسي يمر بآخر نقطة.
  static Point2D orthoConstrain(Point2D last, Point2D raw) {
    final dx = (raw.x - last.x).abs();
    final dy = (raw.y - last.y).abs();
    return dx >= dy ? Point2D(raw.x, last.y) : Point2D(last.x, raw.y);
  }

  /// إسقاط النقطة على الاتجاه (dx,dy) المار بالنقطة origin.
  static Point2D projectOnDirection(Point2D origin, Point2D raw, double dx, double dy) {
    final len2 = dx * dx + dy * dy;
    if (len2 < 1e-12) return raw;
    final t = ((raw.x - origin.x) * dx + (raw.y - origin.y) * dy) / len2;
    return Point2D(origin.x + dx * t, origin.y + dy * t);
  }

  /// الزاوية (بالدرجات) عند الرأس v بين الشعاعين v→a و v→b، ضمن [0,180].
  static double angleDegrees(Point2D a, Point2D v, Point2D b) {
    final ux = a.x - v.x, uy = a.y - v.y;
    final wx = b.x - v.x, wy = b.y - v.y;
    final lu = math.sqrt(ux * ux + uy * uy);
    final lw = math.sqrt(wx * wx + wy * wy);
    if (lu < 1e-12 || lw < 1e-12) return 0.0;
    var c = (ux * wx + uy * wy) / (lu * lw);
    c = c.clamp(-1.0, 1.0);
    return math.acos(c) * 180.0 / math.pi;
  }

  static double distanceToSegment(Point2D p, Point2D a, Point2D b) {
    final dx = b.x - a.x, dy = b.y - a.y;
    final len2 = dx * dx + dy * dy;
    if (len2 < 1e-12) return p.distanceTo(a);
    final t = (((p.x - a.x) * dx + (p.y - a.y) * dy) / len2).clamp(0.0, 1.0);
    return p.distanceTo(Point2D(a.x + dx * t, a.y + dy * t));
  }

  /// منحنى Catmull-Rom يمر بجميع النقاط المعطاة.
  static List<Point2D> catmullRom(
    List<Point2D> pts, {
    int samplesPerSegment = 12,
    bool closed = false,
  }) {
    if (pts.length < 3) return List<Point2D>.from(pts);
    final n = pts.length;
    Point2D at(int i) {
      if (closed) return pts[((i % n) + n) % n];
      return pts[i.clamp(0, n - 1)];
    }

    final out = <Point2D>[];
    final segCount = closed ? n : n - 1;
    for (int i = 0; i < segCount; i++) {
      final p0 = at(i - 1), p1 = at(i), p2 = at(i + 1), p3 = at(i + 2);
      for (int s = 0; s < samplesPerSegment; s++) {
        final t = s / samplesPerSegment;
        final t2 = t * t, t3 = t2 * t;
        double f(double a, double b, double c, double d) =>
            0.5 * ((2 * b) + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3);
        out.add(Point2D(f(p0.x, p1.x, p2.x, p3.x), f(p0.y, p1.y, p2.y, p3.y)));
      }
    }
    out.add(closed ? pts.first : pts.last);
    return out;
  }

  /// أقرب نقطة على القطعة [a, b] إلى النقطة [p] (تُستخدم لالتقاط العمود الساقط).
  static Point2D closestPointOnSegment(Point2D p, Point2D a, Point2D b) {
    final dx = b.x - a.x, dy = b.y - a.y;
    final len2 = dx * dx + dy * dy;
    if (len2 < 1e-12) return a;
    final t = (((p.x - a.x) * dx + (p.y - a.y) * dy) / len2).clamp(0.0, 1.0);
    return Point2D(a.x + dx * t, a.y + dy * t);
  }

  /// نقطة تقاطع القطعتين [a, b] و [c, d] إن وُجدت.
  static Point2D? segmentIntersection(Point2D a, Point2D b, Point2D c, Point2D d) {
    final rX = b.x - a.x, rY = b.y - a.y;
    final sX = d.x - c.x, sY = d.y - c.y;
    final denom = rX * sY - rY * sX;
    if (denom.abs() < 1e-9) return null;
    final qpx = c.x - a.x, qpy = c.y - a.y;
    final t = (qpx * sY - qpy * sX) / denom;
    final u = (qpx * rY - qpy * rX) / denom;
    if (t >= -1e-6 && t <= 1.0 + 1e-6 && u >= -1e-6 && u <= 1.0 + 1e-6) {
      return Point2D(a.x + t * rX, a.y + t * rY);
    }
    return null;
  }

  /// إزاحة قطعة مستقيمة موازياً بمقدار [offsetPx] بكسل (موجب لليسار، سالب لليمين).
  static (Point2D, Point2D) offsetSegment(Point2D a, Point2D b, double offsetPx) {
    final dx = b.x - a.x, dy = b.y - a.y;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-9) return (a, b);
    final nx = -dy / len;
    final ny = dx / len;
    return (
      Point2D(a.x + nx * offsetPx, a.y + ny * offsetPx),
      Point2D(b.x + nx * offsetPx, b.y + ny * offsetPx),
    );
  }

  /// تقسيم قطعة إلى [parts] أجزاء متساوية وإرجاع نقاط التقسيم الداخلية.
  static List<Point2D> divideSegment(Point2D a, Point2D b, int parts) {
    if (parts < 2) return const [];
    final out = <Point2D>[];
    for (int i = 1; i < parts; i++) {
      final t = i / parts;
      out.add(Point2D(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t));
    }
    return out;
  }

  /// تقسيم مضلع إلى جزأين عبر الخط المار بالنقطتين [l1] و [l2].
  static (List<Point2D>, List<Point2D>)? splitPolygonByLine(
    List<Point2D> poly,
    Point2D l1,
    Point2D l2,
  ) {
    if (poly.length < 3 || l1.distanceTo(l2) < 1e-6) return null;
    final dx = l2.x - l1.x;
    final dy = l2.y - l1.y;

    double side(Point2D p) => dx * (p.y - l1.y) - dy * (p.x - l1.x);

    List<Point2D> clip(bool keepPositive) {
      final out = <Point2D>[];
      for (int i = 0; i < poly.length; i++) {
        final curr = poly[i];
        final prev = poly[(i - 1 + poly.length) % poly.length];
        final sCurr = side(curr);
        final sPrev = side(prev);
        final inCurr = keepPositive ? sCurr >= -1e-9 : sCurr <= 1e-9;
        final inPrev = keepPositive ? sPrev >= -1e-9 : sPrev <= 1e-9;

        if (inCurr != inPrev) {
          final denom = sPrev - sCurr;
          if (denom.abs() > 1e-12) {
            final t = sPrev / denom;
            out.add(Point2D(
              prev.x + t * (curr.x - prev.x),
              prev.y + t * (curr.y - prev.y),
            ));
          }
        }
        if (inCurr) out.add(curr);
      }
      return out;
    }

    final p1 = clip(true);
    final p2 = clip(false);
    if (p1.length < 3 || p2.length < 3) return null;
    if (polygonArea(p1) < 1e-6 || polygonArea(p2) < 1e-6) return null;
    return (p1, p2);
  }

  /// حساب زوايا الرؤوس الداخلية (بالدرجات) لمضلع مغلق.
  static List<double> polygonInteriorAngles(List<Point2D> poly) {
    if (poly.length < 3) return const [];
    final n = poly.length;
    final out = <double>[];
    for (int i = 0; i < n; i++) {
      final prev = poly[(i - 1 + n) % n];
      final curr = poly[i];
      final next = poly[(i + 1) % n];
      out.add(angleDegrees(prev, curr, next));
    }
    return out;
  }
}
