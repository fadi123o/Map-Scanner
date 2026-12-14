import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';
import '../vision/blueprint_processor.dart';

class BlueprintImportService {
  final BlueprintProcessor _processor = BlueprintProcessor();

  /// سقف الدقة الأقصى لصفحة الـ PDF لمنع استهلاك الذاكرة على الأجهزة المحمولة
  static const double maxPdfDimensionPx = 4096.0;

  Future<String?> pickBlueprintFilePath() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'pdf'],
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
    double pdfRenderScale = 3.0,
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
      return _processor.processBlueprintImage(
        imagePath: path,
        calibration: calibration,
      );
    }
  }

  Future<ProcessedBlueprint?> pickAndProcessFromDevice({
    int pdfPageNumber = 1,
    double pdfRenderScale = 3.0,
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
        final cappedScale = maxSide > 0
            ? math.min(renderScale, maxPdfDimensionPx / maxSide)
            : renderScale;

        final pageImage = await page.render(
          width: page.width * cappedScale,
          height: page.height * cappedScale,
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
          calibration: null,
        );
      } finally {
        await page.close();
      }
    } finally {
      await doc.close();
    }
  }
}
