import 'dart:io';
import 'dart:typed_data';
import 'package:opencv_dart/opencv_dart.dart' as cv;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// خدمة التصدير وإضافة العلامة المائية (Watermark) محلياً على الجهاز
class ExportWatermarkService {
  /// إضافة علامة مائية قطرية شبه شفافة + ختم بيانات فني أسفل الصورة
  /// باستخدام OpenCV محلياً، ثم حفظها كـ PNG أو PDF.
  Future<({File pngFile, File pdfFile})> exportWithWatermark({
    required Uint8List baseImagePng,
    required String watermarkText,
    String? metadataFooter,
    String filePrefix = 'planmeter_export',
  }) async {
    final mat = cv.imdecode(baseImagePng, cv.IMREAD_COLOR);
    final overlay = mat.clone();

    final rows = mat.rows;
    final cols = mat.cols;
    final fontScale = (cols / 900.0).clamp(0.8, 3.0);
    final thickness = (fontScale * 2).round().clamp(1, 5);

    // 1. تكرار العلامة المائية بشكل شبكي مائل/موزع على اللوحة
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

    // دمج العلامة المائية بشفافية 25% حتى لا تحجب تفاصيل المخطط
    final watermarked = cv.addWeighted(overlay, 0.25, mat, 0.75, 0.0);

    // 2. شريط ختم سفلي بالمقياس والدقة والتاريخ
    final footerText = metadataFooter ??
        'PlanMeter Offline | $watermarkText | ${DateTime.now().toIso8601String().substring(0, 16)}';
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

    // 3. تصدير نسخة PDF مضمنة بالعلامة المائية نفسها
    final pdf = pw.Document();
    final pdfImg = pw.MemoryImage(outPngBytes);
    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4.landscape,
        build: (context) => pw.Center(
          child: pw.Image(pdfImg, fit: pw.BoxFit.contain),
        ),
      ),
    );

    final pdfFile = File('${dir.path}/${filePrefix}_$stamp.pdf');
    await pdfFile.writeAsBytes(await pdf.save());

    return (pngFile: pngFile, pdfFile: pdfFile);
  }
}
