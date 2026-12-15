import 'dart:isolate';
import 'dart:math' as math;
import 'package:camera/camera.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:opencv_dart/opencv_dart.dart' as cv;
import '../../core/storage/project_storage_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/vision/blueprint_processor.dart';

/// شاشة معايرة عدسة الكاميرا أوف لاين باستخدام رقعة شطرنج
class CameraCalibrationScreen extends StatefulWidget {
  const CameraCalibrationScreen({super.key});

  @override
  State<CameraCalibrationScreen> createState() => _CameraCalibrationScreenState();
}

class _CameraCalibrationScreenState extends State<CameraCalibrationScreen> {
  static const List<({String label, int cols, int rows})> _patternOptions = [
    (label: 'تلقائي (كشف المقاس)', cols: 0, rows: 0),
    (label: '8×5 زوايا (9×6 مربع)', cols: 8, rows: 5),
    (label: '9×6 زوايا (10×7 مربع)', cols: 9, rows: 6),
    (label: '8×6 زوايا (9×7 مربع)', cols: 8, rows: 6),
    (label: '7×7 زوايا (رقعة 8×8)', cols: 7, rows: 7),
    (label: '7×5 زوايا (8×6 مربع)', cols: 7, rows: 5),
  ];

  static const List<(int, int)> _autoCandidates = [
    (8, 5),
    (9, 6),
    (8, 6),
    (7, 5),
    (7, 7),
    (7, 6),
    (6, 5),
    (6, 4),
  ];

  CameraController? _controller;
  String? _cameraError;
  final List<String> _capturedPaths = [];
  int _patternIdx = 0;
  int? _lockedCols;
  int? _lockedRows;
  bool _isBusy = false;
  String _status = 'صوّر رقعة الشطرنج من 5 زوايا مختلفة على الأقل (أو استورد صوراً) ثم اضغط معايرة.';

  ({String label, int cols, int rows}) get _pattern => _patternOptions[_patternIdx];

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  Future<void> _initCamera() async {
    setState(() => _cameraError = null);
    try {
      final cams = await availableCameras();
      if (cams.isEmpty) {
        if (mounted) setState(() => _cameraError = 'لم يتم العثور على كاميرا متاحة.');
        return;
      }
      final ctrl = CameraController(cams.first, ResolutionPreset.high, enableAudio: false);
      await ctrl.initialize();
      if (mounted) {
        setState(() => _controller = ctrl);
      } else {
        await ctrl.dispose();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _cameraError = 'تعذر تشغيل الكاميرا: $e';
          _status = 'يمكنك استيراد صور رقعة الشطرنج من المعرض أو منح إذن الكاميرا.';
        });
      }
    }
  }

  static Future<({bool ok, int cols, int rows})> _detectBoardInFile(
    String path,
    int targetCols,
    int targetRows,
  ) {
    return Isolate.run(() {
      final img = cv.imread(path, flags: cv.IMREAD_GRAYSCALE);
      if (img.isEmpty) {
        img.dispose();
        return (ok: false, cols: 0, rows: 0);
      }

      final clahe = cv.createCLAHE(clipLimit: 2.0, tileGridSize: (8, 8));
      final enhanced = clahe.apply(img);

      // تصغير مؤقت إذا كانت الصورة كبيرة جداً لتسريع الكشف وتقليل تأثير التشويش
      final maxSide = math.max(enhanced.cols, enhanced.rows);
      cv.Mat work = enhanced;
      if (maxSide > 1200) {
        final scale = 1200.0 / maxSide;
        work = cv.resize(
          enhanced,
          ((enhanced.cols * scale).round(), (enhanced.rows * scale).round()),
        );
      }

      const fastFlags = cv.CALIB_CB_ADAPTIVE_THRESH |
          cv.CALIB_CB_NORMALIZE_IMAGE |
          cv.CALIB_CB_FAST_CHECK;
      const thoroughFlags = cv.CALIB_CB_ADAPTIVE_THRESH | cv.CALIB_CB_NORMALIZE_IMAGE;

      final List<(int, int)> candidates = (targetCols > 0 && targetRows > 0)
          ? [(targetCols, targetRows)]
          : _autoCandidates;

      bool found = false;
      int foundCols = 0;
      int foundRows = 0;

      for (final (c, r) in candidates) {
        var (ok, corners) = cv.findChessboardCorners(work, (c, r), flags: fastFlags);
        corners.dispose();
        if (ok) {
          found = true;
          foundCols = c;
          foundRows = r;
          break;
        }
        if (c != r) {
          var (ok2, corners2) = cv.findChessboardCorners(work, (r, c), flags: fastFlags);
          corners2.dispose();
          if (ok2) {
            found = true;
            foundCols = c;
            foundRows = r;
            break;
          }
        }
      }

      // محاولة أدق بدون FAST_CHECK للمقاس المحدد إذا لم يُكتشف بالمسح السريع
      if (!found && targetCols > 0 && targetRows > 0) {
        var (ok, corners) = cv.findChessboardCorners(work, (targetCols, targetRows), flags: thoroughFlags);
        corners.dispose();
        if (ok) {
          found = true;
          foundCols = targetCols;
          foundRows = targetRows;
        } else if (targetCols != targetRows) {
          var (ok2, corners2) = cv.findChessboardCorners(work, (targetRows, targetCols), flags: thoroughFlags);
          corners2.dispose();
          if (ok2) {
            found = true;
            foundCols = targetCols;
            foundRows = targetRows;
          }
        }
      }

      if (!identical(work, enhanced)) work.dispose();
      enhanced.dispose();
      clahe.dispose();
      img.dispose();
      return (ok: found, cols: foundCols, rows: foundRows);
    });
  }

  (int, int) _activeTargetPattern() {
    if (_pattern.cols > 0 && _pattern.rows > 0) {
      return (_pattern.cols, _pattern.rows);
    }
    if (_lockedCols != null && _lockedRows != null) {
      return (_lockedCols!, _lockedRows!);
    }
    return (0, 0);
  }

  Future<void> _captureSample() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    setState(() {
      _isBusy = true;
      _status = 'جاري التقاط اللقطة وتحليل رقعة الشطرنج...';
    });
    try {
      final photo = await _controller!.takePicture();
      final (tCols, tRows) = _activeTargetPattern();
      final res = await _detectBoardInFile(photo.path, tCols, tRows);
      if (!mounted) return;
      if (res.ok) {
        setState(() {
          _lockedCols ??= res.cols;
          _lockedRows ??= res.rows;
          _capturedPaths.add(photo.path);
          _status = 'تم التقاط ${_capturedPaths.length}/5 صور صالحة (${res.cols}×${res.rows}). غيّر زاوية التصوير للّقطة التالية.';
        });
      } else {
        final hint = tCols > 0 ? '($tCols×$tRows زوايا داخلية)' : 'بأي مقاس قياسي';
        setState(() {
          _status = 'لم تُكتشف رقعة $hint. تأكد من إضاءة جيدة وظهور كامل الرقعة.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'تعذر التقاط الصورة: $e');
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _importFromGallery() async {
    setState(() => _isBusy = true);
    try {
      final res = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: true,
        withData: false,
      );
      if (res == null || res.files.isEmpty || !mounted) return;

      int added = 0;
      for (final f in res.files) {
        final path = f.path;
        if (path == null) continue;
        final (tCols, tRows) = _activeTargetPattern();
        final det = await _detectBoardInFile(path, tCols, tRows);
        if (det.ok) {
          _lockedCols ??= det.cols;
          _lockedRows ??= det.rows;
          _capturedPaths.add(path);
          added++;
        }
      }
      if (!mounted) return;
      setState(() {
        final sizeTag = (_lockedCols != null && _lockedRows != null)
            ? ' (${_lockedCols!}×${_lockedRows!})'
            : '';
        _status = added > 0
            ? 'أُضيفت $added صور صالحة$sizeTag (المجموع ${_capturedPaths.length}/5).'
            : 'لم يتم العثور على رقعة شطرنج واضحة في الصور المختارة.';
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'تعذر استيراد الصور: $e');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

    static Future<({double rms, CameraCalibrationData data})> _calibrateInIsolate(
    List<String> paths,
    int cols,
    int rows,
  ) {
    return Isolate.run(() {
      final objPts = <cv.Point3f>[];
      for (int r = 0; r < rows; r++) {
        for (int c = 0; c < cols; c++) {
          objPts.add(cv.Point3f(c.toDouble(), r.toDouble(), 0.0));
        }
      }

      final objPtsSwapped = <cv.Point3f>[];
      for (int r = 0; r < cols; r++) {
        for (int c = 0; c < rows; c++) {
          objPtsSwapped.add(cv.Point3f(c.toDouble(), r.toDouble(), 0.0));
        }
      }

      final allObj = <List<cv.Point3f>>[];
      final allImg = <List<cv.Point2f>>[];
      int imgW = 1920, imgH = 1080;

      const flags = cv.CALIB_CB_ADAPTIVE_THRESH | cv.CALIB_CB_NORMALIZE_IMAGE;
      final clahe = cv.createCLAHE(clipLimit: 2.0, tileGridSize: (8, 8));

      for (final p in paths) {
        final gray = cv.imread(p, flags: cv.IMREAD_GRAYSCALE);
        if (gray.isEmpty) {
          gray.dispose();
          continue;
        }
        imgW = gray.cols;
        imgH = gray.rows;
        final enhanced = clahe.apply(gray);

        final maxSide = math.max(enhanced.cols, enhanced.rows);
        double scale = 1.0;
        cv.Mat work = enhanced;
        if (maxSide > 1200) {
          scale = 1200.0 / maxSide;
          work = cv.resize(
            enhanced,
            ((enhanced.cols * scale).round(), (enhanced.rows * scale).round()),
          );
        }

        var (ok, corners) = cv.findChessboardCorners(work, (cols, rows), flags: flags);
        bool swapped = false;
        if (!ok && cols != rows) {
          corners.dispose();
          (ok, corners) = cv.findChessboardCorners(work, (rows, cols), flags: flags);
          swapped = ok;
        }

        if (ok) {
          allObj.add(swapped ? objPtsSwapped : objPts);
          final invScale = 1.0 / scale;
          allImg.add(
            corners
                .toList()
                .map((pt) => cv.Point2f(pt.x * invScale, pt.y * invScale))
                .toList(),
          );
        }
        if (!identical(work, enhanced)) work.dispose();
        enhanced.dispose();
        gray.dispose();
        corners.dispose();
      }
      clahe.dispose();

      if (allObj.length < 3) {
        throw Exception('عدد الصور الصالحة للمعايرة غير كافٍ (${allObj.length}).');
      }

      final objVec = cv.VecVecPoint3f.fromList(allObj);
      final imgVec = cv.VecVecPoint2f.fromList(allImg);
      final kInit = cv.Mat.eye(3, 3, cv.MatType.CV_64FC1);
      final dInit = cv.Mat.zeros(1, 5, cv.MatType.CV_64FC1);

      final (rms, kMat, dMat, rvecs, tvecs) = cv.calibrateCamera(
        objVec,
        imgVec,
        (imgW, imgH),
        kInit,
        dInit,
      );

      final kList = List<double>.generate(9, (i) => kMat.at<double>(i ~/ 3, i % 3));
      final dList = List<double>.generate(5, (i) => dMat.at<double>(0, i));

      kInit.dispose();
      dInit.dispose();
      objVec.dispose();
      imgVec.dispose();
      kMat.dispose();
      dMat.dispose();
      rvecs.dispose();
      tvecs.dispose();

      return (
        rms: rms,
        data: CameraCalibrationData(cameraMatrix3x3: kList, distCoeffs: dList),
      );
    });
  }

  Future<void> _runCalibration() async {
    if (_capturedPaths.length < 5) return;
    final cols = _pattern.cols > 0 ? _pattern.cols : (_lockedCols ?? 8);
    final rows = _pattern.rows > 0 ? _pattern.rows : (_lockedRows ?? 5);

    setState(() {
      _isBusy = true;
      _status = 'جاري حساب معاملات عدسة الكاميرا ($cols×$rows)...';
    });
    try {
      final paths = List<String>.from(_capturedPaths);
      final calib = await _calibrateInIsolate(paths, cols, rows);

      await ProjectStorageService.saveCalibration(calib.data);
      if (!mounted) return;
      setState(() {
        _status = 'تمت المعايرة وحفظ camera_calibration.json بنجاح! (RMS: ${calib.rms.toStringAsFixed(3)} px)';
      });
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'فشلت المعايرة: $e');
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }


  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('معايرة الكاميرا (رقعة شطرنج)'),
        actions: [
          if (_capturedPaths.isNotEmpty)
            IconButton(
              tooltip: 'مسح اللقطات',
              icon: const Icon(Icons.delete_sweep_rounded),
              onPressed: _isBusy
                  ? null
                  : () => setState(() {
                        _capturedPaths.clear();
                        _lockedCols = null;
                        _lockedRows = null;
                        _status = 'تم مسح اللقطات. التقط 5 صور جديدة.';
                      }),
            ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            color: AppTheme.bgSurface,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(_status, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 13)),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: List.generate(_patternOptions.length, (i) {
                      final selected = _patternIdx == i;
                      return Padding(
                        padding: const EdgeInsetsDirectional.only(end: 6),
                        child: ChoiceChip(
                          label: Text(_patternOptions[i].label, style: const TextStyle(fontSize: 11.5)),
                          selected: selected,
                          selectedColor: AppTheme.accentCyan.withAlpha(55),
                          onSelected: _isBusy
                              ? null
                              : (_) => setState(() {
                                    _patternIdx = i;
                                    _capturedPaths.clear();
                                    _lockedCols = null;
                                    _lockedRows = null;
                                    _status = 'تم اختيار ${_patternOptions[i].label}. التقط 5 صور.';
                                  }),
                        ),
                      );
                    }),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _cameraError != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.videocam_off_rounded, size: 48, color: AppTheme.accentAmber),
                          const SizedBox(height: 12),
                          Text(_cameraError!, textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: _initCamera,
                            icon: const Icon(Icons.refresh),
                            label: const Text('إعادة المحاولة'),
                          ),
                        ],
                      ),
                    ),
                  )
                : (_controller != null && _controller!.value.isInitialized
                    ? Center(
                        child: AspectRatio(
                          aspectRatio: 1 / _controller!.value.aspectRatio,
                          child: CameraPreview(_controller!),
                        ),
                      )
                    : const Center(child: CircularProgressIndicator())),
          ),
          Container(
            color: AppTheme.bgSurface,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 18),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    IconButton.filledTonal(
                      tooltip: 'استيراد من المعرض',
                      onPressed: _isBusy ? null : _importFromGallery,
                      icon: const Icon(Icons.photo_library_rounded),
                    ),
                    ElevatedButton.icon(
                      onPressed: (_isBusy || _controller == null || !_controller!.value.isInitialized)
                          ? null
                          : _captureSample,
                      icon: const Icon(Icons.camera_alt),
                      label: Text('التقاط (${_capturedPaths.length}/5)'),
                    ),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(backgroundColor: AppTheme.accentEmerald),
                      onPressed: (_isBusy || _capturedPaths.length < 5) ? null : _runCalibration,
                      icon: const Icon(Icons.check_circle),
                      label: const Text('حفظ المعايرة'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
