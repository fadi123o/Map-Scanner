import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';
import '../vision/blueprint_processor.dart';

class BlueprintImportService {
  final BlueprintProcessor _processor = BlueprintProcessor();

  /// سقف الدقة الأقصى لصفحة الـ PDF (10000 بكسل لأطول ضلع) لاستيراد المخططات الهندسية بدقة عالية
  static const double maxPdfDimensionPx = 10000.0;

  Future<String?> pickBlueprintFilePath() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'webp', 'bmp', 'tif', 'tiff', 'pdf'],
      withData: false,
    );
    if (result == null || result.files.isEmpty) return null;
    return result.files.single.path;
  }

  Future<int> getPdfPageCount(String pdfPath) async {
    final doc = await PdfDocument.openFile(pdfPath);
    try {
      return doc.pagesCount;
    } finally {
      await doc.close();
    }
  }

  Future<ProcessedBlueprint> processPickedFile(
    String path, {
    int pdfPageNumber = 1,
    double pdfRenderScale = 4.5,
    CameraCalibrationData? calibration,
  }) async {
    final lower = path.toLowerCase();
    if (lower.endsWith('.pdf')) {
      return _importPdfPage(
        pdfPath: path,
        pageNumber: pdfPageNumber,
        renderScale: pdfRenderScale,
      );
    } else {
      // الصور تُقرأ عبر OpenCV بدقتها الأصلية الكاملة دون أي تصغير
      return _processor.processBlueprintImage(
        imagePath: path,
        calibration: calibration,
      );
    }
  }

  Future<ProcessedBlueprint?> pickAndProcessFromDevice({
    int pdfPageNumber = 1,
    double pdfRenderScale = 4.5,
    CameraCalibrationData? calibration,
  }) async {
    final path = await pickBlueprintFilePath();
    if (path == null) return null;
    return processPickedFile(
      path,
      pdfPageNumber: pdfPageNumber,
      pdfRenderScale: pdfRenderScale,
      calibration: calibration,
    );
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
        final maxSide = math.max(page.width, page.height);
        final targetScale = maxSide > 0
            ? math.min(renderScale, maxPdfDimensionPx / maxSide)
            : renderScale;

        // تجربة الدقة الكاملة المطلوبة أولاً مع تراجع تدريجي تلقائي إذا ضاقت ذاكرة الجهاز
        final candidateScales = <double>[
          targetScale,
          if (targetScale > 3.0) targetScale * 0.75,
          if (targetScale > 2.2) targetScale * 0.5,
          1.5,
        ];

        PdfPageImage? pageImage;
        Object? lastError;
        for (final s in candidateScales) {
          try {
            pageImage = await page.render(
              width: page.width * s,
              height: page.height * s,
              format: PdfPageImageFormat.png,
              backgroundColor: '#FFFFFF',
            );
            if (pageImage != null) break;
          } catch (e) {
            lastError = e;
          }
        }

        if (pageImage == null) {
          throw Exception('فشل تحويل صفحة الـ PDF إلى صورة: $lastError');
        }

        final tempDir = await getTemporaryDirectory();
        final tempPng = File('${tempDir.path}/imported_pdf_page_$safePage.png');
        await tempPng.writeAsBytes(pageImage.bytes);

        final bp = await _processor.processBlueprintImage(
          imagePath: tempPng.path,
          calibration: null,
        );
        return bp.copyWith(
          pdfWidthMm: page.width * 25.4 / 72.0,
          pdfHeightMm: page.height * 25.4 / 72.0,
        );
      } finally {
        await page.close();
      }
    } finally {
      await doc.close();
    }
  }
}
