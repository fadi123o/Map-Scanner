import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/export/dxf_service.dart';
import '../../core/export/export_watermark_service.dart';
import '../../core/geometry/coordinate_mapper.dart';
import '../../core/geometry/scale_and_perspective.dart';
import '../../core/geometry/tilt_rectifier.dart';
import '../../core/storage/project_storage_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/vision/blueprint_processor.dart';

enum WorkspaceMode { setReferenceScale, addControlPoint, measureDistance, extractCoord }

class _WorkspaceSnapshot {
  final ProcessedBlueprint? blueprintOverride;
  final List<ReferenceMeasurement> references;
  final List<(Point2D, Point2D, double)> measuredSegments;
  final List<ControlPointPair> controlPoints;
  final double? metersPerPixel;
  final DetectedVectorGraph? detectedGraph;

  const _WorkspaceSnapshot({
    this.blueprintOverride,
    required this.references,
    required this.measuredSegments,
    required this.controlPoints,
    required this.metersPerPixel,
    required this.detectedGraph,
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

class _MeasurementWorkspaceScreenState extends State<MeasurementWorkspaceScreen> {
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
  String _statusBanner = 'حدد نقطتين لإدخال قياس مرجعي (أو استخدم "تعرف على العقد").';

  @override
  void initState() {
    super.initState();
    _activeBlueprint = widget.blueprint;
    if (widget.loadedProject != null) {
      final p = widget.loadedProject!;
      _references = List.from(p.references);
      _measuredSegments = List.from(p.measuredSegments);
      _controlPoints = List.from(p.controlPoints);
      _metersPerPixel = p.metersPerPixel;
      _recomputeTransform();
      _statusBanner = 'تم فتح المشروع "${p.name}".';
    }
  }

  @override
  void dispose() {
    _transformController.dispose();
    super.dispose();
  }

  void _pushUndo({bool includeBlueprint = false}) {
    _undoStack.add(_WorkspaceSnapshot(
      blueprintOverride: includeBlueprint ? _activeBlueprint : null,
      references: List.from(_references),
      measuredSegments: List.from(_measuredSegments),
      controlPoints: List.from(_controlPoints),
      metersPerPixel: _metersPerPixel,
      detectedGraph: _detectedGraph,
    ));
    _redoStack.clear();
  }

  void _restoreSnapshot(_WorkspaceSnapshot snap) {
    if (snap.blueprintOverride != null) _activeBlueprint = snap.blueprintOverride!;
    _references = List.from(snap.references);
    _measuredSegments = List.from(snap.measuredSegments);
    _controlPoints = List.from(snap.controlPoints);
    _metersPerPixel = snap.metersPerPixel;
    _detectedGraph = snap.detectedGraph;
    _pendingMeasurement = null;
    _activeTaps.clear();
    _recomputeTransform();
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    final prev = _undoStack.removeLast();
    _redoStack.add(_WorkspaceSnapshot(
      blueprintOverride: prev.blueprintOverride != null ? _activeBlueprint : null,
      references: List.from(_references),
      measuredSegments: List.from(_measuredSegments),
      controlPoints: List.from(_controlPoints),
      metersPerPixel: _metersPerPixel,
      detectedGraph: _detectedGraph,
    ));
    setState(() {
      _restoreSnapshot(prev);
      _statusBanner = 'تم التراجع عن آخر خطوة.';
    });
  }

  void _redo() {
    if (_redoStack.isEmpty) return;
    final next = _redoStack.removeLast();
    _undoStack.add(_WorkspaceSnapshot(
      blueprintOverride: next.blueprintOverride != null ? _activeBlueprint : null,
      references: List.from(_references),
      measuredSegments: List.from(_measuredSegments),
      controlPoints: List.from(_controlPoints),
      metersPerPixel: _metersPerPixel,
      detectedGraph: _detectedGraph,
    ));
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
    } else {
      _transform = null;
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
    if (_detectedGraph != null) {
      Point2D? nearestNode;
      double bestD = 12.0;
      for (final n in _detectedGraph!.nodes) {
        final d = n.distanceTo(rawImgPt);
        if (d < bestD) {
          bestD = d;
          nearestNode = n;
        }
      }
      if (nearestNode != null) return nearestNode;
    }

    final snapped = BlueprintProcessor.snapToSubPixelFromRaw(
      rawSkeletonBytes: _activeBlueprint.rawSkeletonBytes,
      rawGrayBytes: _activeBlueprint.rawGrayBytes,
      width: _activeBlueprint.width,
      height: _activeBlueprint.height,
      tapX: rawImgPt.x,
      tapY: rawImgPt.y,
    );
    return Point2D(snapped.x, snapped.y);
  }

  void _handleTap(TapDownDetails details, Size containerSize) {
    final rawImgPt = _widgetOffsetToImagePixel(details.localPosition, containerSize);
    if (rawImgPt == null) return;

    final pt = _snapPoint(rawImgPt);
    setState(() => _activeTaps.add(pt));

    if (_mode == WorkspaceMode.setReferenceScale && _activeTaps.length == 2) {
      _promptForReferenceLength(_activeTaps[0], _activeTaps[1]);
    } else if (_mode == WorkspaceMode.measureDistance && _activeTaps.length == 2) {
      if (_metersPerPixel != null) {
        final dist = ScaleCalculator.measureDistanceMeters(
          a: _activeTaps[0],
          b: _activeTaps[1],
          metersPerPixel: _metersPerPixel!,
        );
        setState(() {
          _pendingMeasurement = (_activeTaps[0], _activeTaps[1], dist);
          _statusBanner = 'قياس معلق: ${dist.toStringAsFixed(3)} م (${(dist * 100).toStringAsFixed(1)} سم) — أكّد أو عدّل أو احذف.';
          _activeTaps.clear();
        });
      } else {
        setState(() {
          _statusBanner = 'يرجى معايرة المقياس أولاً عبر إضافة قياس مرجعي.';
          _activeTaps.clear();
        });
      }
    } else if (_mode == WorkspaceMode.addControlPoint) {
      _promptForControlCoordinates(pt);
    } else if (_mode == WorkspaceMode.extractCoord && _transform != null) {
      final world = _transform!.mapPixelToWorld(pt);
      setState(() {
        _statusBanner = 'إحداثيات النقطة: E=${world.x.toStringAsFixed(3)} م, N=${world.y.toStringAsFixed(3)} م';
        _activeTaps.clear();
      });
    }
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

  Future<void> _rectifyPaperTilt() async {
    if (_references.length < 3) return;

    final rect = TiltRectifier.solveFromLineMeasurements(
      measurements: _references,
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

    if (!mounted) return;
    setState(() {
      _activeBlueprint = updatedBlueprint;
      _references = transformedRefs;
      _measuredSegments = transformedMeasured;
      _controlPoints = transformedCps;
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
    );
    if (!mounted) return;
    setState(() => _statusBanner = 'تم حفظ المشروع "$name" (${file.parent.path})');
  }

  void _notifyExportedFile(File file, String label) {
    setState(() => _statusBanner = '$label: ${file.path}');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(label),
        action: SnackBarAction(
          label: 'مشاركة',
          onPressed: () => ExportWatermarkService.shareExportedFile(file, subject: label),
        ),
      ),
    );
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

    final file = await DxfService.exportToDxf(lines: dxfLines, nodes: dxfNodes);
    if (!mounted) return;
    _notifyExportedFile(file, 'تم حفظ ملف الأوتوكاد (DXF)');
  }

  Future<void> _exportCsv() async {
    final file = await _exporter.exportCsv(
      measuredSegments: _measuredSegments,
      controlPoints: _controlPoints,
      transform: _transform,
    );
    if (!mounted) return;
    _notifyExportedFile(file, 'تم تصدير جدول البيانات (CSV)');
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
    _notifyExportedFile(out.pdfFile, 'تم التصدير بعلامة مائية (PDF و PNG)');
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
              if (_references.length >= 3)
                const PopupMenuItem(value: 'rectify', child: Text('ضبط ميلان الورقة')),
              const PopupMenuItem(value: 'save_proj', child: Text('حفظ المشروع')),
              const PopupMenuItem(value: 'export_dxf', child: Text('حفظ كملف أوتوكاد (DXF)')),
              const PopupMenuItem(value: 'import_dxf', child: Text('استيراد DXF ومطابقته')),
              const PopupMenuItem(value: 'export_csv', child: Text('تصدير جدول البيانات (CSV)')),
              const PopupMenuItem(value: 'watermark', child: Text('تصدير بعلامة مائية (PNG/PDF)')),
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
            child: LayoutBuilder(
              builder: (context, constraints) {
                final containerSize = constraints.biggest;
                return InteractiveViewer(
                  transformationController: _transformController,
                  maxScale: 20.0,
                  child: GestureDetector(
                    onTapDown: (d) => _handleTap(d, containerSize),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.memory(
                          _showSkeleton ? _activeBlueprint.skeletonPng : _activeBlueprint.undistortedPng,
                          fit: BoxFit.contain,
                        ),
                        AnimatedBuilder(
                          animation: _transformController,
                          builder: (_, __) => CustomPaint(
                            painter: _BlueprintOverlayPainter(
                              imageSize: Size(_activeBlueprint.width.toDouble(), _activeBlueprint.height.toDouble()),
                              zoomScale: _transformController.value.getMaxScaleOnAxis().clamp(1.0, 20.0),
                              activeTaps: _activeTaps,
                              references: _references,
                              measuredSegments: _measuredSegments,
                              pendingMeasurement: _pendingMeasurement,
                              controlPoints: _controlPoints,
                              detectedGraph: _detectedGraph,
                              importedDxf: _importedDxf,
                              worldTransform: _transform,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          Container(
            color: AppTheme.bgSurface,
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _ModeChip(
                    label: '1. مرجعي (${_references.length})',
                    icon: Icons.straighten,
                    selected: _mode == WorkspaceMode.setReferenceScale,
                    onTap: () => setState(() {
                      _mode = WorkspaceMode.setReferenceScale;
                      _activeTaps.clear();
                    }),
                  ),
                  const SizedBox(width: 8),
                  _ModeChip(
                    label: '2. قياس مسافة',
                    icon: Icons.architecture,
                    selected: _mode == WorkspaceMode.measureDistance,
                    onTap: () => setState(() {
                      _mode = WorkspaceMode.measureDistance;
                      _activeTaps.clear();
                    }),
                  ),
                  const SizedBox(width: 8),
                  _ModeChip(
                    label: '3. نقاط تحكم (${_controlPoints.length})',
                    icon: Icons.pin_drop,
                    selected: _mode == WorkspaceMode.addControlPoint,
                    onTap: () => setState(() {
                      _mode = WorkspaceMode.addControlPoint;
                      _activeTaps.clear();
                    }),
                  ),
                  const SizedBox(width: 8),
                  _ModeChip(
                    label: '4. إحداثيات',
                    icon: Icons.my_location,
                    selected: _mode == WorkspaceMode.extractCoord,
                    enabled: _transform != null,
                    onTap: () => setState(() {
                      _mode = WorkspaceMode.extractCoord;
                      _activeTaps.clear();
                    }),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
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

class _BlueprintOverlayPainter extends CustomPainter {
  final Size imageSize;
  final double zoomScale;
  final List<Point2D> activeTaps;
  final List<ReferenceMeasurement> references;
  final List<(Point2D, Point2D, double)> measuredSegments;
  final (Point2D, Point2D, double)? pendingMeasurement;
  final List<ControlPointPair> controlPoints;
  final DetectedVectorGraph? detectedGraph;
  final DxfDrawingData? importedDxf;
  final CoordinateTransformResult? worldTransform;

  const _BlueprintOverlayPainter({
    required this.imageSize,
    required this.zoomScale,
    required this.activeTaps,
    required this.references,
    required this.measuredSegments,
    required this.pendingMeasurement,
    required this.controlPoints,
    required this.detectedGraph,
    required this.importedDxf,
    required this.worldTransform,
  });

  Offset _toCanvas(Point2D pt, Size canvasSize) {
    final scale = math.min(canvasSize.width / imageSize.width, canvasSize.height / imageSize.height);
    final dx = (canvasSize.width - imageSize.width * scale) / 2.0;
    final dy = (canvasSize.height - imageSize.height * scale) / 2.0;
    return Offset(pt.x * scale + dx, pt.y * scale + dy);
  }

  void _drawPrecisionCrosshair(Canvas canvas, Offset center, Color color) {
    final r = 1.6 / zoomScale;
    final arm = 5.5 / zoomScale;
    final stroke = 1.1 / zoomScale;
    final paint = Paint()
      ..color = color
      ..strokeWidth = stroke
      ..style = PaintingStyle.stroke;

    canvas.drawLine(Offset(center.dx - arm, center.dy), Offset(center.dx + arm, center.dy), paint);
    canvas.drawLine(Offset(center.dx, center.dy - arm), Offset(center.dx, center.dy + arm), paint);
    canvas.drawCircle(center, r, Paint()..color = color);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (imageSize.width <= 0 || imageSize.height <= 0) return;
    final stroke = 1.3 / zoomScale;

    if (detectedGraph != null) {
      final graphLinePaint = Paint()
        ..color = AppTheme.accentEmerald.withAlpha(170)
        ..strokeWidth = 1.0 / zoomScale
        ..style = PaintingStyle.stroke;
      if (detectedGraph!.polylines.isNotEmpty) {
        for (final poly in detectedGraph!.polylines) {
          if (poly.length < 2) continue;
          final path = Path();
          final p0 = _toCanvas(poly.first, size);
          path.moveTo(p0.dx, p0.dy);
          for (int i = 1; i < poly.length; i++) {
            final pi = _toCanvas(poly[i], size);
            path.lineTo(pi.dx, pi.dy);
          }
          canvas.drawPath(path, graphLinePaint);
        }
      } else {
        for (final seg in detectedGraph!.segments) {
          final a = _toCanvas(detectedGraph!.nodes[seg.$1], size);
          final b = _toCanvas(detectedGraph!.nodes[seg.$2], size);
          canvas.drawLine(a, b, graphLinePaint);
        }
      }
      for (final node in detectedGraph!.nodes) {
        _drawPrecisionCrosshair(canvas, _toCanvas(node, size), AppTheme.accentEmerald);
      }
    }

    if (importedDxf != null && worldTransform != null) {
      final dxfPaint = Paint()
        ..color = const Color(0xFFFF40FF)
        ..strokeWidth = 1.4 / zoomScale;
      for (final line in importedDxf!.lines) {
        final a = _toCanvas(worldTransform!.mapWorldToPixel(line.start), size);
        final b = _toCanvas(worldTransform!.mapWorldToPixel(line.end), size);
        canvas.drawLine(a, b, dxfPaint);
      }
      for (final pt in importedDxf!.points) {
        _drawPrecisionCrosshair(canvas, _toCanvas(worldTransform!.mapWorldToPixel(pt), size), const Color(0xFFFF40FF));
      }
      for (final txt in importedDxf!.texts) {
        final pos = _toCanvas(worldTransform!.mapWorldToPixel(txt.position), size);
        final tp = TextPainter(
          text: TextSpan(
            text: txt.text,
            style: TextStyle(
              color: const Color(0xFFFF80FF),
              fontSize: 10.0 / zoomScale,
              fontWeight: FontWeight.bold,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, pos);
      }
    }

    final refPaint = Paint()..color = AppTheme.accentAmber..strokeWidth = stroke;
    for (final r in references) {
      final a = _toCanvas(r.p1Px, size);
      final b = _toCanvas(r.p2Px, size);
      canvas.drawLine(a, b, refPaint);
      _drawPrecisionCrosshair(canvas, a, AppTheme.accentAmber);
      _drawPrecisionCrosshair(canvas, b, AppTheme.accentAmber);
    }

    final measPaint = Paint()..color = AppTheme.accentCyan..strokeWidth = stroke;
    for (final seg in measuredSegments) {
      final a = _toCanvas(seg.$1, size);
      final b = _toCanvas(seg.$2, size);
      canvas.drawLine(a, b, measPaint);
      _drawPrecisionCrosshair(canvas, a, AppTheme.accentCyan);
      _drawPrecisionCrosshair(canvas, b, AppTheme.accentCyan);
    }

    if (pendingMeasurement != null) {
      final a = _toCanvas(pendingMeasurement!.$1, size);
      final b = _toCanvas(pendingMeasurement!.$2, size);
      canvas.drawLine(a, b, Paint()..color = Colors.white..strokeWidth = stroke * 1.2);
      _drawPrecisionCrosshair(canvas, a, Colors.white);
      _drawPrecisionCrosshair(canvas, b, Colors.white);
    }

    for (final cp in controlPoints) {
      _drawPrecisionCrosshair(canvas, _toCanvas(cp.imagePx, size), AppTheme.accentEmerald);
    }
    for (final t in activeTaps) {
      _drawPrecisionCrosshair(canvas, _toCanvas(t, size), AppTheme.accentCoral);
    }
  }

  @override
  bool shouldRepaint(covariant _BlueprintOverlayPainter oldDelegate) => true;
}
