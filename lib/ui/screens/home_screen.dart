import 'package:flutter/material.dart';
import '../../core/import/blueprint_import_service.dart';
import '../../core/storage/project_storage_service.dart';
import '../../core/theme/app_theme.dart';
import 'camera_calibration_screen.dart';
import 'capture_level_screen.dart';
import 'measurement_workspace_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _importService = BlueprintImportService();
  int _selectedScaleDenom = 2000;
  bool _isImporting = false;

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

  Future<void> _handleImport() async {
    setState(() => _isImporting = true);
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
      final blueprint = await _importService.processPickedFile(
        path,
        pdfPageNumber: pageNumber,
        calibration: calib,
      );
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => MeasurementWorkspaceScreen(
            blueprint: blueprint,
            initialScaleDenom: _selectedScaleDenom.toDouble(),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تعذر استيراد الملف: $e')),
      );
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  Future<void> _openSavedProjects() async {
    final projects = await ProjectStorageService.listProjects();
    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      backgroundColor: AppTheme.bgSurface,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('المشاريع المحفوظة', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 12),
            if (projects.isEmpty)
              const Text('لا توجد مشاريع محفوظة بعد.', style: TextStyle(color: AppTheme.textSecondary)),
            ...projects.map((p) => ListTile(
                  leading: const Icon(Icons.folder_open, color: AppTheme.accentCyan),
                  title: Text(p.name),
                  subtitle: Text(p.savedAt.toIso8601String().substring(0, 16)),
                  onTap: () async {
                    Navigator.pop(ctx);
                    final loaded = await ProjectStorageService.loadProject(p.filePath);
                    if (!mounted) return;
                    await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => MeasurementWorkspaceScreen(
                          blueprint: loaded.blueprint,
                          initialScaleDenom: loaded.scaleDenom,
                          loadedProject: loaded,
                        ),
                      ),
                    );
                  },
                )),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Scanner Map',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w800,
                          color: AppTheme.textPrimary,
                          letterSpacing: 0.5,
                        ),
                      ),
                      Text(
                        'مساحة هندسية دقيقة للمخططات والعقارات',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppTheme.accentEmerald.withAlpha(30),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppTheme.accentEmerald.withAlpha(120)),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.offline_bolt, size: 16, color: AppTheme.accentEmerald),
                        SizedBox(width: 6),
                        Text(
                          '100% أوف لاين',
                          style: TextStyle(
                            color: AppTheme.accentEmerald,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.straighten, color: AppTheme.accentCyan, size: 20),
                          SizedBox(width: 8),
                          Text(
                            'مقياس المخطط المستهدف',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [100, 500, 1000, 2000, 5000].map((denom) {
                          final selected = _selectedScaleDenom == denom;
                          return ChoiceChip(
                            label: Text('1:$denom'),
                            selected: selected,
                            selectedColor: AppTheme.accentCyan.withAlpha(50),
                            labelStyle: TextStyle(
                              color: selected ? AppTheme.accentCyan : AppTheme.textSecondary,
                              fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                            ),
                            onSelected: (_) => setState(() => _selectedScaleDenom = denom),
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 18),
              _ActionHeroCard(
                title: 'التقاط مخطط بالكاميرا',
                subtitle: 'ميزان توازن رقمي (±0.5°) + استقرار + تنحيف الخطوط',
                icon: Icons.camera_enhance_rounded,
                accentColor: AppTheme.accentCyan,
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => CaptureLevelScreen(
                        initialScaleDenom: _selectedScaleDenom.toDouble(),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),
              _ActionHeroCard(
                title: 'استيراد صورة أو ملف PDF',
                subtitle: 'معالجة الصور المحفوظة أو المخططات الهندسية الرقمية محلياً',
                icon: Icons.picture_as_pdf_rounded,
                accentColor: AppTheme.accentEmerald,
                isLoading: _isImporting,
                onTap: _isImporting ? null : _handleImport,
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _openSavedProjects,
                      icon: const Icon(Icons.folder_copy_rounded, color: AppTheme.accentCyan),
                      label: const Text('فتح مشروع محفوظ'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const CameraCalibrationScreen()),
                      ),
                      icon: const Icon(Icons.grid_on_rounded, color: AppTheme.accentAmber),
                      label: const Text('معايرة الكاميرا'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionHeroCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color accentColor;
  final VoidCallback? onTap;
  final bool isLoading;

  const _ActionHeroCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accentColor,
    required this.onTap,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              accentColor.withAlpha(35),
              AppTheme.bgSurface,
            ],
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: accentColor.withAlpha(110), width: 1.2),
        ),
        child: Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: accentColor.withAlpha(40),
                borderRadius: BorderRadius.circular(16),
              ),
              child: isLoading
                  ? Padding(
                      padding: const EdgeInsets.all(14),
                      child: CircularProgressIndicator(color: accentColor, strokeWidth: 2.5),
                    )
                  : Icon(icon, color: accentColor, size: 30),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: const TextStyle(fontSize: 12.5, color: AppTheme.textSecondary),
                  ),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios_rounded, size: 16, color: accentColor),
          ],
        ),
      ),
    );
  }
}
