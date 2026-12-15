import '../geometry/scale_and_perspective.dart';

Map<String, dynamic> _pt(Point2D p) => {'x': p.x, 'y': p.y};
Point2D _ptFrom(dynamic m) => Point2D((m['x'] as num).toDouble(), (m['y'] as num).toDouble());

/// نص إحداثي مرتبط بنقطة؛ يمكن سحبه (offset بالبكسل) أو حذفه.
class CoordLabel {
  Point2D anchor;
  Point2D offset;
  CoordLabel({required this.anchor, this.offset = const Point2D(0, -40)});

  CoordLabel clone() => CoordLabel(anchor: anchor, offset: offset);
  Map<String, dynamic> toJson() => {'anchor': _pt(anchor), 'offset': _pt(offset)};
  factory CoordLabel.fromJson(Map<String, dynamic> j) =>
      CoordLabel(anchor: _ptFrom(j['anchor']), offset: _ptFrom(j['offset']));
}

/// مضلع مساحة؛ تُحسب المساحة حياً من رؤوسه.
class AreaShape {
  List<Point2D> points;
  AreaShape(this.points);

  AreaShape clone() => AreaShape(List<Point2D>.from(points));
  Map<String, dynamic> toJson() => {'points': points.map(_pt).toList()};
  factory AreaShape.fromJson(Map<String, dynamic> j) =>
      AreaShape((j['points'] as List).map(_ptFrom).toList());
}

enum DrawKind { polyline, spline }

class DrawShape {
  DrawKind kind;
  List<Point2D> points;
  bool closed;
  DrawShape({required this.kind, required this.points, this.closed = false});

  DrawShape clone() => DrawShape(kind: kind, points: List<Point2D>.from(points), closed: closed);
  Map<String, dynamic> toJson() =>
      {'kind': kind.name, 'closed': closed, 'points': points.map(_pt).toList()};
  factory DrawShape.fromJson(Map<String, dynamic> j) => DrawShape(
        kind: DrawKind.values.firstWhere((k) => k.name == j['kind'], orElse: () => DrawKind.polyline),
        closed: j['closed'] == true,
        points: (j['points'] as List).map(_ptFrom).toList(),
      );
}

/// قياس زاوية عند الرأس vertex بين الشعاعين نحو a و b.
class AngleMeasure {
  Point2D a;
  Point2D vertex;
  Point2D b;
  AngleMeasure({required this.a, required this.vertex, required this.b});

  AngleMeasure clone() => AngleMeasure(a: a, vertex: vertex, b: b);
  Map<String, dynamic> toJson() => {'a': _pt(a), 'v': _pt(vertex), 'b': _pt(b)};
  factory AngleMeasure.fromJson(Map<String, dynamic> j) =>
      AngleMeasure(a: _ptFrom(j['a']), vertex: _ptFrom(j['v']), b: _ptFrom(j['b']));
}

/// مجموعة التعليقات التوضيحية فوق المخطط (تدخل ضمن التراجع والحفظ).
class AnnotationSet {
  List<CoordLabel> coordLabels;
  List<AreaShape> areas;
  List<DrawShape> shapes;
  List<AngleMeasure> angles;

  AnnotationSet({
    List<CoordLabel>? coordLabels,
    List<AreaShape>? areas,
    List<DrawShape>? shapes,
    List<AngleMeasure>? angles,
  })  : coordLabels = coordLabels ?? [],
        areas = areas ?? [],
        shapes = shapes ?? [],
        angles = angles ?? [];

  AnnotationSet clone() => AnnotationSet(
        coordLabels: coordLabels.map((e) => e.clone()).toList(),
        areas: areas.map((e) => e.clone()).toList(),
        shapes: shapes.map((e) => e.clone()).toList(),
        angles: angles.map((e) => e.clone()).toList(),
      );

  bool get isEmpty => coordLabels.isEmpty && areas.isEmpty && shapes.isEmpty && angles.isEmpty;

  Map<String, dynamic> toJson() => {
        'coordLabels': coordLabels.map((e) => e.toJson()).toList(),
        'areas': areas.map((e) => e.toJson()).toList(),
        'shapes': shapes.map((e) => e.toJson()).toList(),
        'angles': angles.map((e) => e.toJson()).toList(),
      };

  factory AnnotationSet.fromJson(Map<String, dynamic>? j) {
    if (j == null) return AnnotationSet();
    List<T> list<T>(String key, T Function(Map<String, dynamic>) f) =>
        ((j[key] as List?) ?? const []).map((e) => f(Map<String, dynamic>.from(e as Map))).toList();
    return AnnotationSet(
      coordLabels: list('coordLabels', CoordLabel.fromJson),
      areas: list('areas', AreaShape.fromJson),
      shapes: list('shapes', DrawShape.fromJson),
      angles: list('angles', AngleMeasure.fromJson),
    );
  }
}
