import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart' show rootBundle;
import 'package:opencv_dart/opencv_dart.dart' as cv;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';
import '../geometry/coordinate_mapper.dart';
import '../geometry/scale_and_perspective.dart';
import '../vision/blueprint_processor.dart';

class ExportWatermarkService {
  static Future<pw.Font?> _tryLoadArabicFont() async {
    try {
      final data = await rootBundle.load('assets/fonts/ArabicFont.ttf');
      return pw.Font.ttf(data);
    } catch (_) {
      return null;
    }
  }

  /// مشاركة أي ملف مُصدَّر (DXF / CSV / PDF / PNG) عبر قائمة المشاركة في الهاتف
  static Future<void> shareExportedFile(File file, {String? subject}) async {
    await Share.shareXFiles(
      [XFile(file.path)],
      subject: subject ?? 'Scanner Map Export',
    );
  }

  static cv.Point _toCvPt(Point2D pt, int cols, int rows) {
    return cv.Point(
      pt.x.round().clamp(0, cols > 0 ? cols - 1 : 0),
      pt.y.round().clamp(0, rows > 0 ? rows - 1 : 0),
    );
  }

  static void _drawVectorOverlays(
    cv.Mat mat, {
    required List<ReferenceMeasurement> references,
    required List<(Point2D, Point2D, double)> measuredSegments,
    required List<ControlPointPair> controlPoints,
    DetectedVectorGraph? detectedGraph,
  }) {
    final rows = mat.rows;
    final cols = mat.cols;
    if (rows <= 0 || cols <= 0) return;

    final lineThick = (cols / 750.0).round().clamp(2, 5);
    final nodeRadius = (cols / 320.0).round().clamp(3, 8);
    final labelScale = (cols / 1600.0).clamp(0.45, 1.3);
    final labelThick = (lineThick * 0.7).round().clamp(1, 3);

    // 1. العقد والخطوط المكتشفة تلقائياً (أخضر زمردي BGR)
    if (detectedGraph != null) {
      final emerald = cv.Scalar(130, 220, 40, 255);
      if (detectedGraph.polylines.isNotEmpty) {
        for (final poly in detectedGraph.polylines) {
          for (int i = 0; i + 1 < poly.length; i++) {
            cv.line(
              mat,
              _toCvPt(poly[i], cols, rows),
              _toCvPt(poly[i + 1], cols, rows),
              emerald,
              thickness: lineThick,
            );
          }
        }
      } else {
        for (final seg in detectedGraph.segments) {
          if (seg.$1 < detectedGraph.nodes.length && seg.$2 < detectedGraph.nodes.length) {
            cv.line(
              mat,
              _toCvPt(detectedGraph.nodes[seg.$1], cols, rows),
              _toCvPt(detectedGraph.nodes[seg.$2], cols, rows),
              emerald,
              thickness: lineThick,
            );
          }
        }
      }
      for (final node in detectedGraph.nodes) {
        cv.circle(mat, _toCvPt(node, cols, rows), nodeRadius, emerald, thickness: -1);
      }
    }

    // 2. الخطوط المرجعية (كهرماني BGR)
    final amber = cv.Scalar(0, 185, 255, 255);
    for (final r in references) {
      final p1 = _toCvPt(r.p1Px, cols, rows);
      final p2 = _toCvPt(r.p2Px, cols, rows);
      cv.line(mat, p1, p2, amber, thickness: lineThick);
      cv.circle(mat, p1, nodeRadius, amber, thickness: -1);
      cv.circle(mat, p2, nodeRadius, amber, thickness: -1);
      final mid = cv.Point(((p1.x + p2.x) ~/ 2), ((p1.y + p2.y) ~/ 2) - 6);
      cv.putText(
        mat,
        'REF ${r.realLengthMeters.toStringAsFixed(2)}m',
        mid,
        cv.FONT_HERSHEY_SIMPLEX,
        labelScale,
        amber,
        thickness: labelThick,
      );
    }

    // 3. المسافات المقاسة (سماوي BGR)
    final cyan = cv.Scalar(255, 225, 0, 255);
    for (final m in measuredSegments) {
      final p1 = _toCvPt(m.$1, cols, rows);
      final p2 = _toCvPt(m.$2, cols, rows);
      cv.line(mat, p1, p2, cyan, thickness: lineThick);
      cv.circle(mat, p1, nodeRadius, cyan, thickness: -1);
      cv.circle(mat, p2, nodeRadius, cyan, thickness: -1);
      final mid = cv.Point(((p1.x + p2.x) ~/ 2), ((p1.y + p2.y) ~/ 2) - 6);
      cv.putText(
        mat,
        '${m.$3.toStringAsFixed(2)}m',
        mid,
        cv.FONT_HERSHEY_SIMPLEX,
        labelScale,
        cyan,
        thickness: labelThick,
      );
    }

    // 4. نقاط التحكم الجيوديسية (أرجواني BGR)
    final magenta = cv.Scalar(240, 70, 240, 255);
    for (int i = 0; i < controlPoints.length; i++) {
      final cp = _toCvPt(controlPoints[i].imagePx, cols, rows);
      cv.circle(mat, cp, nodeRadius + 2, magenta, thickness: 2);
      cv.putText(
        mat,
        'CP${i + 1}',
        cv.Point(cp.x + nodeRadius + 4, cp.y),
        cv.FONT_HERSHEY_SIMPLEX,
        labelScale,
        magenta,
        thickness: labelThick,
      );
    }
  }

  Future<({File pngFile, File pdfFile})> exportWithWatermark({
    required Uint8List baseImagePng,
    required String watermarkText,
    String? metadataFooter,
    String filePrefix = 'scanner_map_export',
    List<double>? measuredDistancesMeters,
    CoordinateTransformResult? transform,
    List<ReferenceMeasurement> references = const [],
    List<(Point2D, Point2D, double)> measuredSegments = const [],
    List<ControlPointPair> controlPoints = const [],
    DetectedVectorGraph? detectedGraph,
  }) async {
    final mat = cv.imdecode(baseImagePng, cv.IMREAD_COLOR);

    // رسم القياسات والعقد والخطوط المرجعية على الصورة قبل دمج العلامة المائية
    _drawVectorOverlays(
      mat,
      references: references,
      measuredSegments: measuredSegments,
      controlPoints: controlPoints,
      detectedGraph: detectedGraph,
    );

    final overlay = mat.clone();

    final rows = mat.rows;
    final cols = mat.cols;
    final fontScale = (cols / 900.0).clamp(0.8, 3.0);
    final thickness = (fontScale * 2).round().clamp(1, 5);

    for (int r = (rows * 0.25).round(); r < rows; r += (rows * 0.35).round()) {
      for (int c = (cols * 0.1).round(); c < cols; c += (cols * 0.45).round()) {
        cv.putText(
          overlay,
          watermarkText,
          cv.Point(c, r),
          cv.FONT_HERSHEY_SIMPLEX,
          fontScale,
          cv.Scalar(180, 180, 180, 255),
          thickness: thickness,
        );
      }
    }

    final watermarked = cv.addWeighted(overlay, 0.25, mat, 0.75, 0.0);

    final footerText = metadataFooter ??
        'Scanner Map | $watermarkText | ${DateTime.now().toIso8601String().substring(0, 16)}';
    cv.rectangle(
      watermarked,
      cv.Rect(0, rows - 44, cols, 44),
      cv.Scalar(20, 20, 20, 255),
      thickness: -1,
    );
    cv.putText(
      watermarked,
      footerText,
      cv.Point(16, rows - 14),
      cv.FONT_HERSHEY_SIMPLEX,
      0.65,
      cv.Scalar(255, 255, 255, 255),
      thickness: 2,
    );

    final (_, outPngBytes) = cv.imencode('.png', watermarked);

    mat.dispose();
    overlay.dispose();
    watermarked.dispose();

    final dir = await getApplicationDocumentsDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final pngFile = File('${dir.path}/${filePrefix}_$stamp.png');
    await pngFile.writeAsBytes(outPngBytes);

    final arabicFont = await _tryLoadArabicFont();
    final theme = arabicFont != null ? pw.ThemeData.withFont(base: arabicFont) : null;

    final pdf = pw.Document(theme: theme);
    final pdfImg = pw.MemoryImage(outPngBytes);
    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4.landscape,
        build: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              'Scanner Map Technical Report | $watermarkText',
              style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
            ),
            if (transform != null)
              pw.Text(
                'Model: ${transform.modelType.name} | RMS Error: ${transform.rmsErrorCm.toStringAsFixed(2)} cm',
                style: const pw.TextStyle(fontSize: 10),
              ),
            pw.SizedBox(height: 8),
            pw.Expanded(child: pw.Center(child: pw.Image(pdfImg, fit: pw.BoxFit.contain))),
            if (measuredDistancesMeters != null && measuredDistancesMeters.isNotEmpty)
              pw.Text(
                'Measured Distances (m): ${measuredDistancesMeters.map((d) => d.toStringAsFixed(3)).join(', ')}',
                style: const pw.TextStyle(fontSize: 9),
              ),
          ],
        ),
      ),
    );

    final pdfFile = File('${dir.path}/${filePrefix}_$stamp.pdf');
    await pdfFile.writeAsBytes(await pdf.save());

    return (pngFile: pngFile, pdfFile: pdfFile);
  }

  Future<File> exportCsv({
    required List<(Point2D, Point2D, double)> measuredSegments,
    required List<ControlPointPair> controlPoints,
    CoordinateTransformResult? transform,
    List<String> extraRows = const [],
    String filePrefix = 'scanner_map_data',
  }) async {
    final buf = StringBuffer();
    buf.writeln('Type,Index,X_or_StartX,Y_or_StartY,EndX,EndY,Value_Meters,Residual_cm');

    for (int i = 0; i < measuredSegments.length; i++) {
      final s = measuredSegments[i];
      buf.writeln(
        'DISTANCE,${i + 1},${s.$1.x.toStringAsFixed(2)},${s.$1.y.toStringAsFixed(2)},'
        '${s.$2.x.toStringAsFixed(2)},${s.$2.y.toStringAsFixed(2)},${s.$3.toStringAsFixed(4)},',
      );
    }

    for (int i = 0; i < controlPoints.length; i++) {
      final cp = controlPoints[i];
      final resCm = (transform != null && i < transform.pointResidualsCm.length)
          ? transform.pointResidualsCm[i].toStringAsFixed(2)
          : '';
      buf.writeln(
        'CONTROL_POINT,${i + 1},${cp.worldMeters.x.toStringAsFixed(4)},${cp.worldMeters.y.toStringAsFixed(4)},'
        '${cp.imagePx.x.toStringAsFixed(2)},${cp.imagePx.y.toStringAsFixed(2)},,$resCm',
      );
    }

    for (final row in extraRows) {
      buf.writeln(row);
    }

    final dir = await getApplicationDocumentsDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final file = File('${dir.path}/${filePrefix}_$stamp.csv');
    await file.writeAsString(buf.toString());
    return file;
  }
}
