import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';
import '../vision/blueprint_processor.dart';

/// خدمة استيراد المخططات محلياً من ذاكرة الهاتف (صور أو ملفات PDF)
/// تعمل 100% أوف لاين دون رفع أي ملفات لخوادم خارجية.
class BlueprintImportService {
  final BlueprintProcessor _processor = BlueprintProcessor();

  /// فتح منتقي الملفات لاختيار صورة (JPG/PNG) أو ملف PDF
  /// وتحويله إلى [ProcessedBlueprint] جاهز للقياس وتصحيح الميلان.
  Future<ProcessedBlueprint?> pickAndProcessFromDevice({
    int pdfPageNumber = 1,
    double pdfRenderScale = 3.0, // دقة عالية (حوالي 216-300 DPI) للحفاظ على تفاصيل 1:2000 - 1:5000
    CameraCalibrationData? calibration,
  }) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'pdf'],
      withData: false,
    );

    if (result == null || result.files.isEmpty) return null;
    final path = result.files.single.path;
    if (path == null) return null;

    final lower = path.toLowerCase();
    if (lower.endsWith('.pdf')) {
      return _importPdfPage(
        pdfPath: path,
        pageNumber: pdfPageNumber,
        renderScale: pdfRenderScale,
      );
    } else {
      return _processor.processBlueprintImage(
        imagePath: path,
        calibration: calibration,
      );
    }
  }

  Future<ProcessedBlueprint> _importPdfPage({
    required String pdfPath,
    required int pageNumber,
    required double renderScale,
  }) async {
    final doc = await PdfDocument.openFile(pdfPath);
    try {
      final safePage = pageNumber.clamp(1, doc.pagesCount);
      final page = await doc.getPage(safePage);
      try {
        final pageImage = await page.render(
          width: page.width * renderScale,
          height: page.height * renderScale,
          format: PdfPageImageFormat.png,
          backgroundColor: '#FFFFFF',
        );
        if (pageImage == null) {
          throw Exception('فشل تحويل صفحة الـ PDF إلى صورة.');
        }

        final tempDir = await getTemporaryDirectory();
        final tempPng = File('${tempDir.path}/imported_pdf_page_$safePage.png');
        await tempPng.writeAsBytes(pageImage.bytes);

        return await _processor.processBlueprintImage(
          imagePath: tempPng.path,
          calibration: null, // ملفات PDF الرقمية لا تحتوي على تشوه عدسة
        );
      } finally {
        await page.close();
      }
    } finally {
      await doc.close();
    }
  }
}
