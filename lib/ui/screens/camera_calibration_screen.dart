import 'dart:isolate';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:opencv_dart/opencv_dart.dart' as cv;
import '../../core/storage/project_storage_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/vision/blueprint_processor.dart';

/// شاشة معايرة عدسة الكاميرا أوف لاين باستخدام رقعة شطرنج (9x6 زوايا داخلية)
class CameraCalibrationScreen extends StatefulWidget {
  const CameraCalibrationScreen({super.key});

  @override
  State<CameraCalibrationScreen> createState() => _CameraCalibrationScreenState();
}

class _CameraCalibrationScreenState extends State<CameraCalibrationScreen> {
  CameraController? _controller;
  final List<String> _capturedPaths = [];
  bool _isBusy = false;
  String _status = 'صوّر رقعة شطرنج (9×6) من 5 زوايا مختلفة على الأقل ثم اضغط معايرة.';

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  Future<void> _initCamera() async {
    final cams = await availableCameras();
    if (cams.isEmpty) return;
    final ctrl = CameraController(cams.first, ResolutionPreset.high, enableAudio: false);
    await ctrl.initialize();
    if (mounted) setState(() => _controller = ctrl);
  }

  Future<void> _captureSample() async {
    if (_controller == null || !_controller!.value.isInitialized) return;
    setState(() => _isBusy = true);
    try {
      final photo = await _controller!.takePicture();
      final found = await Isolate.run(() {
        final img = cv.imread(photo.path, flags: cv.IMREAD_GRAYSCALE);
        final (ok, corners) = cv.findChessboardCorners(img, (9, 6));
        img.dispose();
        corners.dispose();
        return ok;
      });
      if (!mounted) return;
      if (found) {
        setState(() {
          _capturedPaths.add(photo.path);
          _status = 'تم التقاط ${_capturedPaths.length} صور صالحة من رقعة الشطرنج.';
        });
      } else {
        setState(() => _status = 'لم يتم اكتشاف رقعة شطرنج 9×6 في هذه اللقطة، حاول مجدداً.');
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _runCalibration() async {
    if (_capturedPaths.length < 5) return;
    setState(() => _isBusy = true);
    try {
      final paths = List<String>.from(_capturedPaths);
      final calib = await Isolate.run(() {
        const cols = 9;
        const rows = 6;
        final objPts = <cv.Point3f>[];
        for (int r = 0; r < rows; r++) {
          for (int c = 0; c < cols; c++) {
            objPts.add(cv.Point3f(c.toDouble(), r.toDouble(), 0.0));
          }
        }

        final allObj = <List<cv.Point3f>>[];
        final allImg = <List<cv.Point2f>>[];
        int imgW = 1920, imgH = 1080;

        for (final p in paths) {
          final gray = cv.imread(p, flags: cv.IMREAD_GRAYSCALE);
          imgW = gray.cols;
          imgH = gray.rows;
          final (ok, corners) = cv.findChessboardCorners(gray, (cols, rows));
          if (ok) {
            allObj.add(objPts);
            allImg.add(corners.toList());
          }
          gray.dispose();
          corners.dispose();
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
      appBar: AppBar(title: const Text('معايرة الكاميرا (رقعة شطرنج)')),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            color: AppTheme.bgSurface,
            child: Text(_status, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 13)),
          ),
          Expanded(
            child: _controller != null && _controller!.value.isInitialized
                ? CameraPreview(_controller!)
                : const Center(child: CircularProgressIndicator()),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                ElevatedButton.icon(
                  onPressed: _isBusy ? null : _captureSample,
                  icon: const Icon(Icons.camera_alt),
                  label: Text('التقاط (${_capturedPaths.length}/5)'),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(backgroundColor: AppTheme.accentEmerald),
                  onPressed: (_isBusy || _capturedPaths.length < 5) ? null : _runCalibration,
                  icon: const Icon(Icons.check_circle),
                  label: const Text('حفظ المعايرة JSON'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
