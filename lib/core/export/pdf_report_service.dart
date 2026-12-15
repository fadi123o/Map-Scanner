import 'dart:io';
import 'dart:typed_data';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';
import '../models/annotations.dart';
import '../geometry/coordinate_mapper.dart';
import '../geometry/scale_and_perspective.dart';

class PdfReportService {
  static Future<String> generateAndShareSurveyReport({
    required Uint8List blueprintPng,
    required double? metersPerPixel,
    required CoordinateTransformResult? transform,
    required List<ControlPointPair> controlPoints,
    required List<ReferenceMeasurement> references,
    required List<(Point2D, Point2D, double)> measuredSegments,
    required List<AreaShape> areas,
    required double Function(List<Point2D>) areaM2,
    required double Function(List<Point2D>) perimeterM,
  }) async {
    final doc = pw.Document();
    final img = pw.MemoryImage(blueprintPng);
    final now = DateTime.now().toIso8601String().split('.').first.replaceAll('T', ' ');

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        build: (ctx) => [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                'Scanner Map - Engineering Survey Report',
                style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold),
              ),
              pw.Text(now, style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
            ],
          ),
          pw.SizedBox(height: 10),
          pw.Container(
            padding: const pw.EdgeInsets.all(8),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.grey400),
              borderRadius: pw.BorderRadius.circular(4),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
              children: [
                pw.Text('Scale: ${metersPerPixel != null ? "${metersPerPixel.toStringAsFixed(6)} m/px" : "N/A"}',
                    style: const pw.TextStyle(fontSize: 10)),
                                              
                pw.Text('Transform: ${transform != null ? (transform.modelType == TransformModelType.homographyRansac ? "Homography" : "Helmert 2D") : "Scale Only"}',
    style: const pw.TextStyle(fontSize: 10)),
                pw.Text('RMSE: ${transform != null ? "${transform.rmsErrorCm.toStringAsFixed(2)} cm" : "N/A"}',
                    style: const pw.TextStyle(fontSize: 10)),
              ],
            ),
          ),
          pw.SizedBox(height: 12),
          pw.Center(
            child: pw.Container(
              height: 240,
              decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey300)),
              child: pw.Image(img, fit: pw.BoxFit.contain),
            ),
          ),
          pw.SizedBox(height: 14),
          if (controlPoints.isNotEmpty) ...[
            pw.Text('Control Points (${controlPoints.length})',
                style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 4),
            pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
              cellStyle: const pw.TextStyle(fontSize: 9),
              headers: ['#', 'Image X (px)', 'Image Y (px)', 'World E (m)', 'World N (m)', 'Residual (cm)'],
              data: List.generate(controlPoints.length, (i) {
                final cp = controlPoints[i];
                final errCm = transform != null
                    ? (transform.mapPixelToWorld(cp.imagePx).distanceTo(cp.worldMeters) * 100.0)
                        .toStringAsFixed(2)
                    : '-';
                return [
                  'CP${i + 1}',
                  cp.imagePx.x.toStringAsFixed(1),
                  cp.imagePx.y.toStringAsFixed(1),
                  cp.worldMeters.x.toStringAsFixed(3),
                  cp.worldMeters.y.toStringAsFixed(3),
                  errCm,
                ];
              }),
            ),
            pw.SizedBox(height: 12),
          ],
          if (references.isNotEmpty || measuredSegments.isNotEmpty) ...[
            pw.Text('Distances (${references.length + measuredSegments.length})',
                style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 4),
            pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
              cellStyle: const pw.TextStyle(fontSize: 9),
              headers: ['Type', 'Length (m)', 'Pixel Span'],
              data: [
                ...references.map((r) => [
                      'Reference',
                      r.realLengthMeters.toStringAsFixed(3),
                      r.pixelLength.toStringAsFixed(1),
                    ]),
                ...measuredSegments.map((m) => [
                      'Measured',
                      m.$3.toStringAsFixed(3),
                      m.$1.distanceTo(m.$2).toStringAsFixed(1),
                    ]),
              ],
            ),
            pw.SizedBox(height: 12),
          ],
          if (areas.isNotEmpty) ...[
            pw.Text('Areas (${areas.length})',
                style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 4),
            pw.TableHelper.fromTextArray(
              headerStyle: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
              cellStyle: const pw.TextStyle(fontSize: 9),
              headers: ['Polygon', 'Vertices', 'Area (m2)', 'Perimeter (m)'],
              data: List.generate(areas.length, (i) {
                final a = areas[i];
                return [
                  'Area ${i + 1}',
                  '${a.points.length}',
                  areaM2(a.points).toStringAsFixed(2),
                  perimeterM(a.points).toStringAsFixed(2),
                ];
              }),
            ),
          ],
        ],
      ),
    );

    final dir = await getTemporaryDirectory();
    final path = '${dir.path}/scanner_map_report_${DateTime.now().millisecondsSinceEpoch}.pdf';
    final file = File(path);
    await file.writeAsBytes(await doc.save());

    await Share.shareXFiles([XFile(path)], text: 'Scanner Map Survey Report (PDF)');
    return path;
  }
}
