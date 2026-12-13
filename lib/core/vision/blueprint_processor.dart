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

  const ProcessedBlueprint({
    required this.undistortedPng,
    required this.skeletonPng,
    required this.rawGrayBytes,
    required this.rawSkeletonBytes,
    required this.width,
    required this.height,
    this.capturePitchDeg = 0.0,
    this.captureRollDeg = 0.0,
  });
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
}
