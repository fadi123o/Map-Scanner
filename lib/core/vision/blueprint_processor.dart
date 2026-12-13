import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:opencv_dart/opencv_dart.dart' as cv;

class CameraCalibrationData {
  final List<double> cameraMatrix3x3;
  final List<double> distCoeffs;

  const CameraCalibrationData({
    required this.cameraMatrix3x3,
    required this.distCoeffs,
  });

  factory CameraCalibrationData.fromJson(String jsonStr) {
    final map = jsonDecode(jsonStr) as Map<String, dynamic>;
    return CameraCalibrationData(
      cameraMatrix3x3: (map['camera_matrix'] as List).map((e) => (e as num).toDouble()).toList(),
      distCoeffs: (map['dist_coeffs'] as List).map((e) => (e as num).toDouble()).toList(),
    );
  }

  String toJson() => jsonEncode({
        'camera_matrix': cameraMatrix3x3,
        'dist_coeffs': distCoeffs,
      });
}

class ProcessedBlueprint {
  final Uint8List undistortedPng;
  final Uint8List enhancedGrayPng;
  final Uint8List skeletonPng;
  final int width;
  final int height;

  const ProcessedBlueprint({
    required this.undistortedPng,
    required this.enhancedGrayPng,
    required this.skeletonPng,
    required this.width,
    required this.height,
  });
}

class BlueprintProcessor {
  Future<ProcessedBlueprint> processBlueprintImage({
    required String imagePath,
    CameraCalibrationData? calibration,
    int adaptiveBlockSize = 31,
    double adaptiveC = 10.0,
  }) async {
    final src = cv.imread(imagePath, flags: cv.IMREAD_COLOR);
    if (src.isEmpty) {
      throw Exception('تعذر قراءة الصورة من المسار: $imagePath');
    }

    cv.Mat rectified = src;

    if (calibration != null) {
      final kMat = cv.Mat.fromList(3, 3, cv.MatType.CV_64FC1, calibration.cameraMatrix3x3);
      final dMat = cv.Mat.fromList(1, calibration.distCoeffs.length, cv.MatType.CV_64FC1, calibration.distCoeffs);
      rectified = cv.undistort(src, kMat, dMat);
      kMat.dispose();
      dMat.dispose();
    }

    final result = _extractSkeletonFromMat(
      rectified,
      adaptiveBlockSize: adaptiveBlockSize,
      adaptiveC: adaptiveC,
    );

    src.dispose();
    if (calibration != null) rectified.dispose();

    return result;
  }

  ProcessedBlueprint applyHomographyAndReskeletonize({
    required Uint8List undistortedPng,
    required List<double> homography3x3,
    required int outputWidth,
    required int outputHeight,
    int adaptiveBlockSize = 31,
    double adaptiveC = 10.0,
  }) {
    final mat = cv.imdecode(undistortedPng, cv.IMREAD_COLOR);
    final hMat = cv.Mat.fromList(3, 3, cv.MatType.CV_64FC1, homography3x3);

    final warped = cv.warpPerspective(
      mat,
      hMat,
      (outputWidth, outputHeight),
      flags: cv.INTER_CUBIC,
    );

    final result = _extractSkeletonFromMat(
      warped,
      adaptiveBlockSize: adaptiveBlockSize,
      adaptiveC: adaptiveC,
    );

    mat.dispose();
    hMat.dispose();
    warped.dispose();

    return result;
  }

  ProcessedBlueprint _extractSkeletonFromMat(
    cv.Mat colorMat, {
    int adaptiveBlockSize = 31,
    double adaptiveC = 10.0,
  }) {
    final gray = cv.cvtColor(colorMat, cv.COLOR_BGR2GRAY);
    final clahe = cv.createCLAHE(clipLimit: 2.0, tileGridSize: (8, 8));
    final enhanced = clahe.apply(gray);
    final blurred = cv.gaussianBlur(enhanced, (3, 3), 0);

    final binary = cv.adaptiveThreshold(
      blurred,
      255,
      cv.ADAPTIVE_THRESH_GAUSSIAN_C,
      cv.THRESH_BINARY_INV,
      adaptiveBlockSize,
      adaptiveC,
    );

    final kernel = cv.getStructuringElement(cv.MORPH_RECT, (2, 2));
    final cleaned = cv.morphologyEx(binary, cv.MORPH_OPEN, kernel);

    final skeleton = cv.ximgproc.thinning(
      cleaned,
      thinningType: cv.ximgproc.THINNING_ZHANGSUEN,
    );

    final (_, undistortedBytes) = cv.imencode('.png', colorMat);
    final (_, enhancedGrayBytes) = cv.imencode('.png', enhanced);
    final (_, skeletonBytes) = cv.imencode('.png', skeleton);

    final width = colorMat.cols;
    final height = colorMat.rows;

    gray.dispose();
    clahe.dispose();
    enhanced.dispose();
    blurred.dispose();
    binary.dispose();
    kernel.dispose();
    cleaned.dispose();
    skeleton.dispose();

    return ProcessedBlueprint(
      undistortedPng: undistortedBytes,
      enhancedGrayPng: enhancedGrayBytes,
      skeletonPng: skeletonBytes,
      width: width,
      height: height,
    );
  }

  /// الالتقاط المغناطيسي بدقة دون البكسل عبر القراءة المباشرة من مصفوفة البايتات CV_8UC1
  ({double x, double y, bool snapped}) snapToSubPixelCenterline({
    required Uint8List skeletonPngBytes,
    required Uint8List enhancedGrayPngBytes,
    required double tapX,
    required double tapY,
    int searchRadiusPx = 14,
  }) {
    final skelMat = cv.imdecode(skeletonPngBytes, cv.IMREAD_GRAYSCALE);
    final grayMat = cv.imdecode(enhancedGrayPngBytes, cv.IMREAD_GRAYSCALE);

    final cols = skelMat.cols;
    final rows = skelMat.rows;
    final skelData = skelMat.data;
    final grayData = grayMat.data;

    final cx = tapX.round().clamp(0, cols - 1);
    final cy = tapY.round().clamp(0, rows - 1);

    double bestDistSq = double.infinity;
    int bestX = cx;
    int bestY = cy;
    bool found = false;

    final minX = math.max(0, cx - searchRadiusPx);
    final maxX = math.min(cols - 1, cx + searchRadiusPx);
    final minY = math.max(0, cy - searchRadiusPx);
    final maxY = math.min(rows - 1, cy + searchRadiusPx);

    for (int y = minY; y <= maxY; y++) {
      final rowOffset = y * cols;
      for (int x = minX; x <= maxX; x++) {
        if (skelData[rowOffset + x] > 128) {
          final dx = x - tapX;
          final dy = y - tapY;
          final d2 = dx * dx + dy * dy;
          if (d2 < bestDistSq) {
            bestDistSq = d2;
            bestX = x;
            bestY = y;
            found = true;
          }
        }
      }
    }

    if (!found) {
      skelMat.dispose();
      grayMat.dispose();
      return (x: tapX, y: tapY, snapped: false);
    }

    double sumW = 0.0;
    double sumWX = 0.0;
    double sumWY = 0.0;

    final subMinX = math.max(0, bestX - 2);
    final subMaxX = math.min(cols - 1, bestX + 2);
    final subMinY = math.max(0, bestY - 2);
    final subMaxY = math.min(rows - 1, bestY + 2);

    for (int y = subMinY; y <= subMaxY; y++) {
      final rowOffset = y * cols;
      for (int x = subMinX; x <= subMaxX; x++) {
        final intensity = grayData[rowOffset + x];
        final ink = math.max(0, 255 - intensity).toDouble();
        final weight = ink * ink;
        sumW += weight;
        sumWX += weight * x;
        sumWY += weight * y;
      }
    }

    skelMat.dispose();
    grayMat.dispose();

    if (sumW < 1e-6) {
      return (x: bestX.toDouble(), y: bestY.toDouble(), snapped: true);
    }

    return (
      x: sumWX / sumW,
      y: sumWY / sumW,
      snapped: true,
    );
  }
}
