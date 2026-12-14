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
    (label: '9×6 زوايا (10×7 مربع)', cols: 9, rows: 6),
    (label: '8×6 زوايا (9×7 مربع)', cols: 8, rows: 6),
    (label: '7×7 زوايا (رقعة 8×8)', cols: 7, rows: 7),
    (label: '7×5 زوايا (8×6 مربع)', cols: 7, rows: 5),
  ];

  CameraController? _controller;
  String? _cameraError;
  final List<String> _capturedPaths = [];
  int _patternIdx = 0;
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

  static Future<bool> _detectBoardInFile(String path, int cols, int rows) {
    return Isolate.run(() {
      final img = cv.imread(path, flags: cv.IMREAD_GRAYSCALE);
      if (img.isEmpty) {
        img.dispose();
        return false;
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

      const flags = cv.CALIB_CB_ADAPTIVE_THRESH |
          cv.CALIB_CB_NORMALIZE_IMAGE |
          cv.CALIB_CB_FAST_CHECK;

      var (ok, corners) = cv.findChessboardCorners(work, (cols, rows), flags: flags);
      if (!ok && cols != rows) {
        corners.dispose();
        (ok, corners) = cv.findChessboardCorners(work, (rows, cols), flags: flags);
      }

      corners.dispose();
      if (!identical(work, enhanced)) work.dispose();
      enhanced.dispose();
      clahe.dispose();
      img.dispose();
      return ok;
    });
  }

  Future<void> _captureSample() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    setState(() {
      _isBusy = true;
      _status = 'جاري التقاط اللقطة وتحليل رقعة الشطرنج...';
    });
    try {
      final photo = await _controller!.takePicture();
      final pat = _pattern;
      final found = await _detectBoardInFile(photo.path, pat.cols, pat.rows);
      if (!mounted) return;
      if (found) {
        setState(() {
          _capturedPaths.add(photo.path);
          _status = 'تم التقاط ${_capturedPaths.length}/5 صور صالحة. غيّر زاوية التصوير للّقطة التالية.';
        });
      } else {
        setState(() {
          _status = 'لم تُكتشف رقعة (${pat.cols}×${pat.rows} زوايا داخلية). تأكد من إضاءة جيدة وظهور كامل الرقعة.';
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

      final pat = _pattern;
      int added = 0;
      for (final f in res.files) {
        final path = f.path;
        if (path == null) continue;
        final ok = await _detectBoardInFile(path, pat.cols, pat.rows);
        if (ok) {
          _capturedPaths.add(path);
          added++;
        }
      }
      if (!mounted) return;
      setState(() {
        _status = added > 0
            ? 'أُضيفت $added صور صالحة (المجموع ${_capturedPaths.length}/5).'
            : 'لم يتم العثور على رقعة ${pat.cols}×${pat.rows} في الصور المختارة.';
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'تعذر استيراد الصور: $e');
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _runCalibration() async {
    if (_capturedPaths.length < 5) return;
    setState(() {
      _isBusy = true;
      _status = 'جاري حساب معاملات عدسة الكاميرا...';
    });
    try {
      final paths = List<String>.from(_capturedPaths);
      final cols = _pattern.cols;
      final rows = _pattern.rows;

      final calib = await Isolate.run(() {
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

        for (final p in paths) {
          final gray = cv.imread(p, flags: cv.IMREAD_GRAYSCALE);
          if (gray.isEmpty) {
            gray.dispose();
            continue;
          }
          imgW = gray.cols;
          imgH = gray.rows;

          var (ok, corners) = cv.findChessboardCorners(gray, (cols, rows), flags: flags);
          bool swapped = false;
          if (!ok && cols != rows) {
            corners.dispose();
            (ok, corners) = cv.findChessboardCorners(gray, (rows, cols), flags: flags);
            swapped = ok;
          }

          if (ok) {
            allObj.add(swapped ? objPtsSwapped : objPts);
            allImg.add(corners.toList());
          }
          gray.dispose();
          corners.dispose();
        }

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
                                    _status = 'تم اختيار مقاس ${_patternOptions[i].label}. التقط 5 صور.';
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
