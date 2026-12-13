import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/export/export_watermark_service.dart';
import '../../core/geometry/coordinate_mapper.dart';
import '../../core/geometry/scale_and_perspective.dart';
import '../../core/geometry/tilt_rectifier.dart';
import '../../core/theme/app_theme.dart';
import '../../core/vision/blueprint_processor.dart';

enum WorkspaceMode { setReferenceScale, addControlPoint, measureDistance, extractCoord }

class MeasurementWorkspaceScreen extends StatefulWidget {
  final ProcessedBlueprint blueprint;
  final double initialScaleDenom;

  const MeasurementWorkspaceScreen({
    super.key,
    required this.blueprint,
    this.initialScaleDenom = 2000,
  });

  @override
  State<MeasurementWorkspaceScreen> createState() => _MeasurementWorkspaceScreenState();
}

class _MeasurementWorkspaceScreenState extends State<MeasurementWorkspaceScreen> {
  final _processor = BlueprintProcessor();
  final _exporter = ExportWatermarkService();

  late ProcessedBlueprint _activeBlueprint;
  bool _showSkeleton = true;
  WorkspaceMode _mode = WorkspaceMode.setReferenceScale;

  final List<Point2D> _activeTaps = [];
  final List<ReferenceMeasurement> _references = [];
  final List<(Point2D, Point2D, String)> _measuredSegments = [];
  final List<ControlPointPair> _controlPoints = [];

  double? _metersPerPixel;
  CoordinateTransformResult? _transform;
  String _statusBanner = 'حدد نقطتين لإدخال قياس مرجعي (أضف 3+ قياسات لتصحيح ميلان الورقة).';

  @override
  void initState() {
    super.initState();
    _activeBlueprint = widget.blueprint;
  }

  /// تحويل إحداثيات اللمس على الشاشة إلى إحداثيات البكسل الحقيقية داخل الصورة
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

  void _handleTap(TapDownDetails details, Size containerSize) {
    final rawImgPt = _widgetOffsetToImagePixel(details.localPosition, containerSize);
    if (rawImgPt == null) return;

    final snapped = _processor.snapToSubPixelCenterline(
      skeletonPngBytes: _activeBlueprint.skeletonPng,
      enhancedGrayPngBytes: _activeBlueprint.enhancedGrayPng,
      tapX: rawImgPt.x,
      tapY: rawImgPt.y,
    );
    final pt = Point2D(snapped.x, snapped.y);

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
        final label = '${dist.toStringAsFixed(2)} م';
        setState(() {
          _measuredSegments.add((_activeTaps[0], _activeTaps[1], label));
          _statusBanner = 'المسافة المقاسة: ${dist.toStringAsFixed(3)} م (${(dist * 100).toStringAsFixed(1)} سم)';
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
      setState(() {
        _references.add(ReferenceMeasurement(p1Px: p1, p2Px: p2, realLengthMeters: meters));
        final res = ScaleCalculator.computeFromReferences(_references);
        _metersPerPixel = res.metersPerPixel;

        final feasibility = ScaleCalculator.evaluateAccuracyFeasibility(
          metersPerPixel: res.metersPerPixel,
          imageWidthPx: _activeBlueprint.width,
          blueprintScaleDenominator: widget.initialScaleDenom,
        );

        _statusBanner = _references.length >= 3
            ? 'أُضيفت ${_references.length} قياسات | الدقة المتوقعة: ${feasibility.subPixelResolutionCm.toStringAsFixed(1)} سم | اضغط "ضبط الميلان".'
            : 'أُضيف ${_references.length} قياس | الدقة النظرية: ${feasibility.subPixelResolutionCm.toStringAsFixed(1)} سم/0.15px';
        _activeTaps.clear();
      });
    } else {
      setState(() => _activeTaps.clear());
    }
  }

  void _rectifyPaperTilt() {
    if (_references.length < 3) return;

    final rect = TiltRectifier.solveFromLineMeasurements(
      measurements: _references,
      imageWidth: _activeBlueprint.width,
      imageHeight: _activeBlueprint.height,
    );

    final updatedBlueprint = _processor.applyHomographyAndReskeletonize(
      undistortedPng: _activeBlueprint.undistortedPng,
      homography3x3: rect.homography3x3,
      outputWidth: _activeBlueprint.width,
      outputHeight: _activeBlueprint.height,
    );

    setState(() {
      _activeBlueprint = updatedBlueprint;
      _metersPerPixel = rect.metersPerPixel;
      _mode = WorkspaceMode.measureDistance;
      _statusBanner =
          'تم تصحيح الميلان (${rect.pitchCorrectionDeg.toStringAsFixed(1)}°, ${rect.rollCorrectionDeg.toStringAsFixed(1)}°) | '
          'الخطأ: ${rect.rmsErrorBeforeCm.toStringAsFixed(1)} ← ${rect.rmsErrorAfterCm.toStringAsFixed(1)} سم';
    });
  }

  Future<void> _exportWithWatermark() async {
    final wmCtrl = TextEditingController(text: 'PlanMeter Offline - Verified');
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
      metadataFooter: 'PlanMeter Offline | $scaleInfo | $wmText',
    );

    if (!mounted) return;
    setState(() {
      _statusBanner = 'تم التصدير بعلامة مائية: ${out.pngFile.path} و PDF';
    });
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
      setState(() {
        _controlPoints.add(ControlPointPair(
          imagePx: px,
          worldMeters: Point2D(result.$1, result.$2),
        ));
        if (_controlPoints.length >= 2) {
          _transform = CoordinateMapper.fitTransform(_controlPoints);
          _statusBanner =
              'تم ربط ${_controlPoints.length} نقاط | خطأ RMS: ${_transform!.rmsErrorCm.toStringAsFixed(2)} سم';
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
        title: const Text('مساحة القياس CAD', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        actions: [
          if (_references.length >= 3)
            TextButton.icon(
              onPressed: _rectifyPaperTilt,
              icon: const Icon(Icons.transform_rounded, color: AppTheme.accentAmber, size: 18),
              label: const Text('ضبط الميلان', style: TextStyle(color: AppTheme.accentAmber)),
            ),
          IconButton(
            tooltip: 'تصدير مع علامة مائية',
            icon: const Icon(Icons.branding_watermark_rounded, color: AppTheme.accentCyan),
            onPressed: _exportWithWatermark,
          ),
          IconButton(
            tooltip: 'تبديل طبقة الخطوط المنحّفة',
            icon: Icon(_showSkeleton ? Icons.layers : Icons.layers_outlined),
            onPressed: () => setState(() => _showSkeleton = !_showSkeleton),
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
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final containerSize = constraints.biggest;
                return InteractiveViewer(
                  maxScale: 12.0,
                  child: GestureDetector(
                    onTapDown: (d) => _handleTap(d, containerSize),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.memory(
                          _showSkeleton ? _activeBlueprint.skeletonPng : _activeBlueprint.undistortedPng,
                          fit: BoxFit.contain,
                        ),
                        CustomPaint(
                          painter: _BlueprintOverlayPainter(
                            imageSize: Size(_activeBlueprint.width.toDouble(), _activeBlueprint.height.toDouble()),
                            activeTaps: _activeTaps,
                            references: _references,
                            measuredSegments: _measuredSegments,
                            controlPoints: _controlPoints,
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
  final List<Point2D> activeTaps;
  final List<ReferenceMeasurement> references;
  final List<(Point2D, Point2D, String)> measuredSegments;
  final List<ControlPointPair> controlPoints;

  const _BlueprintOverlayPainter({
    required this.imageSize,
    required this.activeTaps,
    required this.references,
    required this.measuredSegments,
    required this.controlPoints,
  });

  Offset _toCanvas(Point2D pt, Size canvasSize) {
    final scale = math.min(canvasSize.width / imageSize.width, canvasSize.height / imageSize.height);
    final dx = (canvasSize.width - imageSize.width * scale) / 2.0;
    final dy = (canvasSize.height - imageSize.height * scale) / 2.0;
    return Offset(pt.x * scale + dx, pt.y * scale + dy);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (imageSize.width <= 0 || imageSize.height <= 0) return;

    final refPaint = Paint()..color = AppTheme.accentAmber..strokeWidth = 2.2;
    final measPaint = Paint()..color = AppTheme.accentCyan..strokeWidth = 2.5;
    final ctrlPaint = Paint()..color = AppTheme.accentEmerald..style = PaintingStyle.fill;
    final tapPaint = Paint()..color = AppTheme.accentCoral..style = PaintingStyle.fill;

    for (final r in references) {
      final a = _toCanvas(r.p1Px, size);
      final b = _toCanvas(r.p2Px, size);
      canvas.drawLine(a, b, refPaint);
      canvas.drawCircle(a, 4, refPaint);
      canvas.drawCircle(b, 4, refPaint);
    }

    for (final seg in measuredSegments) {
      final a = _toCanvas(seg.$1, size);
      final b = _toCanvas(seg.$2, size);
      canvas.drawLine(a, b, measPaint);
      canvas.drawCircle(a, 4.5, measPaint);
      canvas.drawCircle(b, 4.5, measPaint);
    }

    for (final cp in controlPoints) {
      canvas.drawCircle(_toCanvas(cp.imagePx, size), 5.5, ctrlPaint);
    }

    for (final t in activeTaps) {
      canvas.drawCircle(_toCanvas(t, size), 6, tapPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _BlueprintOverlayPainter oldDelegate) => true;
}
