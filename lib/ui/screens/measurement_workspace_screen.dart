import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/export/dxf_service.dart';
import '../../core/export/export_watermark_service.dart';
import '../../core/geometry/coordinate_mapper.dart';
import '../../core/geometry/scale_and_perspective.dart';
import '../../core/geometry/geometry_utils.dart';
import '../../core/geometry/tilt_rectifier.dart';
import '../../core/models/annotations.dart';
import '../../core/storage/file_saver_service.dart';
import '../../core/storage/project_storage_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/vision/blueprint_processor.dart';
import 'workspace_painter.dart';

enum WorkspaceMode { setReferenceScale, addControlPoint, measureDistance, extractCoord, area, draw }

class _WorkspaceSnapshot {
  final ProcessedBlueprint? blueprintOverride;
  final List<ReferenceMeasurement> references;
  final List<(Point2D, Point2D, double)> measuredSegments;
  final List<ControlPointPair> controlPoints;
  final double? metersPerPixel;
  final DetectedVectorGraph? detectedGraph;
  final AnnotationSet annotations;

  const _WorkspaceSnapshot({
    this.blueprintOverride,
    required this.references,
    required this.measuredSegments,
    required this.controlPoints,
    required this.metersPerPixel,
    required this.detectedGraph,
    required this.annotations,
  });
}

class MeasurementWorkspaceScreen extends StatefulWidget {
  final ProcessedBlueprint blueprint;
  final double initialScaleDenom;
  final LoadedProject? loadedProject;

  const MeasurementWorkspaceScreen({
    super.key,
    required this.blueprint,
    this.initialScaleDenom = 2000,
    this.loadedProject,
  });

  @override
  State<MeasurementWorkspaceScreen> createState() => _MeasurementWorkspaceScreenState();
}

class _MeasurementWorkspaceScreenState extends State<MeasurementWorkspaceScreen>
    with SingleTickerProviderStateMixin {
  final _processor = BlueprintProcessor();
  final _exporter = ExportWatermarkService();
  final _transformController = TransformationController();

  late ProcessedBlueprint _activeBlueprint;
  bool _showSkeleton = true;
  bool _preferHelmert = true;
  bool _useHomographyRansac = false;
  bool? _invertYOverride;
  WorkspaceMode _mode = WorkspaceMode.setReferenceScale;

  final List<Point2D> _activeTaps = [];
  List<ReferenceMeasurement> _references = [];
  List<(Point2D, Point2D, double)> _measuredSegments = [];
  (Point2D, Point2D, double)? _pendingMeasurement;
  List<ControlPointPair> _controlPoints = [];

  final List<_WorkspaceSnapshot> _undoStack = [];
  final List<_WorkspaceSnapshot> _redoStack = [];

  CoordinateTransformResult? _transform;
  DetectedVectorGraph? _detectedGraph;
  DxfDrawingData? _importedDxf;
  double? _metersPerPixel;
  String _statusBanner = 'اضغط مطولاً (نصف ثانية) على نقطتين لإدخال قياس مرجعي، أو استخدم "تعرف على العقد".';

  // ── التعليقات التوضيحية والأدوات الجديدة ──
  AnnotationSet _ann = AnnotationSet();
  final List<Point2D> _areaDraft = [];
  final List<Point2D> _drawDraft = [];
  DrawTool _drawTool = DrawTool.polyline;
  DrawConstraint _constraint = DrawConstraint.free;
  (Point2D, Point2D)? _constraintRef;
  bool _showNodes = true;
  bool _snapEnabled = true;
  String? _lastSnapLabel;
  bool _panMode = false;
  Size _containerSize = Size.zero;
  final GlobalKey _canvasStackKey = GlobalKey();
  Offset? _loupeStackPos;

  // ── التثبيت بالمهلة والسحب ──
  late final AnimationController _holdCtrl;
  int _holdMs = 500;
  final Map<int, Offset> _pointers = {};
  int? _holdPointerId;
  Offset? _holdStartGlobal;
  Point2D? _holdImgPt;
  String? _holdText;
  _GrabTarget? _holdGrabCandidate;
  _GrabTarget? _grab;
  bool _grabMoved = false;
  Point2D? _grabPoint;

  @override
  void initState() {
    super.initState();
    _holdCtrl = AnimationController(vsync: this, duration: Duration(milliseconds: _holdMs))
      ..addStatusListener((st) {
        if (st == AnimationStatus.completed) _onHoldComplete();
      });
    _activeBlueprint = widget.blueprint;
    if (widget.loadedProject != null) {
      final p = widget.loadedProject!;
      _references = List.from(p.references);
      _measuredSegments = List.from(p.measuredSegments);
      _controlPoints = List.from(p.controlPoints);
      _metersPerPixel = p.metersPerPixel;
      _ann = AnnotationSet.fromJson(p.annotations);
      _recomputeTransform();
      _statusBanner = 'تم فتح المشروع "${p.name}".';
    }
  }

  @override
  void dispose() {
    _holdCtrl.dispose();
    _transformController.dispose();
    super.dispose();
  }

  _WorkspaceSnapshot _takeSnapshot({bool includeBlueprint = false}) => _WorkspaceSnapshot(
        blueprintOverride: includeBlueprint ? _activeBlueprint : null,
        references: List.from(_references),
        measuredSegments: List.from(_measuredSegments),
        controlPoints: List.from(_controlPoints),
        metersPerPixel: _metersPerPixel,
        detectedGraph: _detectedGraph,
        annotations: _ann.clone(),
      );

  void _pushUndo({bool includeBlueprint = false}) {
    _undoStack.add(_takeSnapshot(includeBlueprint: includeBlueprint));
    _redoStack.clear();
  }

  void _restoreSnapshot(_WorkspaceSnapshot snap) {
    if (snap.blueprintOverride != null) _activeBlueprint = snap.blueprintOverride!;
    _references = List.from(snap.references);
    _measuredSegments = List.from(snap.measuredSegments);
    _controlPoints = List.from(snap.controlPoints);
    _metersPerPixel = snap.metersPerPixel;
    _detectedGraph = snap.detectedGraph;
    _ann = snap.annotations.clone();
    _pendingMeasurement = null;
    _activeTaps.clear();
    _areaDraft.clear();
    _drawDraft.clear();
    _recomputeTransform();
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    final prev = _undoStack.removeLast();
    _redoStack.add(_takeSnapshot(includeBlueprint: prev.blueprintOverride != null));
    setState(() {
      _restoreSnapshot(prev);
      _statusBanner = 'تم التراجع عن آخر خطوة.';
    });
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    final next = _redoStack.removeLast();
    _undoStack.add(_takeSnapshot(includeBlueprint: next.blueprintOverride != null));
    setState(() {
      _restoreSnapshot(next);
      _statusBanner = 'تمت إعادة الخطوة.';
    });
  }

  void _recomputeTransform() {
    if (_controlPoints.length >= 2) {
      _transform = CoordinateMapper.fitTransform(
        _controlPoints,
        preferHelmert: _preferHelmert,
        useHomographyRansac: _useHomographyRansac && _controlPoints.length >= 4,
        invertY: _invertYOverride,
      );
      final h = _transform!.matrix3x3;
      final sx = math.sqrt(h[0] * h[0] + h[3] * h[3]);
      final sy = math.sqrt(h[1] * h[1] + h[4] * h[4]);
      final cpScale = (sx + sy) / 2.0;
      if (cpScale.isFinite && cpScale > 0) {
        if (_references.isEmpty) {
          _metersPerPixel = cpScale;
        } else {
          final refScale = ScaleCalculator.computeFromReferences(_references).metersPerPixel;
          _metersPerPixel = (refScale + cpScale) / 2.0;
        }
      }
      _refreshMeasuredLengths();
    } else {
      _transform = null;
      if (_references.isNotEmpty) {
        _metersPerPixel = ScaleCalculator.computeFromReferences(_references).metersPerPixel;
        _refreshMeasuredLengths();
      }
    }
  }

  Point2D? _widgetOffsetToImagePixel(Offset localPos, Size containerSize) {
    final imgW = _activeBlueprint.width.toDouble();
    final imgH = _activeBlueprint.height.toDouble();
    if (imgW <= 0 || imgH <= 0 || containerSize.width <= 0 || containerSize.height <= 0) {
      return null;
    }

    final scale = math.min(containerSize.width / imgW, containerSize.height / imgH);
    final renderedW = imgW * scale;
    final renderedH = imgH * scale;
    final dx = (containerSize.width - renderedW) / 2.0;
    final dy = (containerSize.height - renderedH) / 2.0;

    final pxX = (localPos.dx - dx) / scale;
    final pxY = (localPos.dy - dy) / scale;

    if (pxX < 0 || pxX > imgW || pxY < 0 || pxY > imgH) return null;
    return Point2D(pxX, pxY);
  }

  Point2D _snapPoint(Point2D rawImgPt) {
    if (!_snapEnabled) {
      _lastSnapLabel = 'حر';
      return rawImgPt;
    }

    final anchorTol = _imgPxForScreen(14);
    Point2D? bestAnchor;
    double bestAnchorDist = anchorTol;
    void checkAnchor(Point2D cand) {
      final d = cand.distanceTo(rawImgPt);
      if (d < bestAnchorDist) {
        bestAnchorDist = d;
        bestAnchor = cand;
      }
    }

    for (final r in _references) {
      checkAnchor(r.p1Px);
      checkAnchor(r.p2Px);
    }
    for (final c in _controlPoints) {
      checkAnchor(c.imagePx);
    }
    for (final m in _measuredSegments) {
      checkAnchor(m.$1);
      checkAnchor(m.$2);
    }
    if (_pendingMeasurement != null) {
      checkAnchor(_pendingMeasurement!.$1);
      checkAnchor(_pendingMeasurement!.$2);
    }
    for (final pt in _activeTaps) {
      checkAnchor(pt);
    }
    for (final pt in _areaDraft) {
      checkAnchor(pt);
    }
    for (final pt in _drawDraft) {
      checkAnchor(pt);
    }
    for (final a in _ann.areas) {
      for (final pt in a.points) {
        checkAnchor(pt);
      }
    }
    for (final s in _ann.shapes) {
      for (final pt in s.points) {
        checkAnchor(pt);
      }
    }
    for (final ang in _ann.angles) {
      checkAnchor(ang.a);
      checkAnchor(ang.vertex);
      checkAnchor(ang.b);
    }
    for (final lbl in _ann.coordLabels) {
      checkAnchor(lbl.anchor);
    }
    if (bestAnchor != null) {
      _lastSnapLabel = 'التقاط: نقطة';
      return bestAnchor!;
    }

    if (_detectedGraph != null) {
      Point2D? nearestNode;
      double bestD = _imgPxForScreen(10);
      for (final n in _detectedGraph!.nodes) {
        final d = n.distanceTo(rawImgPt);
        if (d < bestD) {
          bestD = d;
          nearestNode = n;
        }
      }
      if (nearestNode != null) {
        _lastSnapLabel = 'التقاط: عقدة';
        return nearestNode;
      }
    }

    final radiusPx = _imgPxForScreen(8).round().clamp(3, 12);
    final snapped = BlueprintProcessor.snapToSubPixelFromRaw(
      rawSkeletonBytes: _activeBlueprint.rawSkeletonBytes,
      rawGrayBytes: _activeBlueprint.rawGrayBytes,
      width: _activeBlueprint.width,
      height: _activeBlueprint.height,
      tapX: rawImgPt.x,
      tapY: rawImgPt.y,
      searchRadiusPx: radiusPx,
    );
    if (snapped.snapped) {
      _lastSnapLabel = 'التقاط: خط';
      return Point2D(snapped.x, snapped.y);
    }
    _lastSnapLabel = 'حر';
    return rawImgPt;
  }

  // ───────────────────────── أدوات مساعدة عامة ─────────────────────────
  double _fitScale() {
    final iw = _activeBlueprint.width.toDouble();
    final ih = _activeBlueprint.height.toDouble();
    if (iw <= 0 || ih <= 0 || _containerSize.width <= 0 || _containerSize.height <= 0) return 0.0;
    return math.min(_containerSize.width / iw, _containerSize.height / ih);
  }

  double _zoom() => _transformController.value.getMaxScaleOnAxis();

  /// عدد بكسلات الصورة المقابلة لـ [screenPx] بكسل على الشاشة.
  double _imgPxForScreen(double screenPx) {
    final k = _fitScale() * _zoom();
    return k <= 0 ? screenPx : screenPx / k;
  }

  Offset _imageToCanvas(Point2D p) {
    final fit = _fitScale();
    final dx = (_containerSize.width - _activeBlueprint.width * fit) / 2.0;
    final dy = (_containerSize.height - _activeBlueprint.height * fit) / 2.0;
    return Offset(p.x * fit + dx, p.y * fit + dy);
  }

  double? _lengthM(Point2D a, Point2D b) {
    if (_transform != null) return _transform!.mapPixelToWorld(a).distanceTo(_transform!.mapPixelToWorld(b));
    if (_metersPerPixel != null) return a.distanceTo(b) * _metersPerPixel!;
    return null;
  }

  double? _areaM2(List<Point2D> px) {
    if (px.length < 3) return null;
    if (_transform != null) {
      return GeometryUtils.polygonArea(px.map(_transform!.mapPixelToWorld).toList());
    }
    if (_metersPerPixel != null) {
      return GeometryUtils.polygonArea(px) * _metersPerPixel! * _metersPerPixel!;
    }
    return null;
  }

  String? _coordTextFor(Point2D px) {
    if (_transform == null) return null;
    final w = _transform!.mapPixelToWorld(px);
    return 'E: ${w.x.toStringAsFixed(3)}\nN: ${w.y.toStringAsFixed(3)}';
  }

  void _refreshMeasuredLengths() {
    if (_transform == null && _metersPerPixel == null) return;
    _measuredSegments = _measuredSegments
        .map((s) => (s.$1, s.$2, _lengthM(s.$1, s.$2) ?? s.$3))
        .toList();
    final pm = _pendingMeasurement;
    if (pm != null) {
      _pendingMeasurement = (pm.$1, pm.$2, _lengthM(pm.$1, pm.$2) ?? pm.$3);
    }
  }

  // ───────────────────── قيود الرسم (تعامد / توازي / عمودي) ─────────────────────
  Point2D _resolvePoint(Point2D raw) {
    if (_mode == WorkspaceMode.draw && _drawTool != DrawTool.angle && _drawDraft.isNotEmpty) {
      final last = _drawDraft.last;
      switch (_constraint) {
        case DrawConstraint.ortho:
          _lastSnapLabel = 'متعامد';
          return GeometryUtils.orthoConstrain(last, raw);
        case DrawConstraint.parallel:
          if (_constraintRef != null) {
            final r = _constraintRef!;
            _lastSnapLabel = 'توازي';
            return GeometryUtils.projectOnDirection(last, raw, r.$2.x - r.$1.x, r.$2.y - r.$1.y);
          }
          break;
        case DrawConstraint.perpendicular:
          if (_constraintRef != null) {
            final r = _constraintRef!;
            _lastSnapLabel = 'تعامد';
            return GeometryUtils.projectOnDirection(last, raw, -(r.$2.y - r.$1.y), r.$2.x - r.$1.x);
          }
          break;
        case DrawConstraint.free:
          break;
      }
    }
    return _snapPoint(raw);
  }

  bool get _needsConstraintRef =>
      _mode == WorkspaceMode.draw &&
      _drawTool != DrawTool.angle &&
      (_constraint == DrawConstraint.parallel || _constraint == DrawConstraint.perpendicular) &&
      _constraintRef == null;

  bool _pickConstraintRef(Point2D pt) {
    double best = _imgPxForScreen(30);
    (Point2D, Point2D)? found;
    void test(Point2D a, Point2D b) {
      final d = GeometryUtils.distanceToSegment(pt, a, b);
      if (d < best) {
        best = d;
        found = (a, b);
      }
    }

    for (final r in _references) {
      test(r.p1Px, r.p2Px);
    }
    for (final m in _measuredSegments) {
      test(m.$1, m.$2);
    }
    for (final s in _ann.shapes) {
      for (int i = 0; i + 1 < s.points.length; i++) {
        test(s.points[i], s.points[i + 1]);
      }
      if (s.closed && s.points.length > 2) test(s.points.last, s.points.first);
    }
    for (int i = 0; i + 1 < _drawDraft.length; i++) {
      test(_drawDraft[i], _drawDraft[i + 1]);
    }
    final f = found;
    if (f == null) return false;
    setState(() {
      _constraintRef = f;
      _statusBanner = 'تم اختيار الخط المرجعي. أضف النقاط بالضغط المطوّل (القيد مفعّل).';
    });
    return true;
  }

  Offset? _globalToStackLocal(Offset globalPos) {
    final box = _canvasStackKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return null;
    return box.globalToLocal(globalPos);
  }

  // ───────────────────── التثبيت بالمهلة (Press & Hold) ─────────────────────
  void _onPointerDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.position;
    if (_panMode) return;
    if (_pointers.length > 1) {
      if (_grab == null) _cancelHold();
      return;
    }
    _holdPointerId = e.pointer;
    _holdStartGlobal = e.position;
    _loupeStackPos = _globalToStackLocal(e.position);
    _beginHold(e.localPosition);
  }

  void _onPointerMove(PointerMoveEvent e) {
    _pointers[e.pointer] = e.position;
    if (_panMode || e.pointer != _holdPointerId) return;
    final stackPos = _globalToStackLocal(e.position);
    if (_grab != null) {
      setState(() => _loupeStackPos = stackPos);
      _dragGrab(e.localPosition);
      return;
    }
    if (_holdCtrl.isAnimating && _holdStartGlobal != null) {
      if ((e.position - _holdStartGlobal!).distance > 12) {
        _cancelHold(); // تحرّك الإصبع = تحريك/تكبير وليس التقاطاً
      } else if (stackPos != null) {
        setState(() => _loupeStackPos = stackPos);
      }
    }
  }

  void _onPointerUp(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (e.pointer != _holdPointerId) return;
    _holdPointerId = null;
    if (_grab != null) {
      _endGrab();
      return;
    }
    if (_holdCtrl.isAnimating) _cancelHold(); // رفع الإصبع قبل انتهاء المهلة = إلغاء
  }

  void _beginHold(Offset local) {
    final raw = _widgetOffsetToImagePixel(local, _containerSize);
    if (raw == null) return;
    final hit = _hitTest(local, raw);
    setState(() {
      _holdGrabCandidate = hit;
      if (hit != null) {
        _holdImgPt = _targetPoint(hit);
        _holdText = null;
      } else if (_needsConstraintRef) {
        _holdImgPt = raw;
        _holdText = 'اختيار خط مرجعي';
      } else {
        _holdImgPt = _resolvePoint(raw);
        final preview = _previewText(_holdImgPt!);
        final snapTag = _lastSnapLabel;
        _holdText = preview != null && snapTag != null
            ? '$preview ($snapTag)'
            : (preview ?? snapTag);
      }
    });
    _holdCtrl.forward(from: 0.0);
  }

  void _cancelHold() {
    _holdCtrl.stop();
    _holdCtrl.value = 0.0;
    if (!mounted) return;
    setState(() {
      _holdImgPt = null;
      _holdText = null;
      _holdGrabCandidate = null;
      _loupeStackPos = null;
    });
  }

  void _onHoldComplete() {
    HapticFeedback.mediumImpact();
    final cand = _holdGrabCandidate;
    if (cand != null) {
      setState(() {
        _grab = cand;
        _grabMoved = false;
        _grabPoint = cand.kind == 'coordText' ? null : _targetPoint(cand);
        _holdImgPt = null;
        _holdText = null;
        _holdGrabCandidate = null;
        _statusBanner = 'تم الإمساك بالعنصر — اسحبه إلى مكانه الجديد ثم ارفع إصبعك.';
      });
      return;
    }
    final pt = _holdImgPt;
    final pickingRef = _needsConstraintRef;
    setState(() {
      _holdImgPt = null;
      _holdText = null;
      _loupeStackPos = null;
    });
    if (pt == null) return;
    if (pickingRef) {
      if (!_pickConstraintRef(pt)) {
        if (_drawDraft.isEmpty) {
          _commitPoint(_snapPoint(pt));
        } else {
          setState(() => _statusBanner = 'لم يُعثر على خط قريب — اضغط مطولاً فوق خط لاختياره كمرجع.');
        }
      }
      return;
    }
    _commitPoint(pt);
  }

  String? _previewText(Point2D pt) {
    switch (_mode) {
      case WorkspaceMode.extractCoord:
        return _coordTextFor(pt);
      case WorkspaceMode.addControlPoint:
        return 'px ${pt.x.toStringAsFixed(1)}, ${pt.y.toStringAsFixed(1)}';
      case WorkspaceMode.setReferenceScale:
        if (_activeTaps.length == 1) return '${_activeTaps.first.distanceTo(pt).toStringAsFixed(1)} px';
        return null;
      case WorkspaceMode.measureDistance:
        if (_activeTaps.length == 1) {
          final d = _lengthM(_activeTaps.first, pt);
          return d == null ? null : '${d.toStringAsFixed(3)} m';
        }
        return null;
      case WorkspaceMode.area:
        if (_areaDraft.isEmpty) return null;
        final d = _lengthM(_areaDraft.last, pt);
        return d == null ? null : '${d.toStringAsFixed(3)} m';
      case WorkspaceMode.draw:
        if (_drawTool == DrawTool.angle) {
          if (_drawDraft.length == 2) {
            return '${GeometryUtils.angleDegrees(_drawDraft[0], _drawDraft[1], pt).toStringAsFixed(2)}°';
          }
          return null;
        }
        if (_drawDraft.isEmpty) return null;
        final d = _lengthM(_drawDraft.last, pt);
        return d == null ? null : '${d.toStringAsFixed(3)} m';
    }
  }

  // ───────────────────────── إمساك وتحريك العناصر ─────────────────────────
  _GrabTarget? _hitTest(Offset local, Point2D raw) {
    final zoom = _zoom();
    // نصوص الإحداثيات لها الأولوية (مستطيل على الشاشة)
    for (int i = 0; i < _ann.coordLabels.length; i++) {
      final l = _ann.coordLabels[i];
      final c = _imageToCanvas(Point2D(l.anchor.x + l.offset.x, l.anchor.y + l.offset.y));
      if ((local.dx - c.dx).abs() < 62 / zoom && (local.dy - c.dy).abs() < 20 / zoom) {
        return _GrabTarget('coordText', i);
      }
    }

    double best = _imgPxForScreen(20);
    _GrabTarget? found;
    void test(Point2D p, _GrabTarget t) {
      final d = p.distanceTo(raw);
      if (d < best) {
        best = d;
        found = t;
      }
    }

    for (int i = 0; i < _references.length; i++) {
      test(_references[i].p1Px, _GrabTarget('ref', i, 0));
      test(_references[i].p2Px, _GrabTarget('ref', i, 1));
    }
    for (int i = 0; i < _measuredSegments.length; i++) {
      test(_measuredSegments[i].$1, _GrabTarget('meas', i, 0));
      test(_measuredSegments[i].$2, _GrabTarget('meas', i, 1));
    }
    if (_pendingMeasurement != null) {
      test(_pendingMeasurement!.$1, const _GrabTarget('pending', 0, 0));
      test(_pendingMeasurement!.$2, const _GrabTarget('pending', 0, 1));
    }
    for (int i = 0; i < _controlPoints.length; i++) {
      test(_controlPoints[i].imagePx, _GrabTarget('ctrl', i));
    }
    for (int i = 0; i < _ann.coordLabels.length; i++) {
      test(_ann.coordLabels[i].anchor, _GrabTarget('coordAnchor', i));
    }
    for (int i = 0; i < _ann.areas.length; i++) {
      for (int j = 0; j < _ann.areas[i].points.length; j++) {
        test(_ann.areas[i].points[j], _GrabTarget('area', i, j));
      }
    }
    for (int i = 0; i < _ann.shapes.length; i++) {
      for (int j = 0; j < _ann.shapes[i].points.length; j++) {
        test(_ann.shapes[i].points[j], _GrabTarget('shape', i, j));
      }
    }
    for (int i = 0; i < _ann.angles.length; i++) {
      test(_ann.angles[i].a, _GrabTarget('angle', i, 0));
      test(_ann.angles[i].vertex, _GrabTarget('angle', i, 1));
      test(_ann.angles[i].b, _GrabTarget('angle', i, 2));
    }
    for (int j = 0; j < _areaDraft.length; j++) {
      test(_areaDraft[j], _GrabTarget('areaDraft', 0, j));
    }
    for (int j = 0; j < _drawDraft.length; j++) {
      test(_drawDraft[j], _GrabTarget('drawDraft', 0, j));
    }
    for (int j = 0; j < _activeTaps.length; j++) {
      test(_activeTaps[j], _GrabTarget('tap', 0, j));
    }
    return found;
  }

  Point2D _targetPoint(_GrabTarget t) {
    switch (t.kind) {
      case 'ref': {
        return t.j == 0 ? _references[t.i].p1Px : _references[t.i].p2Px;
      }
      case 'meas': {
        return t.j == 0 ? _measuredSegments[t.i].$1 : _measuredSegments[t.i].$2;
      }
      case 'pending': {
        return t.j == 0 ? _pendingMeasurement!.$1 : _pendingMeasurement!.$2;
      }
      case 'ctrl': {
        return _controlPoints[t.i].imagePx;
      }
      case 'coordAnchor': {
        return _ann.coordLabels[t.i].anchor;
      }
      case 'coordText': {
        final l = _ann.coordLabels[t.i];
        return Point2D(l.anchor.x + l.offset.x, l.anchor.y + l.offset.y);
      }
      case 'area': {
        return _ann.areas[t.i].points[t.j];
      }
      case 'shape': {
        return _ann.shapes[t.i].points[t.j];
      }
      case 'angle': {
        final a = _ann.angles[t.i];
        return t.j == 0 ? a.a : (t.j == 1 ? a.vertex : a.b);
      }
      case 'areaDraft': {
        return _areaDraft[t.j];
      }
      case 'drawDraft': {
        return _drawDraft[t.j];
      }
      default:
        return _activeTaps[t.j];
    }
  }

  void _setTargetPoint(_GrabTarget t, Point2D p) {
    switch (t.kind) {
      case 'ref': {
        final old = _references[t.i];
        final updated = ReferenceMeasurement(
          p1Px: t.j == 0 ? p : old.p1Px,
          p2Px: t.j == 1 ? p : old.p2Px,
          realLengthMeters: old.realLengthMeters,
        );
        if (updated.pixelLength < 1.0) return; // يمنع انهيار المقياس
        _references[t.i] = updated;
        _metersPerPixel = ScaleCalculator.computeFromReferences(_references).metersPerPixel;
        _refreshMeasuredLengths();
        break;
      }
      case 'meas': {
        final old = _measuredSegments[t.i];
        final a = t.j == 0 ? p : old.$1;
        final b = t.j == 1 ? p : old.$2;
        _measuredSegments[t.i] = (a, b, _lengthM(a, b) ?? old.$3);
        break;
      }
      case 'pending': {
        final old = _pendingMeasurement!;
        final a = t.j == 0 ? p : old.$1;
        final b = t.j == 1 ? p : old.$2;
        _pendingMeasurement = (a, b, _lengthM(a, b) ?? old.$3);
        break;
      }
      case 'ctrl': {
        _controlPoints[t.i] = ControlPointPair(imagePx: p, worldMeters: _controlPoints[t.i].worldMeters);
        _recomputeTransform();
        break;
      }
      case 'coordAnchor': {
        _ann.coordLabels[t.i].anchor = p;
        break;
      }
      case 'coordText': {
        final l = _ann.coordLabels[t.i];
        l.offset = Point2D(p.x - l.anchor.x, p.y - l.anchor.y);
        break;
      }
      case 'area': {
        _ann.areas[t.i].points[t.j] = p;
        break;
      }
      case 'shape': {
        _ann.shapes[t.i].points[t.j] = p;
        break;
      }
      case 'angle': {
        final a = _ann.angles[t.i];
        if (t.j == 0) {
          a.a = p;
        } else if (t.j == 1) {
          a.vertex = p;
        } else {
          a.b = p;
        }
        break;
      }
      case 'areaDraft': {
        _areaDraft[t.j] = p;
        break;
      }
      case 'drawDraft': {
        _drawDraft[t.j] = p;
        break;
      }
      default:
        _activeTaps[t.j] = p;
    }
  }

  void _dragGrab(Offset local) {
    final g = _grab;
    if (g == null) return;
    final raw = _widgetOffsetToImagePixel(local, _containerSize);
    if (raw == null) return;
    if (!_grabMoved) {
      _pushUndo();
      _grabMoved = true;
    }
    final p = g.kind == 'coordText' ? raw : _snapPoint(raw);
    setState(() {
      _setTargetPoint(g, p);
      _grabPoint = g.kind == 'coordText' ? null : _targetPoint(g);
    });
  }

  void _endGrab() {
    final g = _grab;
    final moved = _grabMoved;
    final reusedPt = (!moved && g != null && g.kind != 'coordText') ? _targetPoint(g) : null;
    setState(() {
      _grab = null;
      _grabPoint = null;
      _grabMoved = false;
      _loupeStackPos = null;
      if (moved) _statusBanner = 'تم نقل العنصر وإعادة حساب القيم.';
    });
    if (!moved && g != null) {
      if (g.kind == 'coordText') {
        _showCoordLabelMenu(g.i);
      } else if (reusedPt != null) {
        // النقر المطول دون سحب يعيد استخدام نفس النقطة في الوضع الحالي
        _commitPoint(reusedPt);
      }
    }
  }

  Future<void> _showCoordLabelMenu(int index) async {
    if (index >= _ann.coordLabels.length) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppTheme.bgSurface,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(14),
              child: Text('نص الإحداثيات', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: AppTheme.accentCoral),
              title: const Text('حذف النص والنقطة'),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
            ListTile(
              leading: const Icon(Icons.restart_alt_rounded),
              title: const Text('إعادة النص إلى موضعه الافتراضي'),
              onTap: () => Navigator.pop(ctx, 'reset'),
            ),
            ListTile(
              leading: const Icon(Icons.close_rounded),
              title: const Text('إغلاق'),
              onTap: () => Navigator.pop(ctx),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted || index >= _ann.coordLabels.length) return;
    _pushUndo();
    setState(() {
      if (action == 'delete') {
        _ann.coordLabels.removeAt(index);
        _statusBanner = 'تم حذف نص الإحداثيات.';
      } else {
        _ann.coordLabels[index].offset = Point2D(0, -_imgPxForScreen(40));
        _statusBanner = 'أُعيد النص إلى موضعه الافتراضي.';
      }
    });
  }

  // ───────────────────────── تثبيت النقاط حسب الوضع ─────────────────────────
  void _commitPoint(Point2D pt) {
    switch (_mode) {
      case WorkspaceMode.setReferenceScale:
      case WorkspaceMode.measureDistance:
        setState(() => _activeTaps.add(pt));
        if (_activeTaps.length < 2) {
          setState(() => _statusBanner = 'تم تثبيت النقطة الأولى — اضغط مطولاً على النقطة الثانية.');
          return;
        }
        if (_mode == WorkspaceMode.setReferenceScale) {
          _promptForReferenceLength(_activeTaps[0], _activeTaps[1]);
        } else if (_metersPerPixel != null) {
          final dist = ScaleCalculator.measureDistanceMeters(
            a: _activeTaps[0],
            b: _activeTaps[1],
            metersPerPixel: _metersPerPixel!,
          );
          setState(() {
            _pendingMeasurement = (_activeTaps[0], _activeTaps[1], dist);
            _statusBanner =
                'قياس معلق: ${dist.toStringAsFixed(3)} م (${(dist * 100).toStringAsFixed(1)} سم) — أكّد أو عدّل أو احذف.';
            _activeTaps.clear();
          });
        } else {
          setState(() {
            _statusBanner = 'يرجى معايرة المقياس أولاً عبر إضافة قياس مرجعي.';
            _activeTaps.clear();
          });
        }
        break;
      case WorkspaceMode.addControlPoint:
        setState(() => _activeTaps.add(pt));
        _promptForControlCoordinates(pt);
        break;
      case WorkspaceMode.extractCoord:
        if (_transform == null) {
          setState(() => _statusBanner = 'أضف نقطتي تحكم على الأقل لاستخراج الإحداثيات.');
          return;
        }
        _pushUndo();
        setState(() {
          _ann.coordLabels.add(CoordLabel(anchor: pt, offset: Point2D(0, -_imgPxForScreen(42))));
          final w = _transform!.mapPixelToWorld(pt);
          _statusBanner =
              'إحداثيات النقطة: E=${w.x.toStringAsFixed(3)} م, N=${w.y.toStringAsFixed(3)} م — اسحب النص لتحريكه، أو اضغط عليه مطولاً ثم ارفع لحذفه.';
        });
        break;
      case WorkspaceMode.area:
        setState(() {
          _areaDraft.add(pt);
          _statusBanner = _areaDraft.length < 3
              ? 'العقدة ${_areaDraft.length} — أضف ${3 - _areaDraft.length} عقد على الأقل.'
              : '${_areaDraft.length} عقد — أضف المزيد أو اضغط "إغلاق وحساب".';
        });
        break;
      case WorkspaceMode.draw:
        _commitDrawPoint(pt);
        break;
    }
  }

  void _commitDrawPoint(Point2D pt) {
    setState(() {
      _drawDraft.add(pt);
      if (_drawTool == DrawTool.angle) {
        if (_drawDraft.length == 3) {
          final deg = GeometryUtils.angleDegrees(_drawDraft[0], _drawDraft[1], _drawDraft[2]);
          _pushUndo();
          _ann.angles.add(AngleMeasure(a: _drawDraft[0], vertex: _drawDraft[1], b: _drawDraft[2]));
          _drawDraft.clear();
          _statusBanner = 'الزاوية = ${deg.toStringAsFixed(2)}°';
        } else {
          _statusBanner = _drawDraft.length == 1
              ? 'ثبّت رأس الزاوية (النقطة الثانية).'
              : 'ثبّت النقطة الثالثة لإتمام قياس الزاوية.';
        }
      } else {
        _statusBanner = 'النقطة ${_drawDraft.length} — تابع الرسم، ثم "إنهاء" (أو C للإغلاق).';
      }
    });
  }

  void _drawUndoPoint() {
    if (_drawDraft.isEmpty) return;
    setState(() => _drawDraft.removeLast());
  }

  void _drawFinish({bool close = false}) {
    if (_drawDraft.length < 2) {
      setState(() => _statusBanner = 'يلزم نقطتان على الأقل.');
      return;
    }
    final canClose = close && _drawDraft.length >= 3;
    _pushUndo();
    setState(() {
      _ann.shapes.add(DrawShape(kind: _drawKind(), points: List.of(_drawDraft), closed: canClose));
      _drawDraft.clear();
      _statusBanner = canClose ? 'تم رسم الشكل وإغلاقه.' : 'تم حفظ الرسم.';
    });
  }

  DrawKind _drawKind() => _drawTool == DrawTool.spline ? DrawKind.spline : DrawKind.polyline;

  void _closeArea() {
    if (_areaDraft.length < 3) return;
    final area = _areaM2(_areaDraft);
    if (area == null) {
      setState(() => _statusBanner = 'عاير المقياس أولاً (قياس مرجعي أو نقاط تحكم) لحساب المساحة.');
      return;
    }
    _pushUndo();
    final pts = List<Point2D>.of(_areaDraft);
    double perimeter = 0;
    for (int i = 0; i < pts.length; i++) {
      perimeter += _lengthM(pts[i], pts[(i + 1) % pts.length]) ?? 0;
    }
    setState(() {
      _ann.areas.add(AreaShape(pts));
      _areaDraft.clear();
      _statusBanner =
          'المساحة = ${area.toStringAsFixed(3)} م² (${(area / 1000).toStringAsFixed(4)} دونم) | المحيط = ${perimeter.toStringAsFixed(3)} م';
    });
  }

  // ───────────────────────── حفظ الملفات في التنزيلات والمعرض ─────────────────────────
  Future<String?> _askFileName(String defaultBase, String extLabel, {String folder = 'Download/Scanner Map'}) async {
    final ctrl = TextEditingController(text: defaultBase);
    ctrl.selection = TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تسمية الملف المحفوظ'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: InputDecoration(labelText: 'اسم الملف', suffixText: extLabel),
            ),
            const SizedBox(height: 10),
            Text('سيُحفظ في: $folder', style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, FileSaverService.sanitizeFileName(ctrl.text)),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
  }

  String _extOf(String path) => path.contains('.') ? path.split('.').last : '';

  Future<void> _publishFiles(List<File> files, String label) async {
    if (files.isEmpty) return;
    final exts = files.map((f) => '.${_extOf(f.path)}').join(' + ');
    final name = await _askFileName(FileSaverService.timestampName(), exts);
    if (!mounted) return;
    if (name == null) {
      setState(() => _statusBanner = 'أُلغي الحفظ في التنزيلات. الملف محفوظ داخل التطبيق: ${files.first.path}');
      return;
    }
    final saved = <String>[];
    for (final f in files) {
      final e = _extOf(f.path);
      final shown = await FileSaverService.saveFileToDownloads(
        source: f,
        fileName: '$name.$e',
        mimeType: FileSaverService.mimeForExtension(e),
      );
      if (shown != null) saved.add(shown);
    }
    if (!mounted) return;
    final ok = saved.length == files.length;
    setState(() {
      _statusBanner = ok
          ? '$label\n${saved.join('  |  ')}'
          : 'تعذّر الحفظ في مجلد التنزيلات. الملف محفوظ داخل التطبيق: ${files.first.path}';
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(ok ? label : 'تعذّر الحفظ في التنزيلات'),
        action: SnackBarAction(
          label: 'مشاركة',
          onPressed: () => ExportWatermarkService.shareExportedFile(files.first, subject: label),
        ),
      ),
    );
  }

  Future<void> _saveImageToGalleryAction() async {
    final name = await _askFileName(
      FileSaverService.timestampName('Scanner_Map_Image'),
      '.png',
      folder: 'Pictures/Scanner Map (المعرض)',
    );
    if (name == null || !mounted) return;
    final shown = await FileSaverService.saveImageToGallery(
      bytes: _activeBlueprint.undistortedPng,
      fileName: '$name.png',
    );
    if (!mounted) return;
    setState(() => _statusBanner = shown != null
        ? 'تم حفظ الصورة في المعرض: $shown'
        : 'تعذّر حفظ الصورة في المعرض (تأكد من الأذونات).');
  }

  Future<void> _chooseHoldDuration() async {
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('مدة التثبيت قبل الالتقاط'),
        children: [300, 500, 800, 1000]
            .map((ms) => SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, ms),
                  child: Text('${ms / 1000} ثانية${ms == _holdMs ? '  ✓' : ''}'),
                ))
            .toList(),
      ),
    );
    if (v == null) return;
    setState(() {
      _holdMs = v;
      _holdCtrl.duration = Duration(milliseconds: v);
      _statusBanner = 'مدة التثبيت الآن ${v / 1000} ثانية.';
    });
  }

  void _openAnnotationsManager() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppTheme.bgSurface,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final items = <Widget>[];
          void add(String title, String sub, IconData icon, Color color, VoidCallback onDelete) {
            items.add(ListTile(
              leading: Icon(icon, color: color),
              title: Text(title, style: const TextStyle(fontSize: 14)),
              subtitle: Text(sub, style: const TextStyle(fontSize: 12)),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline, color: AppTheme.accentCoral),
                onPressed: () {
                  _pushUndo();
                  setState(onDelete);
                  setSheet(() {});
                },
              ),
            ));
          }

          for (int i = 0; i < _ann.areas.length; i++) {
            final idx = i;
            final a = _areaM2(_ann.areas[i].points);
            add('مساحة #${i + 1}', a == null ? 'غير معايرة' : '${a.toStringAsFixed(3)} م²', Icons.crop_square_rounded,
                kAreaColor, () => _ann.areas.removeAt(idx));
          }
          for (int i = 0; i < _ann.coordLabels.length; i++) {
            final idx = i;
            final t = _coordTextFor(_ann.coordLabels[i].anchor)?.replaceAll('\n', '  ') ?? '—';
            add('إحداثي #${i + 1}', t, Icons.my_location, kCoordColor, () => _ann.coordLabels.removeAt(idx));
          }
          for (int i = 0; i < _ann.shapes.length; i++) {
            final idx = i;
            final s = _ann.shapes[i];
            add('${s.kind == DrawKind.spline ? 'منحنى' : 'خط'} #${i + 1}', '${s.points.length} نقاط',
                Icons.timeline_rounded, kDrawColor, () => _ann.shapes.removeAt(idx));
          }
          for (int i = 0; i < _ann.angles.length; i++) {
            final idx = i;
            final g = _ann.angles[i];
            add('زاوية #${i + 1}', '${GeometryUtils.angleDegrees(g.a, g.vertex, g.b).toStringAsFixed(2)}°',
                Icons.square_foot_rounded, kAngleColor, () => _ann.angles.removeAt(idx));
          }
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Padding(
                    padding: EdgeInsets.all(14),
                    child: Text('المساحات والإحداثيات والرسومات', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  ),
                  if (items.isEmpty)
                    const Padding(padding: EdgeInsets.all(24), child: Text('لا توجد عناصر بعد.'))
                  else
                    Flexible(child: ListView(shrinkWrap: true, children: items)),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _confirmPendingMeasurement() {
    if (_pendingMeasurement == null) return;
    _pushUndo();
    setState(() {
      _measuredSegments.add(_pendingMeasurement!);
      _pendingMeasurement = null;
      _statusBanner = 'تم تأكيد وحفظ القياس (${_measuredSegments.length} قياسات محفوظة).';
    });
  }

  Future<void> _editPendingMeasurement() async {
    if (_pendingMeasurement == null) return;
    final ctrl = TextEditingController(text: _pendingMeasurement!.$3.toStringAsFixed(3));
    final edited = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تعديل قيمة المسافة (بالمتر)'),
        content: TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, double.tryParse(ctrl.text)),
            child: const Text('حفظ التعديل'),
          ),
        ],
      ),
    );
    if (edited != null && edited > 0) {
      setState(() {
        _pendingMeasurement = (_pendingMeasurement!.$1, _pendingMeasurement!.$2, edited);
        _statusBanner = 'تم تعديل القيمة إلى ${edited.toStringAsFixed(3)} م. اضغط تأكيد للحفظ.';
      });
    }
  }

  void _deletePendingMeasurement() {
    setState(() {
      _pendingMeasurement = null;
      _activeTaps.clear();
      _statusBanner = 'تم حذف القياس المعلق.';
    });
  }

  void _openMeasurementsManager() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppTheme.bgSurface,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('إدارة القياسات ونقاط التحكم', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              const SizedBox(height: 12),
              if (_transform != null) ...[
                Text(
                  'نموذج الربط: ${_transform!.modelType.name} | RMS: ${_transform!.rmsErrorCm.toStringAsFixed(2)} سم',
                  style: const TextStyle(color: AppTheme.accentCyan, fontSize: 13),
                ),
                for (final w in _transform!.warnings)
                  Text(w, style: const TextStyle(color: AppTheme.accentAmber, fontSize: 12)),
                const SizedBox(height: 8),
              ],
              ..._controlPoints.asMap().entries.map((entry) {
                final i = entry.key;
                final cp = entry.value;
                final resText = (_transform != null && i < _transform!.pointResidualsCm.length)
                    ? ' | خطأ: ${_transform!.pointResidualsCm[i].toStringAsFixed(2)} سم'
                    : '';
                return ListTile(
                  leading: const Icon(Icons.pin_drop, color: AppTheme.accentEmerald),
                  title: Text('نقطة تحكم #${i + 1}: (${cp.worldMeters.x.toStringAsFixed(2)}, ${cp.worldMeters.y.toStringAsFixed(2)})'),
                  subtitle: Text('بكسل: (${cp.imagePx.x.toStringAsFixed(1)}, ${cp.imagePx.y.toStringAsFixed(1)})$resText'),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline, color: AppTheme.accentCoral),
                    onPressed: () {
                      _pushUndo();
                      setState(() {
                        _controlPoints.removeAt(i);
                        _recomputeTransform();
                      });
                      setModalState(() {});
                    },
                  ),
                );
              }),
              ..._references.asMap().entries.map((entry) {
                final i = entry.key;
                final r = entry.value;
                return ListTile(
                  leading: const Icon(Icons.straighten, color: AppTheme.accentAmber),
                  title: Text('مرجعي #${i + 1}: ${r.realLengthMeters.toStringAsFixed(2)} م'),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline, color: AppTheme.accentCoral),
                    onPressed: () {
                      _pushUndo();
                      setState(() {
                        _references.removeAt(i);
                        _metersPerPixel = _references.isNotEmpty
                            ? ScaleCalculator.computeFromReferences(_references).metersPerPixel
                            : null;
                      });
                      setModalState(() {});
                    },
                  ),
                );
              }),
              ..._measuredSegments.asMap().entries.map((entry) {
                final i = entry.key;
                final m = entry.value;
                return ListTile(
                  leading: const Icon(Icons.architecture, color: AppTheme.accentCyan),
                  title: Text('قياس #${i + 1}: ${m.$3.toStringAsFixed(3)} م'),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline, color: AppTheme.accentCoral),
                    onPressed: () {
                      _pushUndo();
                      setState(() => _measuredSegments.removeAt(i));
                      setModalState(() {});
                    },
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _promptForReferenceLength(Point2D p1, Point2D p2) async {
    final ctrl = TextEditingController();
    final meters = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('الطول المرجعي #${_references.length + 1} (بالمتر)'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(hintText: 'مثال: 100.0'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, double.tryParse(ctrl.text)),
            child: const Text('إضافة'),
          ),
        ],
      ),
    );

    if (meters != null && meters > 0) {
      _pushUndo();
      setState(() {
        _references.add(ReferenceMeasurement(p1Px: p1, p2Px: p2, realLengthMeters: meters));
        final res = ScaleCalculator.computeFromReferences(_references);
        _metersPerPixel = res.metersPerPixel;
        _statusBanner = 'أُضيفت ${_references.length} قياسات مرجعية (${(res.metersPerPixel * 100).toStringAsFixed(2)} سم/بكسل).';
        _activeTaps.clear();
      });
    } else {
      setState(() => _activeTaps.clear());
    }
  }

  bool get _canRectifyTilt =>
      (_references.length + (_controlPoints.length * (_controlPoints.length - 1)) ~/ 2) >= 3;

  Future<void> _rectifyPaperTilt() async {
    if (!_canRectifyTilt) return;

    final rect = TiltRectifier.solveFromCombinedData(
      measurements: _references,
      controlPoints: _controlPoints,
      imageWidth: _activeBlueprint.width,
      imageHeight: _activeBlueprint.height,
      initialPitchDeg: _activeBlueprint.capturePitchDeg,
      initialRollDeg: _activeBlueprint.captureRollDeg,
    );

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تأكيد تصحيح ميلان الورقة'),
        content: Text(
          'الميلان المكتشف:\n'
          '• Pitch: ${rect.pitchCorrectionDeg.toStringAsFixed(2)}°\n'
          '• Roll: ${rect.rollCorrectionDeg.toStringAsFixed(2)}°\n'
          '• الخطأ: من ${rect.rmsErrorBeforeCm.toStringAsFixed(1)} سم إلى ${rect.rmsErrorAfterCm.toStringAsFixed(1)} سم\n\n'
          'سيتم إعادة تحويل جميع النقاط والقياسات تلقائياً.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('تطبيق')),
        ],
      ),
    );

    if (confirm != true) return;

    _pushUndo(includeBlueprint: true);
    final updatedBlueprint = await _processor.applyHomographyAndReskeletonize(
      undistortedPng: _activeBlueprint.undistortedPng,
      homography3x3: rect.homography3x3,
      outputWidth: rect.outputWidth,
      outputHeight: rect.outputHeight,
    );

    // إعادة تحويل جميع النقاط والمرجعيات ونقاط التحكم إلى الفضاء المصحح الجديد
    final h = rect.homography3x3;
    final transformedRefs = _references
        .map((r) => ReferenceMeasurement(
              p1Px: TiltRectifier.transformPoint(h, r.p1Px),
              p2Px: TiltRectifier.transformPoint(h, r.p2Px),
              realLengthMeters: r.realLengthMeters,
            ))
        .toList();
    final transformedMeasured = _measuredSegments
        .map((m) => (
              TiltRectifier.transformPoint(h, m.$1),
              TiltRectifier.transformPoint(h, m.$2),
              m.$3,
            ))
        .toList();
    final transformedCps = _controlPoints
        .map((c) => ControlPointPair(
              imagePx: TiltRectifier.transformPoint(h, c.imagePx),
              worldMeters: c.worldMeters,
            ))
        .toList();
    final transformedAnn = AnnotationSet(
      coordLabels: _ann.coordLabels
          .map((l) => CoordLabel(anchor: TiltRectifier.transformPoint(h, l.anchor), offset: l.offset))
          .toList(),
      areas: _ann.areas
          .map((a) => AreaShape(a.points.map((pt) => TiltRectifier.transformPoint(h, pt)).toList()))
          .toList(),
      shapes: _ann.shapes
          .map((s) => DrawShape(
                kind: s.kind,
                closed: s.closed,
                points: s.points.map((pt) => TiltRectifier.transformPoint(h, pt)).toList(),
              ))
          .toList(),
      angles: _ann.angles
          .map((ang) => AngleMeasure(
                a: TiltRectifier.transformPoint(h, ang.a),
                vertex: TiltRectifier.transformPoint(h, ang.vertex),
                b: TiltRectifier.transformPoint(h, ang.b),
              ))
          .toList(),
    );

    if (!mounted) return;
    setState(() {
      _activeBlueprint = updatedBlueprint;
      _references = transformedRefs;
      _measuredSegments = transformedMeasured;
      _controlPoints = transformedCps;
      _ann = transformedAnn;
      _metersPerPixel = rect.metersPerPixel;
      _detectedGraph = null;
      _recomputeTransform();
      _mode = WorkspaceMode.measureDistance;
      _statusBanner = 'تم التصحيح وإعادة تحويل النقاط (الخطأ ${rect.rmsErrorAfterCm.toStringAsFixed(1)} سم).';
    });
  }

  Future<void> _autoDetectNodes() async {
    setState(() => _statusBanner = 'جاري تحليل الهيكل وكشف العقد...');
    final graph = await _processor.detectNodesAndSegments(
      rawSkeletonBytes: _activeBlueprint.rawSkeletonBytes,
      width: _activeBlueprint.width,
      height: _activeBlueprint.height,
    );
    if (!mounted) return;
    _pushUndo();
    setState(() {
      _detectedGraph = graph;
      _statusBanner = 'تم كشف ${graph.nodes.length} عقدة و ${graph.segments.length} خط متصل.';
    });
  }

  Future<void> _saveProject() async {
    final ctrl = TextEditingController(
      text: widget.loadedProject?.name ?? 'Project_${DateTime.now().millisecondsSinceEpoch}',
    );
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حفظ المشروع محلياً'),
        content: TextField(controller: ctrl, decoration: const InputDecoration(labelText: 'اسم المشروع')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('حفظ')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final file = await ProjectStorageService.saveProject(
      name: name,
      blueprint: _activeBlueprint,
      references: _references,
      measuredSegments: _measuredSegments,
      controlPoints: _controlPoints,
      metersPerPixel: _metersPerPixel,
      scaleDenom: widget.initialScaleDenom,
      annotations: _ann.toJson(),
    );
    if (!mounted) return;
    setState(() => _statusBanner = 'تم حفظ المشروع "$name" (${file.parent.path})');
  }

  Future<void> _exportAutoCadDxf() async {
    final dxfLines = <DxfLineEntity>[];
    final dxfNodes = <Point2D>[];

    Point2D convertPt(Point2D px) {
      if (_transform != null) return _transform!.mapPixelToWorld(px);
      final s = _metersPerPixel ?? 1.0;
      return Point2D(px.x * s, (_activeBlueprint.height - px.y) * s);
    }

    if (_detectedGraph != null) {
      for (final n in _detectedGraph!.nodes) {
        dxfNodes.add(convertPt(n));
      }
      if (_detectedGraph!.polylines.isNotEmpty) {
        for (final poly in _detectedGraph!.polylines) {
          for (int i = 0; i + 1 < poly.length; i++) {
            dxfLines.add(DxfLineEntity(
              start: convertPt(poly[i]),
              end: convertPt(poly[i + 1]),
              layer: 'DETECTED_PLAN',
            ));
          }
        }
      } else {
        for (final seg in _detectedGraph!.segments) {
          dxfLines.add(DxfLineEntity(
            start: convertPt(_detectedGraph!.nodes[seg.$1]),
            end: convertPt(_detectedGraph!.nodes[seg.$2]),
            layer: 'DETECTED_PLAN',
          ));
        }
      }
    }

    for (final m in _measuredSegments) {
      dxfLines.add(DxfLineEntity(
        start: convertPt(m.$1),
        end: convertPt(m.$2),
        layer: 'MEASUREMENTS',
      ));
    }

    final dxfPolylines = <DxfPolylineEntity>[];
    final dxfTexts = <DxfTextEntity>[];
    final textH = math.max(0.02, (_metersPerPixel ?? 1.0) * 10.0);

    for (final area in _ann.areas) {
      if (area.points.length < 3) continue;
      dxfPolylines.add(DxfPolylineEntity(
        points: area.points.map(convertPt).toList(),
        closed: true,
        layer: 'AREAS',
      ));
      final a = _areaM2(area.points);
      if (a != null) {
        dxfTexts.add(DxfTextEntity(
          position: convertPt(GeometryUtils.polygonLabelPoint(area.points)),
          text: '${a.toStringAsFixed(2)} m2',
          layer: 'AREAS',
          height: textH,
        ));
      }
    }
    for (final shape in _ann.shapes) {
      final pts = (shape.kind == DrawKind.spline && shape.points.length >= 3)
          ? GeometryUtils.catmullRom(shape.points, closed: shape.closed)
          : shape.points;
      dxfPolylines.add(DxfPolylineEntity(
        points: pts.map(convertPt).toList(),
        closed: shape.closed && shape.kind == DrawKind.polyline,
        layer: 'DRAWINGS',
      ));
    }
    for (final ang in _ann.angles) {
      dxfPolylines.add(DxfPolylineEntity(
        points: [convertPt(ang.a), convertPt(ang.vertex), convertPt(ang.b)],
        layer: 'ANGLES',
      ));
      dxfTexts.add(DxfTextEntity(
        position: convertPt(ang.vertex),
        text: '${GeometryUtils.angleDegrees(ang.a, ang.vertex, ang.b).toStringAsFixed(2)} deg',
        layer: 'ANGLES',
        height: textH,
      ));
    }
    for (final c in _ann.coordLabels) {
      dxfNodes.add(convertPt(c.anchor));
      final w = convertPt(c.anchor);
      dxfTexts.add(DxfTextEntity(
        position: convertPt(Point2D(c.anchor.x + c.offset.x, c.anchor.y + c.offset.y)),
        text: 'E=${w.x.toStringAsFixed(3)} N=${w.y.toStringAsFixed(3)}',
        layer: 'COORDS',
        height: textH,
      ));
    }

    final file = await DxfService.exportToDxf(
      lines: dxfLines,
      nodes: dxfNodes,
      polylines: dxfPolylines,
      texts: dxfTexts,
    );
    if (!mounted) return;
    await _publishFiles([file], 'تم حفظ ملف الأوتوكاد (DXF)');
  }

  Future<void> _exportCsv() async {
    final extra = <String>[];
    for (int i = 0; i < _ann.areas.length; i++) {
      final pts = _ann.areas[i].points;
      final a = _areaM2(pts);
      final lp = GeometryUtils.polygonLabelPoint(pts);
      extra.add('AREA_SQM,${i + 1},${lp.x.toStringAsFixed(2)},${lp.y.toStringAsFixed(2)},,,${a?.toStringAsFixed(4) ?? ''},');
    }
    for (int i = 0; i < _ann.coordLabels.length; i++) {
      final c = _ann.coordLabels[i];
      final w = _transform?.mapPixelToWorld(c.anchor);
      extra.add('COORDINATE,${i + 1},${w?.x.toStringAsFixed(4) ?? ''},${w?.y.toStringAsFixed(4) ?? ''},'
          '${c.anchor.x.toStringAsFixed(2)},${c.anchor.y.toStringAsFixed(2)},,');
    }
    for (int i = 0; i < _ann.angles.length; i++) {
      final g = _ann.angles[i];
      extra.add('ANGLE_DEG,${i + 1},${g.vertex.x.toStringAsFixed(2)},${g.vertex.y.toStringAsFixed(2)},,,'
          '${GeometryUtils.angleDegrees(g.a, g.vertex, g.b).toStringAsFixed(4)},');
    }
    for (int i = 0; i < _ann.shapes.length; i++) {
      final sh = _ann.shapes[i];
      final pts = (sh.kind == DrawKind.spline && sh.points.length >= 3)
          ? GeometryUtils.catmullRom(sh.points, closed: sh.closed)
          : sh.points;
      double? total = 0;
      for (int k = 0; k + 1 < pts.length; k++) {
        final d = _lengthM(pts[k], pts[k + 1]);
        if (d == null) {
          total = null;
          break;
        }
        total = total! + d;
      }
      extra.add('DRAW_LENGTH,${i + 1},${sh.points.first.x.toStringAsFixed(2)},${sh.points.first.y.toStringAsFixed(2)},,,${total?.toStringAsFixed(4) ?? ''},');
    }
    final file = await _exporter.exportCsv(
      measuredSegments: _measuredSegments,
      controlPoints: _controlPoints,
      transform: _transform,
      extraRows: extra,
    );
    if (!mounted) return;
    await _publishFiles([file], 'تم تصدير جدول البيانات (CSV)');
  }

  Future<void> _importAndOverlayDxf() async {
    if (_transform == null) {
      setState(() {
        _statusBanner = 'لمطابقة ملف DXF فوق الصورة: أدخل نقطتي تحكم أولاً.';
        _mode = WorkspaceMode.addControlPoint;
      });
      return;
    }

    final dxf = await DxfService.pickAndParseDxf();
    if (dxf == null || !mounted) return;
    setState(() {
      _importedDxf = dxf;
      _statusBanner = 'تم استيراد ومطابقة ${dxf.lines.length} خط و ${dxf.points.length} عقدة من ملف DXF.';
    });
  }

  Future<void> _exportWithWatermark() async {
    final wmCtrl = TextEditingController(text: 'Scanner Map - Verified');
    final wmText = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تصدير مع علامة مائية (PNG + PDF)'),
        content: TextField(
          controller: wmCtrl,
          decoration: const InputDecoration(labelText: 'نص العلامة المائية'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, wmCtrl.text.trim()),
            child: const Text('تصدير وحفظ'),
          ),
        ],
      ),
    );

    if (wmText == null || wmText.isEmpty) return;

    final scaleInfo = _metersPerPixel != null
        ? 'Scale 1:${widget.initialScaleDenom.toInt()} (${(_metersPerPixel! * 100).toStringAsFixed(2)} cm/px)'
        : 'Uncalibrated';
    final out = await _exporter.exportWithWatermark(
      baseImagePng: _activeBlueprint.undistortedPng,
      watermarkText: wmText,
      metadataFooter: 'Scanner Map | $scaleInfo | $wmText',
      measuredDistancesMeters: _measuredSegments.map((e) => e.$3).toList(),
      transform: _transform,
      references: _references,
      measuredSegments: _measuredSegments,
      controlPoints: _controlPoints,
      detectedGraph: _detectedGraph,
    );

    if (!mounted) return;
    await _publishFiles([out.pngFile, out.pdfFile], 'تم التصدير بعلامة مائية (PDF و PNG)');
  }

  Future<void> _promptForControlCoordinates(Point2D px) async {
    final xCtrl = TextEditingController();
    final yCtrl = TextEditingController();
    final result = await showDialog<(double, double)>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إدخال الإحداثيات المعروفة (E, N)'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: xCtrl, decoration: const InputDecoration(labelText: 'X / Easting (متر)')),
            TextField(controller: yCtrl, decoration: const InputDecoration(labelText: 'Y / Northing (متر)')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () {
              final x = double.tryParse(xCtrl.text);
              final y = double.tryParse(yCtrl.text);
              if (x != null && y != null) Navigator.pop(ctx, (x, y));
            },
            child: const Text('إضافة نقطة تحكم'),
          ),
        ],
      ),
    );

    if (result != null) {
      _pushUndo();
      setState(() {
        _controlPoints.add(ControlPointPair(
          imagePx: px,
          worldMeters: Point2D(result.$1, result.$2),
        ));
        _recomputeTransform();
        if (_transform != null) {
          final warnStr = _transform!.warnings.isNotEmpty ? ' | ${_transform!.warnings.first}' : '';
          _statusBanner =
              'تم ربط ${_controlPoints.length} نقاط | RMS: ${_transform!.rmsErrorCm.toStringAsFixed(2)} سم$warnStr';
        } else {
          _statusBanner = 'تمت إضافة النقطة 1. أضف نقطة ثانية على الأقل.';
        }
        _activeTaps.clear();
      });
    } else {
      setState(() => _activeTaps.clear());
    }
  }

  Widget _scrollRow(List<Widget> children) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: children),
      );

  Widget _modeChip(String label, IconData icon, WorkspaceMode mode, String hint, {bool enabled = true}) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: _ModeChip(
        label: label,
        icon: icon,
        selected: _mode == mode,
        enabled: enabled,
        onTap: () => setState(() {
          _mode = mode;
          _activeTaps.clear();
          _statusBanner = hint;
        }),
      ),
    );
  }

  Widget _smallChoice(String label, bool selected, VoidCallback onTap, {IconData? icon}) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: ChoiceChip(
        avatar: icon == null
            ? null
            : Icon(icon, size: 15, color: selected ? AppTheme.bgCanvas : AppTheme.textSecondary),
        label: Text(label),
        selected: selected,
        selectedColor: AppTheme.accentAmber,
        labelStyle: TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          color: selected ? AppTheme.bgCanvas : AppTheme.textPrimary,
        ),
        visualDensity: VisualDensity.compact,
        onSelected: (_) => onTap(),
      ),
    );
  }

  Widget _toolAction(String label, IconData icon, VoidCallback? onTap, {Color? color}) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 4),
      child: TextButton.icon(
        onPressed: onTap,
        icon: Icon(icon, size: 17, color: onTap == null ? AppTheme.textSecondary : (color ?? AppTheme.accentCyan)),
        label: Text(label, style: TextStyle(fontSize: 12.5, color: onTap == null ? AppTheme.textSecondary : (color ?? AppTheme.accentCyan))),
      ),
    );
  }

  Widget _contextPanel() {
    if (_mode == WorkspaceMode.area) {
      return Container(
        width: double.infinity,
        color: AppTheme.bgElevated,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: _scrollRow([
          _toolAction('إغلاق وحساب', Icons.check_circle_outline, _areaDraft.length >= 3 ? _closeArea : null,
              color: AppTheme.accentEmerald),
          _toolAction('تراجع نقطة', Icons.backspace_outlined,
              _areaDraft.isEmpty ? null : () => setState(() => _areaDraft.removeLast())),
          _toolAction('مسح المسودة', Icons.layers_clear_outlined,
              _areaDraft.isEmpty ? null : () => setState(_areaDraft.clear), color: AppTheme.accentCoral),
        ]),
      );
    }
    if (_mode == WorkspaceMode.draw) {
      final isAngle = _drawTool == DrawTool.angle;
      return Container(
        width: double.infinity,
        color: AppTheme.bgElevated,
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _scrollRow([
              _smallChoice('خطوط متتالية', _drawTool == DrawTool.polyline, () => setState(() {
                    _drawTool = DrawTool.polyline;
                    _drawDraft.clear();
                  }), icon: Icons.timeline_rounded),
              _smallChoice('منحنى', _drawTool == DrawTool.spline, () => setState(() {
                    _drawTool = DrawTool.spline;
                    _drawDraft.clear();
                  }), icon: Icons.gesture_rounded),
              _smallChoice('زاوية', _drawTool == DrawTool.angle, () => setState(() {
                    _drawTool = DrawTool.angle;
                    _drawDraft.clear();
                    _statusBanner = 'ثبّت 3 نقاط: طرف أول، ثم الرأس، ثم طرف ثانٍ.';
                  }), icon: Icons.square_foot_rounded),
            ]),
            if (!isAngle) ...[
              _scrollRow([
                _smallChoice('حر', _constraint == DrawConstraint.free, () => setState(() {
                      _constraint = DrawConstraint.free;
                      _constraintRef = null;
                    })),
                _smallChoice('تعامد Ortho', _constraint == DrawConstraint.ortho, () => setState(() {
                      _constraint = DrawConstraint.ortho;
                      _constraintRef = null;
                      _statusBanner = 'التعامد: الخط الجديد أفقي أو رأسي تماماً.';
                    })),
                _smallChoice('توازٍ', _constraint == DrawConstraint.parallel, () => setState(() {
                      _constraint = DrawConstraint.parallel;
                      _constraintRef = null;
                      _statusBanner = 'التوازي: اضغط مطولاً فوق خط لاختياره مرجعاً.';
                    })),
                _smallChoice('عمودي ⊥', _constraint == DrawConstraint.perpendicular, () => setState(() {
                      _constraint = DrawConstraint.perpendicular;
                      _constraintRef = null;
                      _statusBanner = 'العمودي: اضغط مطولاً فوق خط لاختياره مرجعاً.';
                    })),
                if (_constraint == DrawConstraint.parallel || _constraint == DrawConstraint.perpendicular)
                  ActionChip(
                    label: Text(_constraintRef == null ? 'لم يُحدد مرجع' : 'تغيير المرجع', style: const TextStyle(fontSize: 12)),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _constraintRef = null),
                  ),
              ]),
              _scrollRow([
                _toolAction('U تراجع', Icons.undo_rounded, _drawDraft.isEmpty ? null : _drawUndoPoint),
                _toolAction('C إغلاق', Icons.change_history_rounded,
                    _drawDraft.length >= 3 ? () => _drawFinish(close: true) : null),
                _toolAction('إنهاء', Icons.check_circle_outline,
                    _drawDraft.length >= 2 ? () => _drawFinish() : null, color: AppTheme.accentEmerald),
              ]),
            ],
          ],
        ),
      );
    }
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('مساحة CAD', style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            tooltip: 'تراجع',
            icon: const Icon(Icons.undo_rounded),
            onPressed: _undoStack.isEmpty ? null : _undo,
          ),
          IconButton(
            tooltip: 'إعادة',
            icon: const Icon(Icons.redo_rounded),
            onPressed: _redoStack.isEmpty ? null : _redo,
          ),
          IconButton(
            tooltip: _snapEnabled
                ? 'التقاط تفضيلي مفعّل (اضغط للوضع الحر)'
                : 'وضع حر بدون التزام بالعقد (اضغط لتفعيل الالتقاط)',
            icon: Icon(
              _snapEnabled ? Icons.gps_fixed_rounded : Icons.gps_off_rounded,
              color: _snapEnabled ? AppTheme.accentCyan : null,
            ),
            onPressed: () {
              setState(() {
                _snapEnabled = !_snapEnabled;
                _statusBanner = _snapEnabled
                    ? 'تم تفعيل الالتقاط التفضيلي (يمكنك التقريب لوضع نقاط قريبة بحرية).'
                    : 'تم تفعيل الوضع الحر — لن يتم إلزامك بأي عقد أو خطوط مكتشفة.';
              });
            },
          ),
          IconButton(
            tooltip: _showNodes ? 'إخفاء العقد الملتقطة' : 'إظهار العقد الملتقطة',
            icon: Icon(_showNodes ? Icons.visibility_rounded : Icons.visibility_off_rounded),
            onPressed: () => setState(() => _showNodes = !_showNodes),
          ),
          IconButton(
            tooltip: 'تعرف تلقائي على العقد',
            icon: const Icon(Icons.hub_rounded, color: AppTheme.accentEmerald),
            onPressed: _autoDetectNodes,
          ),
          IconButton(
            tooltip: 'إدارة وحذف القياسات',
            icon: const Icon(Icons.list_alt_rounded),
            onPressed: _openMeasurementsManager,
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (val) {
              if (val == 'rectify') _rectifyPaperTilt();
              if (val == 'save_proj') _saveProject();
              if (val == 'export_dxf') _exportAutoCadDxf();
              if (val == 'import_dxf') _importAndOverlayDxf();
              if (val == 'export_csv') _exportCsv();
              if (val == 'watermark') _exportWithWatermark();
              if (val == 'save_gallery') _saveImageToGalleryAction();
              if (val == 'annot_mgr') _openAnnotationsManager();
              if (val == 'hold_dur') _chooseHoldDuration();
              if (val == 'toggle_skel') setState(() => _showSkeleton = !_showSkeleton);
              if (val == 'toggle_y') {
                setState(() {
                  _invertYOverride = !(_invertYOverride ?? true);
                  _recomputeTransform();
                });
              }
              if (val == 'toggle_ransac') {
                setState(() {
                  _useHomographyRansac = !_useHomographyRansac;
                  _preferHelmert = !_useHomographyRansac;
                  _recomputeTransform();
                });
              }
            },
            itemBuilder: (_) => [
              if (_canRectifyTilt)
                const PopupMenuItem(value: 'rectify', child: Text('ضبط ميلان الورقة (مدمج)')),
              const PopupMenuItem(value: 'annot_mgr', child: Text('المساحات والإحداثيات والرسومات')),
              const PopupMenuItem(value: 'save_proj', child: Text('حفظ المشروع')),
              const PopupMenuItem(value: 'export_dxf', child: Text('حفظ كملف أوتوكاد (DXF)')),
              const PopupMenuItem(value: 'import_dxf', child: Text('استيراد DXF ومطابقته')),
              const PopupMenuItem(value: 'export_csv', child: Text('تصدير جدول البيانات (CSV)')),
              const PopupMenuItem(value: 'watermark', child: Text('تصدير بعلامة مائية (PNG/PDF)')),
              const PopupMenuItem(value: 'save_gallery', child: Text('حفظ الصورة في المعرض')),
              PopupMenuItem(value: 'hold_dur', child: Text('مدة التثبيت (${_holdMs / 1000} ث)')),
              const PopupMenuItem(value: 'toggle_y', child: Text('قلب محور Y للخرائط')),
              if (_controlPoints.length >= 4)
                PopupMenuItem(
                  value: 'toggle_ransac',
                  child: Text(_useHomographyRansac ? 'استخدام Helmert' : 'استخدام Homography RANSAC'),
                ),
              const PopupMenuItem(value: 'toggle_skel', child: Text('تبديل طبقة الخطوط المنحّفة')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppTheme.bgSurface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.borderSubtle),
            ),
            child: Text(_statusBanner, style: const TextStyle(fontSize: 12.5, color: AppTheme.textPrimary)),
          ),
          if (_pendingMeasurement != null)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.bgElevated,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.accentCyan.withAlpha(140)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  TextButton.icon(
                    onPressed: _confirmPendingMeasurement,
                    icon: const Icon(Icons.check_circle, color: AppTheme.accentEmerald, size: 18),
                    label: const Text('تأكيد', style: TextStyle(color: AppTheme.accentEmerald)),
                  ),
                  TextButton.icon(
                    onPressed: _editPendingMeasurement,
                    icon: const Icon(Icons.edit, color: AppTheme.accentAmber, size: 18),
                    label: const Text('تعديل', style: TextStyle(color: AppTheme.accentAmber)),
                  ),
                  TextButton.icon(
                    onPressed: _deletePendingMeasurement,
                    icon: const Icon(Icons.delete, color: AppTheme.accentCoral, size: 18),
                    label: const Text('حذف', style: TextStyle(color: AppTheme.accentCoral)),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Stack(
              key: _canvasStackKey,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    _containerSize = constraints.biggest;
                    return InteractiveViewer(
                      transformationController: _transformController,
                      maxScale: 20.0,
                      // التحريك بإصبع واحد فقط عبر زر اليد؛ والتكبير بالقرص دائماً
                      panEnabled: _panMode,
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: _onPointerDown,
                        onPointerMove: _onPointerMove,
                        onPointerUp: _onPointerUp,
                        onPointerCancel: _onPointerUp,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Image.memory(
                              _showSkeleton ? _activeBlueprint.skeletonPng : _activeBlueprint.undistortedPng,
                              fit: BoxFit.contain,
                              filterQuality: FilterQuality.high,
                              gaplessPlayback: true,
                            ),
                            AnimatedBuilder(
                              animation: Listenable.merge([_transformController, _holdCtrl]),
                              builder: (_, __) => CustomPaint(
                                painter: BlueprintOverlayPainter(
                                  imageSize: Size(
                                    _activeBlueprint.width.toDouble(),
                                    _activeBlueprint.height.toDouble(),
                                  ),
                                  zoomScale: _zoom().clamp(1.0, 20.0),
                                  activeTaps: _activeTaps,
                                  references: _references,
                                  measuredSegments: _measuredSegments,
                                  pendingMeasurement: _pendingMeasurement,
                                  controlPoints: _controlPoints,
                                  detectedGraph: _detectedGraph,
                                  showNodes: _showNodes,
                                  importedDxf: _importedDxf,
                                  worldTransform: _transform,
                                  annotations: _ann,
                                  areaDraft: _areaDraft,
                                  drawDraft: _drawDraft,
                                  drawDraftKind: _drawKind(),
                                  constraintRef: _constraintRef,
                                  lengthMeters: _lengthM,
                                  areaM2: _areaM2,
                                  coordText: _coordTextFor,
                                  holdPoint: _holdImgPt,
                                  holdProgress: _holdCtrl.value,
                                  holdText: _holdText,
                                  grabbedPoint: _grabPoint,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
                PositionedDirectional(
                  start: 12,
                  bottom: 12,
                  child: FloatingActionButton.small(
                    heroTag: 'pan_toggle',
                    tooltip: _panMode ? 'العودة إلى وضع الالتقاط' : 'تحريك الصورة',
                    backgroundColor: _panMode ? AppTheme.accentCyan : AppTheme.bgElevated,
                    foregroundColor: _panMode ? AppTheme.bgCanvas : AppTheme.textPrimary,
                    onPressed: () {
                      _cancelHold();
                      setState(() {
                        _panMode = !_panMode;
                        _statusBanner = _panMode
                            ? 'وضع تحريك الصورة: اسحب بإصبع واحد. اضغط الزر مجدداً للعودة للالتقاط.'
                            : 'وضع الالتقاط: اضغط مطولاً لتثبيت النقطة.';
                      });
                    },
                    child: Icon(_panMode ? Icons.touch_app_rounded : Icons.pan_tool_alt_rounded),
                  ),
                ),
                if (_loupeStackPos != null && (_holdImgPt != null || _grab != null))
                  Builder(builder: (_) {
                    const loupeSize = 116.0;
                    const half = loupeSize / 2;
                    final pos = _loupeStackPos!;
                    final maxW = math.max(loupeSize + 16, _containerSize.width);
                    final maxH = math.max(loupeSize + 16, _containerSize.height);
                    final left = (pos.dx - half).clamp(8.0, maxW - loupeSize - 8.0);
                    final top = (pos.dy - half - 96.0).clamp(8.0, maxH - loupeSize - 8.0);
                    return Positioned(
                      left: left,
                      top: top,
                      child: IgnorePointer(
                        child: RawMagnifier(
                          decoration: const MagnifierDecoration(
                            shape: CircleBorder(
                              side: BorderSide(color: AppTheme.accentCyan, width: 2.5),
                            ),
                            shadows: [
                              BoxShadow(color: Colors.black54, blurRadius: 12, spreadRadius: 2),
                            ],
                          ),
                          size: const Size(loupeSize, loupeSize),
                          magnificationScale: 2.6,
                          focalPointOffset: Offset(
                            pos.dx - (left + half),
                            pos.dy - (top + half),
                          ),
                          child: Center(
                            child: Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(color: AppTheme.accentAmber, width: 1.5),
                              ),
                              child: Center(
                                child: Container(
                                  width: 3,
                                  height: 3,
                                  decoration: const BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: AppTheme.accentCoral,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
              ],
            ),
          ),
          _contextPanel(),
          Container(
            color: AppTheme.bgSurface,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 18),
                child: _scrollRow([
                  _modeChip('1. مرجعي (${_references.length})', Icons.straighten, WorkspaceMode.setReferenceScale,
                      'اضغط مطولاً على نقطتين لإدخال قياس مرجعي.'),
                  _modeChip('2. قياس مسافة', Icons.architecture, WorkspaceMode.measureDistance,
                      'اضغط مطولاً على نقطتين (أو نقطتين مرجعيتين) لقياس المسافة.'),
                  _modeChip('3. نقاط تحكم (${_controlPoints.length})', Icons.pin_drop, WorkspaceMode.addControlPoint,
                      'اضغط مطولاً على نقطة التحكم ثم أدخل إحداثياتها.'),
                  _modeChip('4. إحداثيات', Icons.my_location, WorkspaceMode.extractCoord,
                      'اضغط مطولاً على أي نقطة لكتابة إحداثياتها فوقها.',
                      enabled: _transform != null),
                  _modeChip('5. مساحة', Icons.crop_square_rounded, WorkspaceMode.area,
                      'ثبّت العقد على أطراف الشكل بالضغط المطوّل ثم "إغلاق وحساب".'),
                  _modeChip('6. رسم', Icons.draw_rounded, WorkspaceMode.draw,
                      'اختر أداة الرسم ثم ثبّت النقاط بالضغط المطوّل.'),
                ]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum DrawTool { polyline, spline, angle }

enum DrawConstraint { free, ortho, parallel, perpendicular }

class _GrabTarget {
  final String kind;
  final int i;
  final int j;
  const _GrabTarget(this.kind, this.i, [this.j = 0]);
}

class _ModeChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  const _ModeChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      avatar: Icon(icon, size: 16, color: selected ? AppTheme.bgCanvas : AppTheme.textSecondary),
      label: Text(label),
      selected: selected,
      selectedColor: AppTheme.accentCyan,
      labelStyle: TextStyle(
        color: selected ? AppTheme.bgCanvas : AppTheme.textPrimary,
        fontWeight: selected ? FontWeight.bold : FontWeight.normal,
        fontSize: 12.5,
      ),
      onSelected: enabled ? (_) => onTap() : null,
    );
  }
}
