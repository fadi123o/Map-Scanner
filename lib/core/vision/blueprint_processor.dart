import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:opencv_dart/opencv_dart.dart' as cv;
import '../geometry/scale_and_perspective.dart';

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
  final Uint8List skeletonPng;
  final Uint8List rawGrayBytes;
  final Uint8List rawSkeletonBytes;

  final int width;
  final int height;
  final double capturePitchDeg;
  final double captureRollDeg;
  final double? pdfWidthMm;
  final double? pdfHeightMm;

  const ProcessedBlueprint({
    required this.undistortedPng,
    required this.skeletonPng,
    required this.rawGrayBytes,
    required this.rawSkeletonBytes,
    required this.width,
    required this.height,
    this.capturePitchDeg = 0.0,
    this.captureRollDeg = 0.0,
    this.pdfWidthMm,
    this.pdfHeightMm,
  });

  ProcessedBlueprint copyWith({
    double? pdfWidthMm,
    double? pdfHeightMm,
  }) =>
      ProcessedBlueprint(
        undistortedPng: undistortedPng,
        skeletonPng: skeletonPng,
        rawGrayBytes: rawGrayBytes,
        rawSkeletonBytes: rawSkeletonBytes,
        width: width,
        height: height,
        capturePitchDeg: capturePitchDeg,
        captureRollDeg: captureRollDeg,
        pdfWidthMm: pdfWidthMm ?? this.pdfWidthMm,
        pdfHeightMm: pdfHeightMm ?? this.pdfHeightMm,
      );
}

class AutoScaleDetectionResult {
  final double? scaleBarLengthPx;
  final Point2D? scaleBarStartPx;
  final Point2D? scaleBarEndPx;
  final double? gridSpacingPx;
  final double? pdfWidthMm;
  final double? pdfHeightMm;

  const AutoScaleDetectionResult({
    this.scaleBarLengthPx,
    this.scaleBarStartPx,
    this.scaleBarEndPx,
    this.gridSpacingPx,
    this.pdfWidthMm,
    this.pdfHeightMm,
  });

  bool get hasAnyHint =>
      scaleBarLengthPx != null || gridSpacingPx != null || pdfWidthMm != null;
}

class DetectedVectorGraph {
  final List<Point2D> nodes;
  final List<(int, int)> segments;

  /// مسارات مبسطة عبر Douglas-Peucker تحافظ على المنحنيات والكسرات
  final List<List<Point2D>> polylines;

  const DetectedVectorGraph({
    required this.nodes,
    required this.segments,
    this.polylines = const [],
  });
}

class BlueprintProcessor {
  Future<ProcessedBlueprint> processBlueprintImage({
    required String imagePath,
    CameraCalibrationData? calibration,
    int adaptiveBlockSize = 31,
    double adaptiveC = 10.0,
    double capturePitchDeg = 0.0,
    double captureRollDeg = 0.0,
  }) {
    return Isolate.run(() {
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
        capturePitchDeg: capturePitchDeg,
        captureRollDeg: captureRollDeg,
      );

      src.dispose();
      if (calibration != null) rectified.dispose();
      return result;
    });
  }

  /// تصحيح تشوهات الورق غير الخطية (التموّج والانحناء الموضعي) عبر شبكة إزاحة IDW
  Future<ProcessedBlueprint> applyLocalMeshRectification({
    required Uint8List undistortedPng,
    required List<({double srcX, double srcY, double dstX, double dstY})> anchors,
    int adaptiveBlockSize = 31,
    double adaptiveC = 10.0,
  }) {
    return Isolate.run(() {
      final mat = cv.imdecode(undistortedPng, cv.IMREAD_COLOR);
      if (mat.isEmpty || anchors.length < 4) {
        if (!mat.isEmpty) {
          final res = _extractSkeletonFromMat(
            mat,
            adaptiveBlockSize: adaptiveBlockSize,
            adaptiveC: adaptiveC,
          );
          mat.dispose();
          return res;
        }
        throw Exception('تعذر فك تشفير الصورة للتصحيح الشبكي.');
      }

      final w = mat.cols;
      final h = mat.rows;
      final srcBytes = mat.data;
      final outBytes = Uint8List(w * h * 3);

      const int gxCount = 24;
      const int gyCount = 24;
      final gridDx = Float64List((gxCount + 1) * (gyCount + 1));
      final gridDy = Float64List((gxCount + 1) * (gyCount + 1));

      for (int gy = 0; gy <= gyCount; gy++) {
        final py = (gy / gyCount) * (h - 1);
        for (int gx = 0; gx <= gxCount; gx++) {
          final px = (gx / gxCount) * (w - 1);
          double sumW = 0.0;
          double sumDx = 0.0;
          double sumDy = 0.0;
          for (final a in anchors) {
            final ddx = px - a.dstX;
            final ddy = py - a.dstY;
            final dist2 = ddx * ddx + ddy * ddy;
            if (dist2 < 1.0) {
              sumW = 1.0;
              sumDx = a.srcX - a.dstX;
              sumDy = a.srcY - a.dstY;
              break;
            }
            final weight = 1.0 / (dist2 + 1200.0);
            sumW += weight;
            sumDx += weight * (a.srcX - a.dstX);
            sumDy += weight * (a.srcY - a.dstY);
          }
          final idx = gy * (gxCount + 1) + gx;
          gridDx[idx] = sumDx / sumW;
          gridDy[idx] = sumDy / sumW;
        }
      }

      for (int y = 0; y < h; y++) {
        final fy = (y / math.max(1, h - 1)) * gyCount;
        final gy0 = fy.floor().clamp(0, gyCount - 1);
        final ty = fy - gy0;
        for (int x = 0; x < w; x++) {
          final fx = (x / math.max(1, w - 1)) * gxCount;
          final gx0 = fx.floor().clamp(0, gxCount - 1);
          final tx = fx - gx0;

          final i00 = gy0 * (gxCount + 1) + gx0;
          final i10 = i00 + 1;
          final i01 = i00 + (gxCount + 1);
          final i11 = i01 + 1;

          final dx = (gridDx[i00] * (1 - tx) + gridDx[i10] * tx) * (1 - ty) +
              (gridDx[i01] * (1 - tx) + gridDx[i11] * tx) * ty;
          final dy = (gridDy[i00] * (1 - tx) + gridDy[i10] * tx) * (1 - ty) +
              (gridDy[i01] * (1 - tx) + gridDy[i11] * tx) * ty;

          final sx = (x + dx).clamp(0.0, (w - 1).toDouble());
          final sy = (y + dy).clamp(0.0, (h - 1).toDouble());

          final x0 = sx.floor();
          final y0 = sy.floor();
          final x1 = math.min(w - 1, x0 + 1);
          final y1 = math.min(h - 1, y0 + 1);
          final wx = sx - x0;
          final wy = sy - y0;

          final p00 = (y0 * w + x0) * 3;
          final p10 = (y0 * w + x1) * 3;
          final p01 = (y1 * w + x0) * 3;
          final p11 = (y1 * w + x1) * 3;
          final outIdx = (y * w + x) * 3;

          for (int c = 0; c < 3; c++) {
            final v = (srcBytes[p00 + c] * (1 - wx) + srcBytes[p10 + c] * wx) * (1 - wy) +
                (srcBytes[p01 + c] * (1 - wx) + srcBytes[p11 + c] * wx) * wy;
            outBytes[outIdx + c] = v.round().clamp(0, 255);
          }
        }
      }

      final warped = cv.Mat.fromList(h, w, cv.MatType.CV_8UC3, outBytes);
      final res = _extractSkeletonFromMat(
        warped,
        adaptiveBlockSize: adaptiveBlockSize,
        adaptiveC: adaptiveC,
      );
      mat.dispose();
      warped.dispose();
      return res;
    });
  }

  Future<ProcessedBlueprint> applyHomographyAndReskeletonize({
    required Uint8List undistortedPng,
    required List<double> homography3x3,
    required int outputWidth,
    required int outputHeight,
    int adaptiveBlockSize = 31,
    double adaptiveC = 10.0,
  }) {
    return Isolate.run(() {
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
    });
  }

  static ProcessedBlueprint _extractSkeletonFromMat(
    cv.Mat colorMat, {
    int adaptiveBlockSize = 31,
    double adaptiveC = 10.0,
    double capturePitchDeg = 0.0,
    double captureRollDeg = 0.0,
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
    final (_, skeletonBytes) = cv.imencode('.png', skeleton);

    final rawGray = Uint8List.fromList(enhanced.data);
    final rawSkel = Uint8List.fromList(skeleton.data);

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
      skeletonPng: skeletonBytes,
      rawGrayBytes: rawGray,
      rawSkeletonBytes: rawSkel,
      width: width,
      height: height,
      capturePitchDeg: capturePitchDeg,
      captureRollDeg: captureRollDeg,
    );
  }

  Future<DetectedVectorGraph> detectNodesAndSegments({
    required Uint8List rawSkeletonBytes,
    required int width,
    required int height,
    double clusterRadiusPx = 6.0,
    int minSpurLengthPx = 8,
    double douglasPeuckerEpsilon = 2.0,
  }) {
    return Isolate.run(() => detectNodesAndSegmentsFromRaw(
          rawSkeletonBytes: rawSkeletonBytes,
          width: width,
          height: height,
          clusterRadiusPx: clusterRadiusPx,
          minSpurLengthPx: minSpurLengthPx,
          douglasPeuckerEpsilon: douglasPeuckerEpsilon,
        ));
  }

  /// كشف العقد والتقاطعات + تتبع المسارات المنحنية وتبسيطها بخوارزمية Ramer-Douglas-Peucker
  static DetectedVectorGraph detectNodesAndSegmentsFromRaw({
    required Uint8List rawSkeletonBytes,
    required int width,
    required int height,
    double clusterRadiusPx = 6.0,
    int minSpurLengthPx = 8,
    double douglasPeuckerEpsilon = 2.0,
  }) {
    final isFg = Uint8List(width * height);
    for (int i = 0; i < isFg.length; i++) {
      isFg[i] = rawSkeletonBytes[i] > 128 ? 1 : 0;
    }

    _pruneShortSpurs(isFg, width, height, minSpurLengthPx);

    const dx = [0, 1, 1, 1, 0, -1, -1, -1];
    const dy = [-1, -1, 0, 1, 1, 1, 0, -1];

    final rawNodes = <Point2D>[];
    for (int y = 1; y < height - 1; y++) {
      for (int x = 1; x < width - 1; x++) {
        if (isFg[y * width + x] == 0) continue;

        int transitions = 0;
        for (int k = 0; k < 8; k++) {
          final p1 = isFg[(y + dy[k]) * width + (x + dx[k])];
          final p2 = isFg[(y + dy[(k + 1) % 8]) * width + (x + dx[(k + 1) % 8])];
          if (p1 == 0 && p2 == 1) transitions++;
        }

        if (transitions == 1 || transitions >= 3) {
          rawNodes.add(Point2D(x.toDouble(), y.toDouble()));
        }
      }
    }

    final nodes = <Point2D>[];
    final pixelToNode = Int32List(width * height)..fillRange(0, width * height, -1);

    for (final pt in rawNodes) {
      int assigned = -1;
      for (int i = 0; i < nodes.length; i++) {
        if (nodes[i].distanceTo(pt) <= clusterRadiusPx) {
          assigned = i;
          break;
        }
      }
      if (assigned == -1) {
        assigned = nodes.length;
        nodes.add(pt);
      }
      pixelToNode[pt.y.round() * width + pt.x.round()] = assigned;
    }

    final segmentsSet = <(int, int)>{};
    final polylines = <List<Point2D>>[];
    final visited = Uint8List(width * height);

    for (int y = 1; y < height - 1; y++) {
      for (int x = 1; x < width - 1; x++) {
        final startIdx = y * width + x;
        final startNode = pixelToNode[startIdx];
        if (startNode == -1 || visited[startIdx] == 1) continue;

        visited[startIdx] = 1;
        // تتبع كل فرع خارج من العقدة للحصول على مسار مرتب للـ Douglas-Peucker
        for (int k = 0; k < 8; k++) {
          final nx = x + dx[k];
          final ny = y + dy[k];
          if (nx <= 0 || nx >= width - 1 || ny <= 0 || ny >= height - 1) continue;
          final nIdx = ny * width + nx;
          if (isFg[nIdx] == 0 || visited[nIdx] == 1) continue;

          final path = <Point2D>[nodes[startNode]];
          int currIdx = nIdx;
          visited[currIdx] = 1;

          while (true) {
            final cy = currIdx ~/ width;
            final cx = currIdx % width;
            final endNode = pixelToNode[currIdx];
            if (endNode != -1 && endNode != startNode) {
              path.add(nodes[endNode]);
              final a = math.min(startNode, endNode);
              final b = math.max(startNode, endNode);
              segmentsSet.add((a, b));
              polylines.add(simplifyDouglasPeucker(path, douglasPeuckerEpsilon));
              break;
            }

            path.add(Point2D(cx.toDouble(), cy.toDouble()));
            int nextStep = -1;
            for (int d = 0; d < 8; d++) {
              final tx = cx + dx[d];
              final ty = cy + dy[d];
              if (tx <= 0 || tx >= width - 1 || ty <= 0 || ty >= height - 1) continue;
              final tIdx = ty * width + tx;
              if (isFg[tIdx] == 1 && (visited[tIdx] == 0 || (pixelToNode[tIdx] != -1 && pixelToNode[tIdx] != startNode))) {
                nextStep = tIdx;
                break;
              }
            }
            if (nextStep == -1) break;
            visited[nextStep] = 1;
            currIdx = nextStep;
          }
        }
      }
    }

    return DetectedVectorGraph(
      nodes: nodes,
      segments: segmentsSet.toList(),
      polylines: polylines,
    );
  }

  /// خوارزمية Ramer-Douglas-Peucker لتبسيط المسارات المنحنية مع الحفاظ على الانحناءات
  static List<Point2D> simplifyDouglasPeucker(List<Point2D> pts, double epsilon) {
    if (pts.length <= 2) return pts;

    double maxDist = 0.0;
    int index = 0;
    final first = pts.first;
    final last = pts.last;

    for (int i = 1; i < pts.length - 1; i++) {
      final d = _perpendicularDistance(pts[i], first, last);
      if (d > maxDist) {
        maxDist = d;
        index = i;
      }
    }

    if (maxDist > epsilon) {
      final left = simplifyDouglasPeucker(pts.sublist(0, index + 1), epsilon);
      final right = simplifyDouglasPeucker(pts.sublist(index), epsilon);
      return [...left.sublist(0, left.length - 1), ...right];
    } else {
      return [first, last];
    }
  }

  static double _perpendicularDistance(Point2D p, Point2D a, Point2D b) {
    final dx = b.x - a.x;
    final dy = b.y - a.y;
    final lenSq = dx * dx + dy * dy;
    if (lenSq < 1e-12) return p.distanceTo(a);
    final area = ((p.x - a.x) * dy - (p.y - a.y) * dx).abs();
    return area / math.sqrt(lenSq);
  }

  static void _pruneShortSpurs(Uint8List isFg, int width, int height, int minSpurLengthPx) {
    if (minSpurLengthPx <= 0) return;
    const dx = [0, 1, 1, 1, 0, -1, -1, -1];
    const dy = [-1, -1, 0, 1, 1, 1, 0, -1];

    int countNeighbors(int x, int y) {
      int c = 0;
      for (int k = 0; k < 8; k++) {
        if (isFg[(y + dy[k]) * width + (x + dx[k])] == 1) c++;
      }
      return c;
    }

    int transitions(int x, int y) {
      int t = 0;
      for (int k = 0; k < 8; k++) {
        final p1 = isFg[(y + dy[k]) * width + (x + dx[k])];
        final p2 = isFg[(y + dy[(k + 1) % 8]) * width + (x + dx[(k + 1) % 8])];
        if (p1 == 0 && p2 == 1) t++;
      }
      return t;
    }

    for (int y = 1; y < height - 1; y++) {
      for (int x = 1; x < width - 1; x++) {
        final idx = y * width + x;
        if (isFg[idx] == 0 || countNeighbors(x, y) != 1) continue;

        final branch = <int>[idx];
        int currX = x, currY = y;
        int prevIdx = -1;
        bool hitsJunction = false;

        while (branch.length < minSpurLengthPx) {
          int nextIdx = -1;
          int nextCount = 0;
          for (int k = 0; k < 8; k++) {
            final nx = currX + dx[k];
            final ny = currY + dy[k];
            if (nx <= 0 || nx >= width - 1 || ny <= 0 || ny >= height - 1) continue;
            final nIdx = ny * width + nx;
            if (isFg[nIdx] == 1 && nIdx != prevIdx) {
              nextIdx = nIdx;
              nextCount++;
            }
          }
          if (nextCount == 0) break;
          if (nextCount > 1) {
            hitsJunction = true;
            break;
          }
          prevIdx = currY * width + currX;
          currX = nextIdx % width;
          currY = nextIdx ~/ width;
          if (transitions(currX, currY) >= 3) {
            hitsJunction = true;
            break;
          }
          branch.add(nextIdx);
        }

        if (hitsJunction && branch.length < minSpurLengthPx) {
          for (final bIdx in branch) {
            isFg[bIdx] = 0;
          }
        }
      }
    }
  }

  static ({double x, double y, bool snapped}) snapToSubPixelFromRaw({
    required Uint8List rawSkeletonBytes,
    required Uint8List rawGrayBytes,
    required int width,
    required int height,
    required double tapX,
    required double tapY,
    int searchRadiusPx = 14,
  }) {
    final cx = tapX.round().clamp(0, width - 1);
    final cy = tapY.round().clamp(0, height - 1);

    double bestDistSq = double.infinity;
    int bestX = cx;
    int bestY = cy;
    bool found = false;

    final minX = math.max(0, cx - searchRadiusPx);
    final maxX = math.min(width - 1, cx + searchRadiusPx);
    final minY = math.max(0, cy - searchRadiusPx);
    final maxY = math.min(height - 1, cy + searchRadiusPx);

    for (int y = minY; y <= maxY; y++) {
      final rowOffset = y * width;
      for (int x = minX; x <= maxX; x++) {
        if (rawSkeletonBytes[rowOffset + x] > 128) {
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
      return (x: tapX, y: tapY, snapped: false);
    }

    double sumW = 0.0;
    double sumWX = 0.0;
    double sumWY = 0.0;

    final subMinX = math.max(0, bestX - 2);
    final subMaxX = math.min(width - 1, bestX + 2);
    final subMinY = math.max(0, bestY - 2);
    final subMaxY = math.min(height - 1, bestY + 2);

    for (int y = subMinY; y <= subMaxY; y++) {
      final rowOffset = y * width;
      for (int x = subMinX; x <= subMaxX; x++) {
        final intensity = rawGrayBytes[rowOffset + x];
        final ink = math.max(0, 255 - intensity).toDouble();
        final weight = ink * ink;
        sumW += weight;
        sumWX += weight * x;
        sumWY += weight * y;
      }
    }

    if (sumW < 1e-6) {
      return (x: bestX.toDouble(), y: bestY.toDouble(), snapped: true);
    }

    return (
      x: sumWX / sumW,
      y: sumWY / sumW,
      snapped: true,
    );
  }

  Future<AutoScaleDetectionResult> detectAutoScaleHints(ProcessedBlueprint bp) {
    return Isolate.run(() => detectAutoScaleHintsFromRaw(
          rawSkeletonBytes: bp.rawSkeletonBytes,
          width: bp.width,
          height: bp.height,
          pdfWidthMm: bp.pdfWidthMm,
          pdfHeightMm: bp.pdfHeightMm,
        ));
  }

  /// كشف تباعد شبكة الإحداثيات وأشرطة المقياس الرسومية من الهيكل العظمي للمخطط
  static AutoScaleDetectionResult detectAutoScaleHintsFromRaw({
    required Uint8List rawSkeletonBytes,
    required int width,
    required int height,
    double? pdfWidthMm,
    double? pdfHeightMm,
  }) {
    if (width < 40 || height < 40 || rawSkeletonBytes.length < width * height) {
      return AutoScaleDetectionResult(pdfWidthMm: pdfWidthMm, pdfHeightMm: pdfHeightMm);
    }

    // 1) كشف تباعد شبكة الإحداثيات المنتظمة عبر الإسقاط الأفقي والرأسي
    final rowPeaks = _findLinePeaks(rawSkeletonBytes, width, height, horizontal: true);
    final colPeaks = _findLinePeaks(rawSkeletonBytes, width, height, horizontal: false);

    final spacings = <double>[];
    final minSpacing = 25.0;
    final maxSpacing = math.min(width, height) * 0.65;
    for (int i = 1; i < rowPeaks.length; i++) {
      final d = (rowPeaks[i] - rowPeaks[i - 1]).toDouble();
      if (d >= minSpacing && d <= maxSpacing) spacings.add(d);
    }
    for (int i = 1; i < colPeaks.length; i++) {
      final d = (colPeaks[i] - colPeaks[i - 1]).toDouble();
      if (d >= minSpacing && d <= maxSpacing) spacings.add(d);
    }
    final gridSpacing = _dominantClusterMedian(spacings);

    // 2) كشف شريط المقياس الرسومي في الأطراف السفلية والعلوية
    final bar = _detectScaleBar(rawSkeletonBytes, width, height);

    return AutoScaleDetectionResult(
      scaleBarLengthPx: bar?.$1.distanceTo(bar.$2),
      scaleBarStartPx: bar?.$1,
      scaleBarEndPx: bar?.$2,
      gridSpacingPx: gridSpacing,
      pdfWidthMm: pdfWidthMm,
      pdfHeightMm: pdfHeightMm,
    );
  }

  static List<int> _findLinePeaks(
    Uint8List skel,
    int w,
    int h, {
    required bool horizontal,
  }) {
    final primaryLen = horizontal ? h : w;
    final crossLen = horizontal ? w : h;
    final threshold = (crossLen * 0.28).round();
    final counts = List<int>.filled(primaryLen, 0);

    for (int p = 1; p < primaryLen - 1; p++) {
      int hit = 0;
      for (int q = 0; q < crossLen; q++) {
        bool on = false;
        for (int dp = -1; dp <= 1; dp++) {
          final idx = horizontal ? (p + dp) * w + q : q * w + (p + dp);
          if (skel[idx] > 128) {
            on = true;
            break;
          }
        }
        if (on) hit++;
      }
      counts[p] = hit;
    }

    final peaks = <int>[];
    for (int p = 2; p < primaryLen - 2; p++) {
      if (counts[p] < threshold) continue;
      if (counts[p] >= counts[p - 1] && counts[p] >= counts[p + 1]) {
        if (peaks.isEmpty || p - peaks.last >= 15) {
          peaks.add(p);
        } else if (counts[p] > counts[peaks.last]) {
          peaks[peaks.length - 1] = p;
        }
      }
    }
    return peaks;
  }

  static double? _dominantClusterMedian(List<double> values) {
    if (values.length < 2) return null;
    final sorted = List<double>.from(values)..sort();
    List<double> bestCluster = [];
    for (int i = 0; i < sorted.length; i++) {
      final base = sorted[i];
      final cluster = <double>[];
      for (final v in sorted) {
        if ((v - base).abs() <= base * 0.06) cluster.add(v);
      }
      if (cluster.length > bestCluster.length) {
        bestCluster = cluster;
      }
    }
    if (bestCluster.length < 2) return null;
    return bestCluster[bestCluster.length ~/ 2];
  }

  static (Point2D, Point2D)? _detectScaleBar(Uint8List skel, int w, int h) {
    final minLen = (w * 0.06).round().clamp(30, w);
    final maxLen = (w * 0.55).round();
    final bands = <(int, int)>[
      (math.max(4, (h * 0.72).round()), h - 4),
      (4, math.min(h - 4, (h * 0.18).round())),
    ];

    int bestScore = 0;
    (Point2D, Point2D)? bestBar;

    bool isFg(int x, int y) =>
        x >= 0 && x < w && y >= 0 && y < h && skel[y * w + x] > 128;

    for (final (yMin, yMax) in bands) {
      for (int y = yMin; y < yMax; y += 2) {
        int x = 2;
        while (x < w - 2) {
          if (!isFg(x, y) && !isFg(x, y - 1) && !isFg(x, y + 1)) {
            x++;
            continue;
          }
          final start = x;
          int gap = 0;
          int end = x;
          while (x < w - 2 && gap <= 2) {
            if (isFg(x, y) || isFg(x, y - 1) || isFg(x, y + 1)) {
              end = x;
              gap = 0;
            } else {
              gap++;
            }
            x++;
          }
          final len = end - start;
          if (len >= minLen && len <= maxLen) {
            // عدّ الشرطات الرأسية المنتظمة على طول القطعة
            final ticks = <int>[];
            for (int tx = start; tx <= end; tx++) {
              int vert = 0;
              for (int dy = -6; dy <= 6; dy++) {
                if (dy == 0) continue;
                if (isFg(tx, y + dy)) vert++;
              }
              if (vert >= 3) {
                if (ticks.isEmpty || tx - ticks.last >= 6) ticks.add(tx);
              }
            }
            if (ticks.length >= 3) {
              final gaps = <double>[];
              for (int i = 1; i < ticks.length; i++) {
                gaps.add((ticks[i] - ticks[i - 1]).toDouble());
              }
              final mean = gaps.reduce((a, b) => a + b) / gaps.length;
              if (mean >= 8.0) {
                double maxDev = 0.0;
                for (final g in gaps) {
                  maxDev = math.max(maxDev, (g - mean).abs() / mean);
                }
                if (maxDev <= 0.22) {
                  final score = ticks.length * 10 + (len ~/ 20);
                  if (score > bestScore) {
                    bestScore = score;
                    bestBar = (
                      Point2D(ticks.first.toDouble(), y.toDouble()),
                      Point2D(ticks.last.toDouble(), y.toDouble()),
                    );
                  }
                }
              }
            }
          }
        }
      }
    }
    return bestBar;
  }
}
