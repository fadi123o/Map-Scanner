import 'dart:async';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import '../../core/import/blueprint_import_service.dart';
import '../../core/sensors/level_sensor_service.dart';
import '../../core/storage/file_saver_service.dart';
import '../../core/storage/project_storage_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/vision/blueprint_processor.dart';
import 'measurement_workspace_screen.dart';

class CaptureLevelScreen extends StatefulWidget {
  final double initialScaleDenom;
  const CaptureLevelScreen({super.key, this.initialScaleDenom = 2000});

  @override
  State<CaptureLevelScreen> createState() => _CaptureLevelScreenState();
}

class _CaptureLevelScreenState extends State<CaptureLevelScreen> {
  CameraController? _cameraController;
  late final LevelSensorService _levelService;
  final _importService = BlueprintImportService();

  LevelState _levelState = const LevelState(pitchDeg: 0, rollDeg: 0, isLevel: false, isStable: false);
  bool _shutterLockEnabled = true;
  bool _saveToGallery = true;
  bool _isProcessing = false;
  StreamSubscription<LevelState>? _levelSub;

  @override
  void initState() {
    super.initState();
    _levelService = LevelSensorService(toleranceDeg: 0.5);
    _levelSub = _levelService.levelStream.listen((state) {
      if (mounted) setState(() => _levelState = state);
    });
    _levelService.start();
    _initCamera();
  }

  Future<void> _initCamera() async {
    final cameras = await availableCameras();
    if (cameras.isEmpty) return;
    final controller = CameraController(
      cameras.first,
      ResolutionPreset.max,
      enableAudio: false,
    );
    await controller.initialize();
    if (mounted) setState(() => _cameraController = controller);
  }

  Future<void> _captureAndProcess() async {
    if (_cameraController == null || !_cameraController!.value.isInitialized) return;
    if (_shutterLockEnabled && !_levelState.isReady) return;

    setState(() => _isProcessing = true);
    try {
      final photo = await _cameraController!.takePicture();
      if (_saveToGallery) {
        final bytes = await photo.readAsBytes();
        final shown = await FileSaverService.saveImageToGallery(
          bytes: bytes,
          fileName: '${FileSaverService.timestampName('Scanner_Map_Capture')}.jpg',
          mimeType: 'image/jpeg',
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(shown != null ? 'حُفظت الصورة في المعرض ($shown)' : 'تعذّر حفظ الصورة في المعرض'),
            duration: const Duration(seconds: 2),
          ));
        }
      }
      final calib = await ProjectStorageService.loadCalibration();
      final processor = BlueprintProcessor();
      final result = await processor.processBlueprintImage(
        imagePath: photo.path,
        calibration: calib,
        capturePitchDeg: _levelState.pitchDeg,
        captureRollDeg: _levelState.rollDeg,
      );

      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => MeasurementWorkspaceScreen(
            blueprint: result,
            initialScaleDenom: widget.initialScaleDenom,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<int?> _promptPdfPageNumber(int totalPages) async {
    int selectedPage = 1;
    final ctrl = TextEditingController(text: '1');
    return showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('اختيار صفحة PDF ($totalPages صفحات)'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('يحتوي الملف على عدة صفحات، اختر رقم الصفحة المراد استيرادها:'),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: selectedPage > 1
                        ? () => setDialogState(() {
                              selectedPage--;
                              ctrl.text = '$selectedPage';
                            })
                        : null,
                  ),
                  SizedBox(
                    width: 80,
                    child: TextField(
                      controller: ctrl,
                      textAlign: TextAlign.center,
                      keyboardType: TextInputType.number,
                      onChanged: (v) {
                        final parsed = int.tryParse(v);
                        if (parsed != null && parsed >= 1 && parsed <= totalPages) {
                          setDialogState(() => selectedPage = parsed);
                        }
                      },
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.add_circle_outline),
                    onPressed: selectedPage < totalPages
                        ? () => setDialogState(() {
                              selectedPage++;
                              ctrl.text = '$selectedPage';
                            })
                        : null,
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
            ElevatedButton(
              onPressed: () {
                final p = int.tryParse(ctrl.text) ?? selectedPage;
                Navigator.pop(ctx, p.clamp(1, totalPages));
              },
              child: const Text('استيراد الصفحة'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _importFromGalleryOrPdf() async {
    setState(() => _isProcessing = true);
    try {
      final path = await _importService.pickBlueprintFilePath();
      if (path == null || !mounted) return;

      int pageNumber = 1;
      if (path.toLowerCase().endsWith('.pdf')) {
        final totalPages = await _importService.getPdfPageCount(path);
        if (!mounted) return;
        if (totalPages > 1) {
          final chosen = await _promptPdfPageNumber(totalPages);
          if (chosen == null || !mounted) return;
          pageNumber = chosen;
        }
      }

      final calib = await ProjectStorageService.loadCalibration();
      final result = await _importService.processPickedFile(
        path,
        pdfPageNumber: pageNumber,
        calibration: calib,
      );
      if (!mounted) return;

      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => MeasurementWorkspaceScreen(
            blueprint: result,
            initialScaleDenom: widget.initialScaleDenom,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  @override
  void dispose() {
    _levelSub?.cancel();
    _levelService.dispose();
    _cameraController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final canCapture = !_shutterLockEnabled || _levelState.isReady;
    final statusColor = _levelState.isReady
        ? AppTheme.accentEmerald
        : (_levelState.isLevel ? AppTheme.accentCyan : AppTheme.accentAmber);

    final statusLabel = _levelState.isReady
        ? 'متوازن ومستقر ✓'
        : (_levelState.isLevel ? 'ثبّت يدك لحظة...' : 'وازِن الهاتف أفقياً');

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_cameraController != null && _cameraController!.value.isInitialized)
            CameraPreview(_cameraController!)
          else
            const Center(child: CircularProgressIndicator(color: AppTheme.accentCyan)),

          Center(child: _BubbleLevelHUD(state: _levelState)),

          Positioned(
            top: MediaQuery.of(context).padding.top + 10,
            left: 16,
            right: 16,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: AppTheme.bgCanvas.withAlpha(200),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppTheme.borderSubtle),
              ),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Text(
                      '1:${widget.initialScaleDenom.toInt()} | ميزان التوازن (±0.5°)',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                  ),
                  IconButton(
                    tooltip: _saveToGallery ? 'حفظ الصور في المعرض: مفعّل' : 'حفظ الصور في المعرض: متوقف',
                    icon: Icon(
                      _saveToGallery ? Icons.photo_library_rounded : Icons.photo_library_outlined,
                      color: _saveToGallery ? AppTheme.accentEmerald : AppTheme.textSecondary,
                    ),
                    onPressed: () => setState(() => _saveToGallery = !_saveToGallery),
                  ),
                  IconButton(
                    tooltip: 'تصفير الميزان',
                    icon: const Icon(Icons.exposure_zero, color: AppTheme.accentCyan),
                    onPressed: _levelService.calibrateZero,
                  ),
                ],
              ),
            ),
          ),

          Positioned(
            bottom: 24,
            left: 16,
            right: 16,
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppTheme.bgCanvas.withAlpha(215),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: AppTheme.borderSubtle),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _AngleBadge(label: 'Pitch', deg: _levelState.pitchDeg, ok: _levelState.pitchDeg.abs() <= 0.5),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: statusColor.withAlpha(35),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          statusLabel,
                          style: TextStyle(color: statusColor, fontWeight: FontWeight.bold, fontSize: 12),
                        ),
                      ),
                      _AngleBadge(label: 'Roll', deg: _levelState.rollDeg, ok: _levelState.rollDeg.abs() <= 0.5),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      IconButton.filledTonal(
                        tooltip: 'استيراد صورة أو PDF',
                        onPressed: _isProcessing ? null : _importFromGalleryOrPdf,
                        icon: const Icon(Icons.upload_file_rounded),
                      ),
                      GestureDetector(
                        onTap: (_isProcessing || !canCapture) ? null : _captureAndProcess,
                        child: Container(
                          width: 72,
                          height: 72,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: canCapture ? AppTheme.accentEmerald : AppTheme.bgElevated,
                            border: Border.all(
                              color: canCapture ? Colors.white : AppTheme.borderSubtle,
                              width: 3,
                            ),
                          ),
                          child: _isProcessing
                              ? const Padding(
                                  padding: EdgeInsets.all(20),
                                  child: CircularProgressIndicator(color: Colors.white),
                                )
                              : Icon(
                                  canCapture ? Icons.camera_alt_rounded : Icons.lock_rounded,
                                  color: Colors.white,
                                  size: 30,
                                ),
                        ),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Switch(
                            value: _shutterLockEnabled,
                            activeColor: AppTheme.accentCyan,
                            onChanged: (v) => setState(() => _shutterLockEnabled = v),
                          ),
                          const Text('قفل التوازن', style: TextStyle(fontSize: 10, color: AppTheme.textSecondary)),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AngleBadge extends StatelessWidget {
  final String label;
  final double deg;
  final bool ok;

  const _AngleBadge({required this.label, required this.deg, required this.ok});

  @override
  Widget build(BuildContext context) {
    return Text(
      '$label: ${deg.toStringAsFixed(1)}°',
      style: TextStyle(
        fontFamily: 'monospace',
        fontWeight: FontWeight.bold,
        fontSize: 13,
        color: ok ? AppTheme.accentEmerald : AppTheme.textPrimary,
      ),
    );
  }
}

class _BubbleLevelHUD extends StatelessWidget {
  final LevelState state;
  const _BubbleLevelHUD({required this.state});

  @override
  Widget build(BuildContext context) {
    final dx = (state.rollDeg / 10.0).clamp(-1.0, 1.0) * 46.0;
    final dy = (state.pitchDeg / 10.0).clamp(-1.0, 1.0) * 46.0;
    final color = state.isReady ? AppTheme.accentEmerald : AppTheme.accentCoral;

    return Container(
      width: 132,
      height: 132,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: color, width: 2.5),
        color: AppTheme.bgCanvas.withAlpha(80),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(width: 132, height: 1, color: Colors.white24),
          Container(width: 1, height: 132, color: Colors.white24),
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white70, width: 1.5),
            ),
          ),
          Transform.translate(
            offset: Offset(dx, dy),
            child: Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(shape: BoxShape.circle, color: color),
            ),
          ),
        ],
      ),
    );
  }
}
